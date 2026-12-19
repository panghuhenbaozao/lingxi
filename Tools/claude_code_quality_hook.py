#!/usr/bin/env python3
"""Bounded local quality checks for Claude Code lifecycle hooks.

The hook handles only this session's successful Write/Edit events, not Bash,
other tools, external editors, or other sessions. Fast syntax checks run after
code edits; a bounded local validation set runs at Stop when dirty markers exist.
It excludes Xcode, the slower engine prototype, and the server self-test.
"""
from __future__ import annotations

import sys

# When launched as a script, Python puts Tools/ on sys.path before importing
# this file. Remove that repository-controlled import location before loading
# standard libraries such as json or subprocess.
if __name__ == "__main__" and sys.path:
    script_path = __file__
    separator = max(script_path.rfind("/"), script_path.rfind("\\"))
    script_directory = script_path[:separator] if separator >= 0 else ""
    first_path = sys.path[0]
    matches_script_directory = (
        first_path.casefold() == script_directory.casefold()
        if sys.platform == "win32"
        else first_path == script_directory
    )
    if matches_script_directory:
        sys.path.pop(0)

import ctypes
import hashlib
import json
import os
import stat
import subprocess
import tempfile
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence

MAX_STOP_ATTEMPTS = 2
COMMAND_TIMEOUT_SECONDS = 180
STOP_BUDGET_SECONDS = 240
STATE_RETENTION_SECONDS = 30 * 24 * 60 * 60
MAX_MARKER_BYTES = 256 * 1024
MAX_CAPTURE_BYTES = 64 * 1024
CODE_EXTENSIONS = {".py", ".js", ".mjs", ".swift"}

Runner = Callable[..., subprocess.CompletedProcess[str]]


def _state_key(session_id: str, root: Path) -> str:
    repository = os.path.normcase(str(root.resolve()))
    identity = f"{session_id}\0{repository}"
    return hashlib.sha256(identity.encode("utf-8")).hexdigest()[:24]


def _validate_posix_state_permissions(
    *,
    parent_mode: int,
    parent_uid: int,
    state_mode: int,
    state_uid: int,
    expected_uid: int,
) -> None:
    shared_write_bits = parent_mode & (stat.S_IWGRP | stat.S_IWOTH)
    parent_is_writable = bool(shared_write_bits)
    sticky_shared_parent = bool(parent_mode & stat.S_ISVTX and shared_write_bits)
    if parent_is_writable and not sticky_shared_parent:
        raise ValueError("Hook temp directory is shared writable without sticky protection")
    if parent_uid != expected_uid and not sticky_shared_parent:
        raise ValueError("Hook temp directory is not owned by the current user")
    if state_uid != expected_uid or state_mode & 0o077:
        raise ValueError("Hook state directory is not private to the current user")


def _secure_posix_state_dir(temp_root: Path) -> Path:
    try:
        resolved_parent = temp_root.resolve(strict=True)
        parent_info = resolved_parent.stat()
        expected_uid = os.geteuid()
        _validate_posix_state_permissions(
            parent_mode=parent_info.st_mode,
            parent_uid=parent_info.st_uid,
            state_mode=0o700,
            state_uid=expected_uid,
            expected_uid=expected_uid,
        )
        state_dir = resolved_parent / "lingxi-claude-hooks"
        try:
            state_dir.mkdir(mode=0o700)
        except FileExistsError:
            pass
        state_info = state_dir.lstat()
        if stat.S_ISLNK(state_info.st_mode) or not stat.S_ISDIR(state_info.st_mode):
            raise ValueError("Hook state path must be a real directory")
        _validate_posix_state_permissions(
            parent_mode=parent_info.st_mode,
            parent_uid=parent_info.st_uid,
            state_mode=state_info.st_mode,
            state_uid=state_info.st_uid,
            expected_uid=expected_uid,
        )
        return state_dir.resolve(strict=True)
    except OSError as exc:
        raise ValueError(f"Could not secure POSIX hook state directory: {exc}") from exc


def _default_state_dir() -> Path:
    if os.name != "nt":
        return _secure_posix_state_dir(Path(tempfile.gettempdir()))

    local_appdata = os.environ.get("LOCALAPPDATA", "")
    base = Path(local_appdata)
    if not local_appdata or not base.is_absolute() or str(base).startswith(("\\\\", "//")):
        raise ValueError("LOCALAPPDATA must be an absolute local path")
    try:
        base = base.resolve(strict=True)
        if not base.drive or str(base).startswith(("\\\\", "//")):
            raise ValueError("LOCALAPPDATA must resolve to a local path")
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        get_drive_type = kernel32.GetDriveTypeW
        get_drive_type.argtypes = [ctypes.c_wchar_p]
        get_drive_type.restype = ctypes.c_uint
        if not base.drive or get_drive_type(str(base.anchor)) != 3:
            raise ValueError("LOCALAPPDATA must be on a fixed local drive")
        state_dir = (base / "Lingxi" / "ClaudeCodeQualityHook").resolve()
        if not state_dir.drive or str(state_dir).startswith(("\\\\", "//")):
            raise ValueError("Hook state directory must resolve to a local path")
        if get_drive_type(str(state_dir.anchor)) != 3:
            raise ValueError("Hook state directory must be on a fixed local drive")
    except (AttributeError, OSError, RuntimeError) as exc:
        raise ValueError("Could not verify that LOCALAPPDATA is on a fixed local drive") from exc
    return state_dir


def _is_hex_id(value: str, length: int) -> bool:
    return len(value) == length and all(character in "0123456789abcdef" for character in value)


def _state_path(state_dir: Path, session_id: str, root: Path) -> Path:
    return state_dir / f"{_state_key(session_id, root)}.json"


def _marker_dir(state_dir: Path, session_id: str, root: Path) -> Path:
    return state_dir / f"{_state_key(session_id, root)}.dirty"


def _dirty_markers(state_dir: Path, session_id: str, root: Path) -> list[Path]:
    directory = _marker_dir(state_dir, session_id, root)
    try:
        return sorted(
            path for path in directory.iterdir()
            if path.is_file() and path.name.endswith(".marker") and _is_hex_id(path.stem, 32)
        )
    except FileNotFoundError:
        return []


def _mark_dirty(state_dir: Path, session_id: str, root: Path, path: Path) -> None:
    directory = _marker_dir(state_dir, session_id, root)
    directory.mkdir(parents=True, exist_ok=True)
    relative_path = path.resolve().relative_to(root.resolve()).as_posix()
    marker = directory / f"{uuid.uuid4().hex}.marker"
    marker.write_text(json.dumps(relative_path, ensure_ascii=False), encoding="utf-8")


def _marker_paths(markers: Sequence[Path], root: Path) -> list[Path]:
    paths: list[Path] = []
    for marker in markers:
        with marker.open("rb") as stream:
            raw_bytes = stream.read(MAX_MARKER_BYTES + 1)
        if len(raw_bytes) > MAX_MARKER_BYTES:
            raise ValueError(f"Dirty marker is too large: {marker.name}")
        try:
            raw = raw_bytes.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise ValueError(f"Dirty marker is not UTF-8: {marker.name}") from exc
        if not raw:
            # Markers from older versions have no file identity. Ignore only
            # those markers so newer markers in the same batch are still checked.
            continue
        try:
            relative = json.loads(raw)
        except RecursionError as exc:
            raise ValueError(f"Dirty marker is nested too deeply: {marker.name}") from exc
        if not isinstance(relative, str) or not relative:
            raise ValueError(f"Invalid dirty marker: {marker.name}")
        path = _inside_root(root, relative)
        if path is None:
            raise ValueError(f"Dirty marker points outside the repository: {marker.name}")
        paths.append(path)
    return paths


def _load_state(state_dir: Path, session_id: str, root: Path) -> dict[str, Any]:
    path = _state_path(state_dir, session_id, root)
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {"attempts": 0}
    if not isinstance(value, dict):
        raise ValueError("Hook retry state must be a JSON object")
    attempts = value.get("attempts", 0)
    if not isinstance(attempts, int) or isinstance(attempts, bool) or attempts < 0:
        raise ValueError("Hook retry state has an invalid attempts value")
    terminal_markers = value.get("terminal_markers", [])
    if not isinstance(terminal_markers, list):
        raise ValueError("Hook retry state has an invalid terminal_markers value")
    if any(
        not isinstance(marker, str)
        or not marker.endswith(".marker")
        or not _is_hex_id(marker[:-7], 32)
        for marker in terminal_markers
    ):
        raise ValueError("Hook retry state contains an invalid terminal marker name")
    terminal_markers = sorted(set(terminal_markers))
    return {"attempts": min(attempts, MAX_STOP_ATTEMPTS), "terminal_markers": terminal_markers}


def _save_state(state_dir: Path, session_id: str, root: Path, state: Mapping[str, Any]) -> None:
    state_dir.mkdir(parents=True, exist_ok=True)
    path = _state_path(state_dir, session_id, root)
    temporary = path.with_name(f"{path.name}.{uuid.uuid4().hex}.tmp")
    try:
        temporary.write_text(json.dumps(dict(state), ensure_ascii=False), encoding="utf-8")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def _clear_state(state_dir: Path, session_id: str, root: Path) -> None:
    path = _state_path(state_dir, session_id, root)
    try:
        path.unlink(missing_ok=True)
    except OSError:
        _save_state(state_dir, session_id, root, {"attempts": 0, "terminal_markers": []})


def _cleanup_expired_state(
    state_dir: Path,
    *,
    current_session_id: str,
    current_root: Path,
) -> None:
    current_key = _state_key(current_session_id, current_root)
    cutoff = time.time() - STATE_RETENTION_SECONDS
    try:
        entries = list(state_dir.iterdir())
    except FileNotFoundError:
        return
    for entry in entries:
        name = entry.name
        if name.endswith(".dirty"):
            key = name[:-6]
            if not _is_hex_id(key, 24) or key == current_key:
                continue
            try:
                if not entry.is_dir():
                    continue
                for marker in entry.iterdir():
                    if not marker.is_file() or not marker.name.endswith(".marker") or not _is_hex_id(marker.stem, 32):
                        continue
                    if marker.stat().st_mtime < cutoff:
                        marker.unlink(missing_ok=True)
                if not any(entry.iterdir()):
                    entry.rmdir()
            except OSError:
                continue
        elif name.endswith(".json"):
            key = name[:-5]
            if not _is_hex_id(key, 24) or key == current_key:
                continue
            try:
                if entry.is_file() and entry.stat().st_mtime < cutoff:
                    entry.unlink(missing_ok=True)
            except OSError:
                continue


def _clear_markers(markers: Sequence[Path]) -> list[Path]:
    failed: list[Path] = []
    for marker in markers:
        try:
            marker.unlink(missing_ok=True)
        except OSError:
            failed.append(marker)
    return failed


def _report_stop_issue(payload: Mapping[str, Any], reason: str) -> int:
    if payload.get("stop_hook_active") is True:
        print(
            json.dumps(
                {
                    "systemMessage": (
                        f"{reason} 本轮已经触发过一次停止阻止；为避免 Stop 循环，"
                        "本次不再阻止结束，请人工确认检查结果。"
                    )
                },
                ensure_ascii=False,
            )
        )
    else:
        print(json.dumps({"decision": "block", "reason": reason}, ensure_ascii=False))
    return 0


def _find_repository_root(start: Path) -> Path | None:
    try:
        resolved = start.resolve(strict=True)
    except (OSError, RuntimeError):
        return None
    if not resolved.is_dir():
        return None
    for candidate in (resolved, *resolved.parents):
        git_marker = candidate / ".git"
        if git_marker.is_dir() or git_marker.is_file():
            return candidate
        if (candidate / "Tools" / "ci_guardrails.py").is_file() and (candidate / "Tests").is_dir():
            return candidate
    return None


def _event_root(payload: Mapping[str, Any], project_dir: Path) -> Path:
    cwd = payload.get("cwd")
    if isinstance(cwd, str) and cwd:
        candidate = Path(cwd)
        if candidate.is_absolute():
            repository_root = _find_repository_root(candidate)
            if repository_root is not None:
                return repository_root
    repository_root = _find_repository_root(project_dir)
    if repository_root is not None:
        return repository_root
    try:
        return project_dir.resolve(strict=True)
    except (OSError, RuntimeError):
        return project_dir.resolve()


def _inside_root(root: Path, candidate: str) -> Path | None:
    path = Path(candidate)
    if not path.is_absolute():
        path = root / path
    try:
        resolved_root = root.resolve()
        resolved = path.resolve()
        resolved.relative_to(resolved_root)
        return resolved
    except (OSError, RuntimeError, ValueError):
        return None


def _capture_tail(stream: Any, tail: bytearray) -> None:
    try:
        while True:
            chunk = stream.read(8192)
            if not chunk:
                return
            tail.extend(chunk)
            if len(tail) > MAX_CAPTURE_BYTES:
                del tail[: len(tail) - MAX_CAPTURE_BYTES]
    except (OSError, ValueError):
        return


def _decode_output(tail: bytearray) -> str:
    return bytes(tail).decode("utf-8", errors="replace").replace("\r\n", "\n").replace("\r", "\n")


def _run_bounded_process(
    command: Sequence[str],
    *,
    root: Path,
    env: Mapping[str, str],
    timeout: int,
) -> subprocess.CompletedProcess[str]:
    argv = list(command)
    stdout_tail = bytearray()
    stderr_tail = bytearray()
    with subprocess.Popen(
        argv,
        cwd=root,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=dict(env),
    ) as process:
        assert process.stdout is not None and process.stderr is not None
        readers = (
            threading.Thread(target=_capture_tail, args=(process.stdout, stdout_tail), daemon=True),
            threading.Thread(target=_capture_tail, args=(process.stderr, stderr_tail), daemon=True),
        )
        for reader in readers:
            reader.start()
        try:
            returncode = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            process.kill()
            returncode = process.wait()
            for reader in readers:
                reader.join(timeout=1)
            raise subprocess.TimeoutExpired(
                argv,
                timeout,
                output=bytes(stdout_tail),
                stderr=bytes(stderr_tail),
            )
        for reader in readers:
            reader.join(timeout=1)
    return subprocess.CompletedProcess(
        argv,
        returncode,
        _decode_output(stdout_tail),
        _decode_output(stderr_tail),
    )


def _run(
    command: Sequence[str],
    *,
    root: Path,
    runner: Runner,
    timeout: int = COMMAND_TIMEOUT_SECONDS,
) -> subprocess.CompletedProcess[str]:
    allowed_environment = {
        "appdata", "comspec", "homedrive", "homepath", "home", "lang", "lc_all",
        "lc_ctype", "lc_messages", "localappdata", "os", "path", "pathext",
        "processor_architecture", "programdata", "systemdrive", "systemroot", "temp",
        "tmp", "tmpdir", "tz", "userprofile", "windir",
    }
    child_env = {
        name: value for name, value in os.environ.items()
        if name.casefold() in allowed_environment
    }
    child_env["PYTHONUTF8"] = "1"
    if runner is subprocess.run:
        return _run_bounded_process(
            command,
            root=root,
            env=child_env,
            timeout=timeout,
        )
    return runner(
        list(command),
        cwd=root,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        env=child_env,
    )


def _format_result(command: Sequence[str], result: subprocess.CompletedProcess[str]) -> str:
    output = "\n".join(part for part in (result.stdout, result.stderr) if part).strip()
    if len(output) > 4000:
        output = output[-4000:]
    label = " ".join(command)
    return f"{label}\n{output}" if output else label


def _fast_commands(root: Path, path: Path) -> list[list[str]]:
    relative = path.resolve().relative_to(root.resolve()).as_posix()
    suffix = path.suffix.lower()
    if suffix == ".py":
        return [[
            sys.executable,
            "-B",
            "-I",
            "-c",
            "import sys, tokenize; p = sys.argv[1]; compile(tokenize.open(p).read(), p, 'exec')",
            relative,
        ]]
    if suffix in {".js", ".mjs"}:
        return [["node", "--check", relative]]
    # Swift integrity scans are intentionally deferred until Stop; the checker
    # scans hundreds of files and would be noisy/slow after every individual edit.
    return []


def _stop_commands(root: Path, dirty_paths: Sequence[Path] | None = None) -> list[list[str]]:
    commands: list[list[str]] = []
    if dirty_paths is not None:
        for path in dict.fromkeys(dirty_paths):
            if path.is_file():
                commands.extend(_fast_commands(root, path))
    resolved_root = root.resolve()
    node_tests = sorted(str(path.resolve().relative_to(resolved_root)) for path in (resolved_root / "Tests").glob("test_*.mjs"))
    if node_tests:
        commands.append(["node", "--test", *node_tests])
    commands.extend([
        [sys.executable, "-B", "Tools/verify_swift_integrity.py"],
        [sys.executable, "-B", "Tools/ci_guardrails.py"],
        [sys.executable, "-B", "-m", "unittest", "discover", "-s", "Tests", "-p", "test_*.py"],
    ])
    return commands


def _run_commands(
    commands: Sequence[Sequence[str]],
    *,
    root: Path,
    runner: Runner,
    budget_seconds: int | None = None,
) -> tuple[bool, str]:
    deadline = time.monotonic() + budget_seconds if budget_seconds is not None else None
    for command in commands:
        timeout = COMMAND_TIMEOUT_SECONDS
        if deadline is not None:
            remaining = int(deadline - time.monotonic())
            if remaining <= 0:
                return False, f"检查达到 {budget_seconds} 秒总时限，余下步骤未运行。"
            timeout = min(timeout, remaining)
        try:
            result = _run(command, root=root, runner=runner, timeout=timeout)
        except (OSError, subprocess.SubprocessError) as exc:
            return False, f"{' '.join(command)}\n{type(exc).__name__}: {exc}"
        if result.returncode != 0:
            return False, _format_result(command, result)
    return True, ""


def _handle_post_tool_use(
    payload: Mapping[str, Any],
    *,
    root: Path,
    state_dir: Path,
    runner: Runner,
) -> int:
    tool_name = payload.get("tool_name")
    if not isinstance(tool_name, str) or tool_name not in {"Write", "Edit"}:
        return 0
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, Mapping):
        return 0
    raw_path = tool_input.get("file_path")
    if not isinstance(raw_path, str):
        return 0
    path = _inside_root(root, raw_path)
    if path is None or path.suffix.lower() not in CODE_EXTENSIONS:
        return 0

    session_id = str(payload.get("session_id") or "default")
    try:
        _cleanup_expired_state(state_dir, current_session_id=session_id, current_root=root)
        _mark_dirty(state_dir, session_id, root, path)
    except OSError as exc:
        print(f"无法记录待检查文件状态：{type(exc).__name__}: {exc}", file=sys.stderr)
        return 2

    passed, details = _run_commands(_fast_commands(root, path), root=root, runner=runner)
    if not passed:
        print(details, file=sys.stderr)
        return 2
    return 0


def _handle_stop(
    payload: Mapping[str, Any],
    *,
    root: Path,
    state_dir: Path,
    runner: Runner,
) -> int:
    session_id = str(payload.get("session_id") or "default")
    try:
        _cleanup_expired_state(state_dir, current_session_id=session_id, current_root=root)
        markers = _dirty_markers(state_dir, session_id, root)
        if not markers:
            _clear_state(state_dir, session_id, root)
            return 0
        state = _load_state(state_dir, session_id, root)
        terminal_names = set(state.get("terminal_markers", []))
        terminal_markers = [marker for marker in markers if marker.name in terminal_names]
        failed_terminal = _clear_markers(terminal_markers)
        terminal_names = {marker.name for marker in failed_terminal}
        active_markers = [marker for marker in markers if marker.name not in state.get("terminal_markers", [])]
        state["terminal_markers"] = sorted(terminal_names)
    except (OSError, ValueError) as exc:
        return _report_stop_issue(
            payload,
            f"无法读取本地自动检查状态；未能确认本轮检查是否完成。{type(exc).__name__}: {exc}",
        )

    if not active_markers:
        if terminal_names:
            try:
                state["attempts"] = MAX_STOP_ATTEMPTS
                _save_state(state_dir, session_id, root, state)
            except OSError as exc:
                return _report_stop_issue(
                    payload,
                    f"自动检查标记仍被占用，且无法保存终止状态。{type(exc).__name__}: {exc}",
                )
            print(
                json.dumps(
                    {"systemMessage": "自动检查已达到重试上限，但待检查标记仍被占用；请解除文件占用并人工确认。"},
                    ensure_ascii=False,
                )
            )
        else:
            try:
                _clear_state(state_dir, session_id, root)
            except OSError as exc:
                return _report_stop_issue(
                    payload,
                    f"无法重置本地自动检查状态。{type(exc).__name__}: {exc}",
                )
        return 0

    attempts = int(state.get("attempts", 0))
    if attempts >= MAX_STOP_ATTEMPTS:
        # At least one marker not in the terminal set is new work; it gets a
        # fresh bounded retry budget while terminal markers stay excluded.
        attempts = 0

    try:
        dirty_paths = _marker_paths(active_markers, root)
    except (OSError, ValueError) as exc:
        return _report_stop_issue(
            payload,
            f"无法识别待检查文件，未能确认本轮检查是否完成。{type(exc).__name__}: {exc}",
        )

    passed, details = _run_commands(
        _stop_commands(root, dirty_paths),
        root=root,
        runner=runner,
        budget_seconds=STOP_BUDGET_SECONDS,
    )
    active_names = {marker.name for marker in active_markers}
    if passed:
        failed_markers = _clear_markers(active_markers)
        state["attempts"] = 0
        state["terminal_markers"] = sorted(terminal_names | {marker.name for marker in failed_markers})
        try:
            remaining = _dirty_markers(state_dir, session_id, root)
        except OSError as exc:
            return _report_stop_issue(
                payload,
                f"检查期间无法读取新增改动状态；未能确认本轮检查是否完成。{type(exc).__name__}: {exc}",
            )
        new_markers = [
            marker for marker in remaining
            if marker.name not in active_names and marker.name not in state["terminal_markers"]
        ]
        try:
            _save_state(state_dir, session_id, root, state)
        except OSError as exc:
            return _report_stop_issue(
                payload,
                f"检查通过，但无法保存标记清理状态。{type(exc).__name__}: {exc}",
            )
        if new_markers:
            return _report_stop_issue(payload, "检查期间又有文件写入；请在结束本轮前重新运行本地检查。")
        if terminal_names:
            print(
                json.dumps(
                    {"systemMessage": "本轮新改动的本地自动检查通过，但之前失败且已停止重试的检查标记仍被占用；旧失败仍需人工确认。"},
                    ensure_ascii=False,
                )
            )
        elif failed_markers:
            print(
                json.dumps(
                    {"systemMessage": "本轮本地自动检查通过，但部分标记因文件占用未能清理；请解除占用后再检查。"},
                    ensure_ascii=False,
                )
            )
        else:
            print(json.dumps({"systemMessage": "本轮本地自动检查通过。"}, ensure_ascii=False))
        return 0

    attempts += 1
    state["attempts"] = attempts
    if attempts < MAX_STOP_ATTEMPTS:
        try:
            _save_state(state_dir, session_id, root, state)
        except OSError as exc:
            return _report_stop_issue(
                payload,
                f"本地检查失败，且无法保存重试状态；请人工查看失败并修复。{type(exc).__name__}: {exc}\n{details}",
            )
        return _report_stop_issue(
            payload,
            f"本地自动检查失败（第 {attempts}/{MAX_STOP_ATTEMPTS} 次），请修复后再结束本轮。\n{details}",
        )

    failed_markers = _clear_markers(active_markers)
    state["terminal_markers"] = sorted(terminal_names | {marker.name for marker in failed_markers})
    try:
        remaining = _dirty_markers(state_dir, session_id, root)
    except OSError as exc:
        return _report_stop_issue(
            payload,
            f"检查失败后无法读取新增改动状态。{type(exc).__name__}: {exc}\n{details}",
        )
    new_markers = [
        marker for marker in remaining
        if marker.name not in active_names and marker.name not in state["terminal_markers"]
    ]
    try:
        if state["terminal_markers"]:
            _save_state(state_dir, session_id, root, state)
        else:
            _clear_state(state_dir, session_id, root)
    except OSError as exc:
        return _report_stop_issue(
            payload,
            f"本地检查失败，且无法保存终止状态。{type(exc).__name__}: {exc}\n{details}",
        )
    if new_markers:
        return _report_stop_issue(
            payload,
            f"本地检查连续失败 {MAX_STOP_ATTEMPTS} 次，已停止重试这批改动；检查期间又有新写入，下一次 Stop 将单独验证新改动。\n{details}",
        )
    if failed_markers:
        print(
            json.dumps(
                {
                    "systemMessage": f"本地检查连续失败 {MAX_STOP_ATTEMPTS} 次，且部分待检查标记被占用；已停止重复执行，请人工解除占用并检查。\n{details}",
                },
                ensure_ascii=False,
            )
        )
    else:
        print(
            json.dumps(
                {
                    "systemMessage": f"本地检查连续失败 {MAX_STOP_ATTEMPTS} 次，已停止自动重试；请人工查看失败并修复后再继续。\n{details}",
                },
                ensure_ascii=False,
            )
        )
    return 0


def handle_event(
    payload: Mapping[str, Any],
    *,
    root: Path,
    state_dir: Path,
    runner: Runner | None = None,
) -> int:
    root = _event_root(payload, root)
    state_dir = state_dir.resolve()
    active_runner = runner or subprocess.run
    event_name = payload.get("hook_event_name") or payload.get("event")
    if event_name == "PostToolUse":
        return _handle_post_tool_use(payload, root=root, state_dir=state_dir, runner=active_runner)
    if event_name == "Stop":
        return _handle_stop(payload, root=root, state_dir=state_dir, runner=active_runner)
    return 0


def main() -> int:
    try:
        stdin_buffer = getattr(sys.stdin, "buffer", None)
        if stdin_buffer is None:
            raw_input = sys.stdin.read()
            payload = json.loads(raw_input)
        else:
            payload = json.loads(stdin_buffer.read().decode("utf-8"))
    except (json.JSONDecodeError, UnicodeDecodeError):
        return 0
    if not isinstance(payload, Mapping):
        return 0
    initial_root = Path(os.environ.get("CLAUDE_PROJECT_DIR") or Path.cwd())
    root = _event_root(payload, initial_root)
    try:
        state_dir = _default_state_dir()
    except ValueError as exc:
        message = f"无法使用本地 hook 状态目录：{exc}"
        if payload.get("hook_event_name") == "PostToolUse":
            print(message, file=sys.stderr)
            return 2
        print(json.dumps({"systemMessage": message}, ensure_ascii=False))
        return 0
    return handle_event(payload, root=root, state_dir=state_dir)


if __name__ == "__main__":
    raise SystemExit(main())
