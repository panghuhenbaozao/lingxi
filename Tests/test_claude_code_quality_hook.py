"""Behavioral tests for the optional local Claude Code quality hooks."""
from __future__ import annotations

import contextlib
import importlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

try:
    hook = importlib.import_module("Tools.claude_code_quality_hook")
except ModuleNotFoundError:
    hook = None


class ClaudeCodeQualityHookTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        temp_root = Path(self.temp.name).resolve()
        self.root = temp_root / "repo"
        self.root.mkdir()
        (self.root / "Tools").mkdir()
        (self.root / "Tests").mkdir()
        self.state_dir = temp_root / "state"
        self.session_id = "session-test"
        self.stdout = io.StringIO()
        self.stderr = io.StringIO()

    def require_hook(self) -> None:
        self.assertIsNotNone(
            hook,
            "the local hook implementation must handle real PostToolUse and Stop events",
        )

    def capture(self, payload: dict, **kwargs) -> int:
        self.require_hook()
        with contextlib.redirect_stdout(self.stdout), contextlib.redirect_stderr(self.stderr):
            return hook.handle_event(
                payload,
                root=self.root,
                state_dir=self.state_dir,
                runner=kwargs.get("runner", lambda *args, **kw: SimpleNamespace(returncode=0, stdout="ok\n", stderr="")),
            )

    def edit_payload(self, path: Path) -> dict:
        return {
            "hook_event_name": "PostToolUse",
            "session_id": self.session_id,
            "tool_name": "Edit",
            "tool_input": {"file_path": str(path)},
        }

    def stop_payload(self) -> dict:
        return {"hook_event_name": "Stop", "session_id": self.session_id}

    def test_swift_edit_runs_static_checks_and_stop_runs_local_suite(self) -> None:
        swift_file = self.root / "Shared" / "Sample.swift"
        swift_file.parent.mkdir()
        swift_file.write_text("struct Sample {}\n", encoding="utf-8")
        commands: list[list[str]] = []

        def runner(command, **kwargs):
            commands.append(list(command))
            return SimpleNamespace(returncode=0, stdout="ok\n", stderr="")

        self.assertEqual(0, self.capture(self.edit_payload(swift_file), runner=runner))
        self.assertEqual([], commands, "Swift checks are deferred to Stop to avoid rescanning hundreds of files per edit")

        self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))
        joined = [part for command in commands for part in command]
        self.assertIn("unittest", joined)
        self.assertNotIn("engine_prototype.py", joined)
        self.assertNotIn("--self-test", joined)
        self.assertNotIn("xcodebuild", joined)
        self.assertNotIn("--backup-drill", joined)

    def test_python_fast_check_isolated_from_workspace_module_shadowing(self) -> None:
        source = self.root / "Tests" / "valid.py"
        source.write_text("value = 1\n", encoding="utf-8")
        sentinel = Path(self.temp.name) / "shadow-executed.txt"
        (self.root / "tokenize.py").write_text(
            f"open({str(sentinel)!r}, 'w', encoding='utf-8').write('executed')\nraise SystemExit(0)\n",
            encoding="utf-8",
        )

        passed, details = hook._run_commands(
            hook._fast_commands(self.root, source),
            root=self.root,
            runner=subprocess.run,
        )

        self.assertTrue(passed, details)
        self.assertFalse(sentinel.exists(), "syntax-only checks must not execute a repository tokenize.py")

    def test_python_fast_check_rejects_module_level_return(self) -> None:
        source = self.root / "Tests" / "module_level_return.py"
        source.write_text("return 1\n", encoding="utf-8")

        passed, details = hook._run_commands(
            hook._fast_commands(self.root, source),
            root=self.root,
            runner=subprocess.run,
        )

        self.assertFalse(passed)
        self.assertIn("SyntaxError", details)

    def test_python_fast_check_accepts_utf8_bom_source(self) -> None:
        source = self.root / "Tests" / "bom.py"
        source.write_bytes(bytes.fromhex("efbbbf") + b"value = 1\n")

        passed, details = hook._run_commands(
            hook._fast_commands(self.root, source),
            root=self.root,
            runner=subprocess.run,
        )

        self.assertTrue(passed, details)

    def test_stop_rechecks_a_file_after_its_fast_check_failed(self) -> None:
        broken = self.root / "Tools" / "unimported_broken.py"
        broken.write_text("def broken(:\n", encoding="utf-8")
        self.assertEqual(2, self.capture(self.edit_payload(broken), runner=subprocess.run))
        self.stdout.seek(0)
        self.stdout.truncate(0)

        result = self.capture(self.stop_payload(), runner=subprocess.run)

        self.assertEqual(0, result)
        decision = json.loads(self.stdout.getvalue())
        self.assertEqual("block", decision.get("decision"))
        self.assertIn("SyntaxError", decision.get("reason", ""))

    def test_stop_rechecks_new_file_when_legacy_marker_is_also_pending(self) -> None:
        broken = self.root / "Tools" / "unimported_broken.py"
        broken.write_text("def broken(:\n", encoding="utf-8")
        marker_dir = hook._marker_dir(self.state_dir, self.session_id, self.root)
        marker_dir.mkdir(parents=True)
        (marker_dir / ("0" * 32 + ".marker")).write_text("", encoding="utf-8")
        (marker_dir / ("f" * 32 + ".marker")).write_text(
            json.dumps("Tools/unimported_broken.py"), encoding="utf-8"
        )
        commands: list[list[str]] = []

        def runner(command, **kwargs):
            commands.append(list(command))
            if len(command) > 3 and command[1:4] == ["-B", "-I", "-c"]:
                return subprocess.run(command, **kwargs)
            return subprocess.CompletedProcess(command, 0, "ok\\n", "")

        self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))

        decision = json.loads(self.stdout.getvalue())
        self.assertEqual("block", decision.get("decision"))
        self.assertIn("SyntaxError", decision.get("reason", ""))
        self.assertTrue(any(command[1:4] == ["-B", "-I", "-c"] for command in commands))

    def test_non_repository_event_cwd_does_not_override_project_directory(self) -> None:
        unrelated_cwd = Path(self.temp.name) / "unrelated-cwd"
        unrelated_cwd.mkdir()

        self.assertEqual(
            self.root.resolve(),
            hook._event_root({"cwd": str(unrelated_cwd)}, self.root),
        )

    def test_event_cwd_outside_repository_keeps_project_files_scheduled(self) -> None:
        unrelated_cwd = Path(self.temp.name) / "unrelated-cwd"
        unrelated_cwd.mkdir()
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        payload = self.edit_payload(source)
        payload["cwd"] = str(unrelated_cwd)

        self.assertEqual(0, self.capture(payload))

        self.assertEqual(1, len(hook._dirty_markers(self.state_dir, self.session_id, self.root)))

    def test_event_cwd_uses_git_root_when_checker_file_is_missing(self) -> None:
        worktree = Path(self.temp.name) / "git-worktree"
        (worktree / ".git").mkdir(parents=True)
        (worktree / "Tools").mkdir()
        (worktree / "Tests").mkdir()
        nested = worktree / "App" / "Views"
        nested.mkdir(parents=True)

        self.assertEqual(worktree.resolve(), hook._event_root({"cwd": str(nested)}, self.root))

    def test_deeply_nested_marker_json_reports_controlled_stop_failure(self) -> None:
        marker_dir = hook._marker_dir(self.state_dir, self.session_id, self.root)
        marker_dir.mkdir(parents=True)
        marker = marker_dir / ("b" * 32 + ".marker")
        marker.write_text("[" * 5000 + "0" + "]" * 5000, encoding="utf-8")

        try:
            result = self.capture(self.stop_payload())
        except RecursionError as exc:
            self.fail(f"malformed marker data must not crash Stop: {exc}")

        self.assertEqual(0, result)
        decision = json.loads(self.stdout.getvalue())
        self.assertEqual("block", decision.get("decision"))
        self.assertIn("marker", decision.get("reason", "").lower())
        self.assertTrue(marker.exists(), "unparsed dirty state must remain pending for manual recovery")

    def test_stop_ignores_unowned_files_in_dirty_marker_directory(self) -> None:
        source = self.root / "Tools" / "sample.swift"
        source.write_text("struct Sample {}\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        marker_dir = hook._marker_dir(self.state_dir, self.session_id, self.root)
        unrelated = marker_dir / "notes.txt"
        unrelated.write_text("not a hook marker", encoding="utf-8")

        self.stdout.seek(0)
        self.stdout.truncate(0)
        self.assertEqual(0, self.capture(self.stop_payload()))

        outcome = json.loads(self.stdout.getvalue())
        self.assertIn("通过", outcome.get("systemMessage", ""))
        self.assertTrue(unrelated.exists(), "Stop must not consume non-marker files")

    def test_locked_markers_do_not_reset_exhausted_stop_retries(self) -> None:
        source = self.root / "Tools" / "sample.swift"
        source.write_text("struct Sample {}\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        validation_runs = 0

        def failing_runner(command, **kwargs):
            nonlocal validation_runs
            if command[-1] == "Tools/verify_swift_integrity.py":
                validation_runs += 1
            return subprocess.CompletedProcess(command, 1, "", "controlled failure")

        original_unlink = Path.unlink

        def deny_marker_unlink(path, *args, **kwargs):
            if path.suffix == ".marker":
                raise PermissionError("simulated locked marker")
            return original_unlink(path, *args, **kwargs)

        with patch.object(Path, "unlink", deny_marker_unlink):
            for _ in range(3):
                self.assertEqual(0, self.capture(self.stop_payload(), runner=failing_runner))

        self.assertEqual(2, validation_runs, "a locked exhausted marker must not revive the same check batch")

    def test_successful_new_batch_does_not_hide_locked_terminal_marker(self) -> None:
        old_source = self.root / "Tools" / "old.swift"
        old_source.write_text("struct Old {}\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(old_source)))
        marker_dir = hook._marker_dir(self.state_dir, self.session_id, self.root)
        old_marker = hook._dirty_markers(self.state_dir, self.session_id, self.root)[0]
        original_unlink = Path.unlink

        def deny_old_marker(path, *args, **kwargs):
            if path.resolve() == old_marker.resolve():
                raise PermissionError("simulated locked terminal marker")
            return original_unlink(path, *args, **kwargs)

        def failing_runner(command, **kwargs):
            return subprocess.CompletedProcess(command, 1, "", "controlled failure")

        with patch.object(Path, "unlink", deny_old_marker):
            for _ in range(2):
                self.stdout.seek(0)
                self.stdout.truncate(0)
                self.assertEqual(0, self.capture(self.stop_payload(), runner=failing_runner))

        new_source = self.root / "Tools" / "new.swift"
        new_source.write_text("struct New {}\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(new_source)))
        self.stdout.seek(0)
        self.stdout.truncate(0)
        commands: list[list[str]] = []

        def passing_runner(command, **kwargs):
            commands.append(list(command))
            return subprocess.CompletedProcess(command, 0, "ok\n", "")

        with patch.object(Path, "unlink", deny_old_marker):
            self.assertEqual(0, self.capture(self.stop_payload(), runner=passing_runner))

        message = json.loads(self.stdout.getvalue()).get("systemMessage", "")
        self.assertTrue(commands, "the newly pending work must still be validated")
        self.assertIn("占用", message, "the terminal marker's unresolved status must remain visible")
        self.assertIn("人工", message, "a previous exhausted failure still needs manual confirmation")

    def test_symlink_loop_path_is_rejected_without_crashing_hook(self) -> None:
        source = self.root / "Tools" / "loop.py"
        original_resolve = Path.resolve

        def resolve_with_loop(path, *args, **kwargs):
            if path == source:
                raise RuntimeError("Symlink loop from test fixture")
            return original_resolve(path, *args, **kwargs)

        with patch.object(Path, "resolve", resolve_with_loop):
            try:
                result = self.capture(self.edit_payload(source))
            except RuntimeError as exc:
                self.fail(f"symlink loops must be rejected as invalid paths, not crash the hook: {exc}")

        self.assertEqual(0, result)
        self.assertEqual([], hook._dirty_markers(self.state_dir, self.session_id, self.root))

        marker_dir = hook._marker_dir(self.state_dir, self.session_id, self.root)
        marker_dir.mkdir(parents=True)
        (marker_dir / ("a" * 32 + ".marker")).write_text(
            json.dumps("Tools/loop.py"), encoding="utf-8"
        )
        self.stdout.seek(0)
        self.stdout.truncate(0)
        with patch.object(Path, "resolve", resolve_with_loop):
            self.assertEqual(0, self.capture(self.stop_payload()))
        decision = json.loads(self.stdout.getvalue())
        self.assertEqual("block", decision.get("decision"))
        self.assertIn("outside the repository", decision.get("reason", ""))

    def test_python_syntax_failure_is_returned_to_claude_and_code_is_still_pending(self) -> None:
        bad_python = self.root / "Tests" / "broken.py"
        bad_python.write_text("def broken(:\n", encoding="utf-8")
        self.assertEqual(2, self.capture(self.edit_payload(bad_python), runner=subprocess.run))
        self.assertIn("SyntaxError", self.stderr.getvalue())

        calls: list[list[str]] = []

        def runner(command, **kwargs):
            calls.append(list(command))
            return SimpleNamespace(returncode=0, stdout="ok\n", stderr="")

        self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))
        self.assertTrue(calls, "a syntax-failing code edit must still schedule end-of-turn tests")

    def test_non_code_and_outside_repository_edits_do_not_schedule_checks(self) -> None:
        doc = self.root / "README.md"
        doc.write_text("text\n", encoding="utf-8")
        outside = Path(self.temp.name) / "outside.py"
        outside.write_text("x = 1\n", encoding="utf-8")
        calls: list[list[str]] = []

        def runner(command, **kwargs):
            calls.append(list(command))
            return SimpleNamespace(returncode=0, stdout="ok\n", stderr="")

        self.assertEqual(0, self.capture(self.edit_payload(doc), runner=runner))
        self.assertEqual(0, self.capture(self.edit_payload(outside), runner=runner))
        self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))
        self.assertEqual([], calls)

    def test_uppercase_code_extensions_still_schedule_stop_checks(self) -> None:
        for extension in ("PY", "JS", "MJS", "SWIFT"):
            with self.subTest(extension=extension):
                source = self.root / "Tools" / f"sample.{extension}"
                source.write_text("value = 1\n", encoding="utf-8")
                self.assertEqual(0, self.capture(self.edit_payload(source)))
                calls = []

                def runner(command, **kwargs):
                    calls.append(list(command))
                    return subprocess.CompletedProcess(command, 0, "ok\n", "")

                self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))
                self.assertTrue(calls, f".{extension} edits must not silently skip end-of-turn checks")

    def test_malformed_tool_name_is_ignored_without_crashing(self) -> None:
        for name in ([], {}, None, 123):
            with self.subTest(name=name):
                payload = self.edit_payload(self.root / "Tools" / "sample.py")
                payload["tool_name"] = name
                try:
                    result = self.capture(payload)
                except TypeError as exc:
                    self.fail(f"a non-string tool name must be ignored, not crash: {exc}")
                self.assertEqual(0, result)
                self.assertEqual("", self.stdout.getvalue())
                self.assertEqual("", self.stderr.getvalue())

    def test_stop_failure_requests_one_repair_then_allows_manual_followup(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        suite_failures = 0
        fast_checks = 0

        def failing_runner(command, **kwargs):
            nonlocal suite_failures, fast_checks
            if command[1:4] == ["-B", "-I", "-c"]:
                fast_checks += 1
                return subprocess.run(command, **kwargs)
            if command[-1] == "Tools/verify_swift_integrity.py":
                suite_failures += 1
                return subprocess.CompletedProcess(command, 1, "", "controlled suite failure")
            return subprocess.CompletedProcess(command, 0, "ok\n", "")

        self.assertEqual(0, self.capture(self.edit_payload(source)))
        decisions: list[dict] = []
        for attempt in range(2):
            self.stdout.seek(0)
            self.stdout.truncate(0)
            self.assertEqual(0, self.capture(self.stop_payload(), runner=failing_runner))
            output = self.stdout.getvalue().strip()
            self.assertTrue(output, "Stop must tell the user/agent whether it blocked or exhausted retries")
            decisions.append(json.loads(output))
            if attempt == 0:
                self.assertEqual("block", decisions[-1].get("decision"))

        self.assertNotEqual("block", decisions[-1].get("decision"))
        self.assertEqual(2, suite_failures)
        self.assertEqual(2, fast_checks)
        self.assertEqual(0, self.capture(self.stop_payload(), runner=failing_runner))
        self.assertEqual(2, suite_failures, "exhausted checks must clear their state and not run again")
        self.assertEqual(2, fast_checks, "a clean follow-up Stop must not rerun file or suite checks")

    def test_exhausted_stop_diagnostic_uses_a_real_line_break(self) -> None:
        source = self.root / "Tools" / "sample.swift"
        source.write_text("struct Sample {}\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))

        def failing_runner(command, **kwargs):
            return subprocess.CompletedProcess(command, 1, "", "controlled failure")

        for _ in range(2):
            self.stdout.seek(0)
            self.stdout.truncate(0)
            self.assertEqual(0, self.capture(self.stop_payload(), runner=failing_runner))

        message = json.loads(self.stdout.getvalue()).get("systemMessage", "")
        self.assertIn("\n", message)
        self.assertNotIn("\\n", message)

    def test_stop_state_save_error_reports_block_instead_of_crashing(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        # Create the obstruction after state loading, so this exercises saving.
        def failing_runner(command, **kwargs):
            hook._state_path(self.state_dir, self.session_id, self.root).mkdir()
            return subprocess.CompletedProcess(command, 1, "", "controlled failure")

        try:
            result = self.capture(self.stop_payload(), runner=failing_runner)
        except OSError as exc:
            self.fail(f"state persistence must report the incomplete check, not escape: {exc}")

        self.assertEqual(0, result)
        decision = json.loads(self.stdout.getvalue())
        self.assertEqual("block", decision.get("decision"))
        self.assertTrue(decision.get("reason"))
        self.assertTrue(hook._dirty_markers(self.state_dir, self.session_id, self.root))

    def test_stop_unreadable_state_reports_block_instead_of_resetting_retries(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        hook._state_path(self.state_dir, self.session_id, self.root).mkdir()

        try:
            result = self.capture(self.stop_payload())
        except OSError as exc:
            self.fail(f"state read failure must produce a Stop decision: {exc}")

        self.assertEqual(0, result)
        self.assertEqual("block", json.loads(self.stdout.getvalue()).get("decision"))
        self.assertTrue(hook._dirty_markers(self.state_dir, self.session_id, self.root))

    def test_stop_malformed_retry_state_does_not_reset_pending_checks(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        state_path = hook._state_path(self.state_dir, self.session_id, self.root)
        malformed_states = (
            "[]",
            '{"attempts":"broken"}',
            '{"attempts":0,"terminal_markers":"bad"}',
            '{"attempts":0,"terminal_markers":["notes.marker"]}',
        )

        for serialized in malformed_states:
            with self.subTest(serialized=serialized):
                state_path.write_text(serialized, encoding="utf-8")
                calls: list[list[str]] = []
                self.stdout.seek(0)
                self.stdout.truncate(0)

                result = self.capture(
                    self.stop_payload(),
                    runner=lambda command, **kwargs: (
                        calls.append(list(command)) or subprocess.CompletedProcess(command, 0, "ok\n", "")
                    ),
                )

                self.assertEqual(0, result)
                self.assertEqual("block", json.loads(self.stdout.getvalue()).get("decision"))
                self.assertEqual([], calls, "malformed retry state must not reset pending checks")
                self.assertTrue(hook._dirty_markers(self.state_dir, self.session_id, self.root))

    def test_stop_corrupt_state_reports_block_instead_of_resetting_retries(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        hook._state_path(self.state_dir, self.session_id, self.root).write_text("{broken", encoding="utf-8")
        calls = []

        result = self.capture(
            self.stop_payload(),
            runner=lambda command, **kwargs: (
                calls.append(list(command)) or subprocess.CompletedProcess(command, 0, "ok\n", "")
            ),
        )

        self.assertEqual(0, result)
        self.assertEqual("block", json.loads(self.stdout.getvalue()).get("decision"))
        self.assertEqual([], calls, "unreadable retry state must not be treated as a fresh successful check")

    def test_stop_broken_marker_directory_reports_block_once_then_warns(self) -> None:
        self.state_dir.mkdir()
        hook._marker_dir(self.state_dir, self.session_id, self.root).write_text("not a directory", encoding="utf-8")

        for active in (False, True):
            self.stdout.seek(0)
            self.stdout.truncate(0)
            payload = self.stop_payload()
            payload["stop_hook_active"] = active
            try:
                result = self.capture(payload)
            except OSError as exc:
                self.fail(f"marker read failure must produce a bounded Stop decision: {exc}")
            self.assertEqual(0, result)
            decision = json.loads(self.stdout.getvalue())
            if active:
                self.assertNotEqual("block", decision.get("decision"))
                self.assertTrue(decision.get("systemMessage"))
            else:
                self.assertEqual("block", decision.get("decision"))

    def test_event_cwd_selects_current_worktree_root_from_nested_directory(self) -> None:
        worktree = Path(self.temp.name) / "worktree"
        (worktree / "Tools").mkdir(parents=True)
        (worktree / "Tests").mkdir()
        (worktree / "Tools" / "ci_guardrails.py").touch()
        nested = worktree / "App" / "Views"
        nested.mkdir(parents=True)
        self.assertEqual(worktree.resolve(), hook._event_root({"cwd": str(nested)}, self.root))

    def test_dirty_edits_are_isolated_between_worktrees_in_same_session(self) -> None:
        other_root = Path(self.temp.name) / "other-worktree"
        (self.root / "Tools" / "ci_guardrails.py").touch()
        (other_root / "Tools").mkdir(parents=True)
        (other_root / "Tests").mkdir()
        (other_root / "Tools" / "ci_guardrails.py").touch()

        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        edit = self.edit_payload(source)
        edit["cwd"] = str(self.root)
        self.assertEqual(0, self.capture(edit))

        commands: list[tuple[list[str], Path]] = []

        def runner(command, **kwargs):
            commands.append((list(command), Path(kwargs["cwd"])))
            return SimpleNamespace(returncode=0, stdout="ok\\n", stderr="")

        other_stop = self.stop_payload()
        other_stop["cwd"] = str(other_root)
        self.assertEqual(0, self.capture(other_stop, runner=runner))
        self.assertEqual([], commands, "checking another worktree must not consume this worktree's dirty markers")

        current_stop = self.stop_payload()
        current_stop["cwd"] = str(self.root)
        self.assertEqual(0, self.capture(current_stop, runner=runner))
        self.assertTrue(commands, "the original worktree's edits must remain scheduled for validation")
        self.assertTrue(all(root == self.root.resolve() for _, root in commands))

    def test_subprocess_runner_decodes_utf8_node_output(self) -> None:
        result = hook._run(
            ["node", "-e", 'process.stdout.write("检查中文")'],
            root=self.root,
            runner=subprocess.run,
        )
        self.assertEqual("检查中文", result.stdout)

    def test_subprocess_runner_uses_utf8_mode_for_nested_processes(self) -> None:
        result = hook._run(
            [sys.executable, "-B", "-c", "import locale; print(locale.getpreferredencoding(False))"],
            root=self.root,
            runner=subprocess.run,
        )
        self.assertEqual("utf-8", result.stdout.strip().lower())

    def test_subprocess_runner_decodes_utf8_python_output(self) -> None:
        result = hook._run(
            [sys.executable, "-B", "-c", 'print("检查中文")'],
            root=self.root,
            runner=subprocess.run,
        )
        self.assertEqual("检查中文\n", result.stdout)

    def test_run_bounds_captured_stdout_and_stderr(self) -> None:
        command = [
            sys.executable,
            "-B",
            "-c",
            "import sys; sys.stdout.write('o' * 1000000 + 'stdout-tail'); sys.stderr.write('e' * 1000000 + 'stderr-tail')",
        ]

        result = hook._run(command, root=self.root, runner=subprocess.run)

        self.assertEqual(0, result.returncode)
        self.assertLessEqual(len(result.stdout.encode("utf-8")), 65536)
        self.assertLessEqual(len(result.stderr.encode("utf-8")), 65536)
        self.assertTrue(result.stdout.endswith("stdout-tail"))
        self.assertTrue(result.stderr.endswith("stderr-tail"))

    def test_run_enforces_timeout_with_bounded_partial_output(self) -> None:
        command = [
            sys.executable,
            "-B",
            "-c",
            "import sys,time; print('timeout-output'); sys.stdout.flush(); time.sleep(5)",
        ]

        with self.assertRaises(subprocess.TimeoutExpired) as raised:
            hook._run(command, root=self.root, runner=subprocess.run, timeout=0.5)

        output = raised.exception.output or b""
        self.assertLessEqual(len(output), hook.MAX_CAPTURE_BYTES)
        self.assertIn(b"timeout-output", output)

    def test_stop_does_not_inherit_remote_backend_override(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        child_envs: list[dict[str, str] | None] = []
        previous = os.environ.get("LINGXI_TEST_BASE_URL")
        previous_secret = os.environ.get("AWS_SECRET_ACCESS_KEY")
        os.environ["LINGXI_TEST_BASE_URL"] = "https://example.invalid"
        os.environ["AWS_SECRET_ACCESS_KEY"] = "hook-test-secret-sentinel"

        def runner(command, **kwargs):
            child_envs.append(kwargs.get("env"))
            return SimpleNamespace(returncode=0, stdout="ok\n", stderr="")

        try:
            self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))
        finally:
            if previous is None:
                os.environ.pop("LINGXI_TEST_BASE_URL", None)
            else:
                os.environ["LINGXI_TEST_BASE_URL"] = previous
            if previous_secret is None:
                os.environ.pop("AWS_SECRET_ACCESS_KEY", None)
            else:
                os.environ["AWS_SECRET_ACCESS_KEY"] = previous_secret

        self.assertTrue(child_envs)
        self.assertTrue(all(env is not None for env in child_envs))
        self.assertTrue(all("LINGXI_TEST_BASE_URL" not in env for env in child_envs if env is not None))
        self.assertTrue(
            all("AWS_SECRET_ACCESS_KEY" not in env for env in child_envs if env is not None),
            "test subprocesses must not inherit cloud credential variables",
        )

    def test_successful_batch_resets_retry_budget_even_if_state_file_cannot_be_deleted(self) -> None:
        first_source = self.root / "Tools" / "first.swift"
        first_source.write_text("struct First {}\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(first_source)))

        def fail_integrity(command, **kwargs):
            if command[-1] == "Tools/verify_swift_integrity.py":
                return subprocess.CompletedProcess(command, 1, "", "first-batch failure")
            return subprocess.CompletedProcess(command, 0, "ok\n", "")

        self.assertEqual(0, self.capture(self.stop_payload(), runner=fail_integrity))
        self.assertEqual("block", json.loads(self.stdout.getvalue()).get("decision"))

        state_path = hook._state_path(self.state_dir, self.session_id, self.root)
        markers = hook._dirty_markers(self.state_dir, self.session_id, self.root)
        self.assertEqual(1, len(markers))
        markers[0].unlink()
        original_unlink = Path.unlink

        def deny_state_unlink(path, *args, **kwargs):
            if path == state_path:
                raise PermissionError("simulated state lock")
            return original_unlink(path, *args, **kwargs)

        self.stdout.seek(0)
        self.stdout.truncate(0)
        with patch.object(Path, "unlink", deny_state_unlink):
            self.assertEqual(0, self.capture(self.stop_payload()))
        self.assertEqual("", self.stdout.getvalue())

        second_source = self.root / "Tools" / "second.swift"
        second_source.write_text("struct Second {}\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(second_source)))
        self.assertEqual(1, len(hook._dirty_markers(self.state_dir, self.session_id, self.root)))
        self.stdout.seek(0)
        self.stdout.truncate(0)
        self.assertEqual(0, self.capture(self.stop_payload(), runner=fail_integrity))
        decision = json.loads(self.stdout.getvalue())
        self.assertEqual("block", decision.get("decision"))
        self.assertIn("第 1/2 次", decision.get("reason", ""))

    def test_successful_stop_keeps_edits_that_arrive_during_validation(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        calls: list[list[str]] = []
        wrote_during_check = False

        def runner(command, **kwargs):
            nonlocal wrote_during_check
            calls.append(list(command))
            if not wrote_during_check:
                wrote_during_check = True
                self.assertEqual(0, self.capture(self.edit_payload(source)))
            return SimpleNamespace(returncode=0, stdout="ok\n", stderr="")

        self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))
        self.assertTrue(calls)
        next_stop_calls: list[list[str]] = []
        self.assertEqual(
            0,
            self.capture(
                self.stop_payload(),
                runner=lambda command, **kwargs: (
                    next_stop_calls.append(list(command))
                    or SimpleNamespace(returncode=0, stdout="ok\n", stderr="")
                ),
            ),
        )
        self.assertTrue(next_stop_calls, "a write during validation must remain pending for the next Stop")

    def test_successful_stop_does_not_reblock_after_stop_hook_is_active(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))

        def write_during_check(command, **kwargs):
            self.assertEqual(0, self.capture(self.edit_payload(source)))
            return subprocess.CompletedProcess(command, 0, "ok\n", "")

        self.assertEqual(0, self.capture(self.stop_payload(), runner=write_during_check))
        first_decision = json.loads(self.stdout.getvalue())
        self.assertEqual("block", first_decision.get("decision"))

        self.stdout.seek(0)
        self.stdout.truncate(0)
        repeated_stop = self.stop_payload()
        repeated_stop["stop_hook_active"] = True
        self.assertEqual(0, self.capture(repeated_stop, runner=write_during_check))
        second_decision = json.loads(self.stdout.getvalue())
        self.assertNotEqual("block", second_decision.get("decision"))
        self.assertTrue(second_decision.get("systemMessage"))

    def test_cli_launcher_does_not_import_repository_json_module(self) -> None:
        local_tmp = Path(self.temp.name) / "isolated temp"
        local_tmp.mkdir()
        state_root = (
            self.state_dir / "Lingxi" / "ClaudeCodeQualityHook"
            if os.name == "nt"
            else local_tmp / "lingxi-claude-hooks"
        )
        self.state_dir.mkdir()
        copied_hook = self.root / "Tools" / "claude_code_quality_hook.py"
        shutil.copyfile(Path(hook.__file__), copied_hook)
        sentinel = Path(self.temp.name) / "shadow-imported.txt"
        (self.root / "Tools" / "json.py").write_text(
            f"open({str(sentinel)!r}, 'w', encoding='utf-8').write('shadowed')\nraise SystemExit(0)\n",
            encoding="utf-8",
        )
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        payload = self.edit_payload(source)
        payload["cwd"] = str(self.root)
        env = os.environ.copy()
        env.update(
            LOCALAPPDATA=str(self.state_dir),
            TMPDIR=str(local_tmp),
            CLAUDE_PROJECT_DIR=str(self.root),
            PYTHONUTF8="1",
        )
        process = subprocess.run(
            [sys.executable, "-B", str(copied_hook)],
            input=json.dumps(payload, ensure_ascii=False),
            cwd=self.root,
            env=env,
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=30,
        )

        self.assertEqual(0, process.returncode, process.stderr)
        self.assertFalse(sentinel.exists(), "script launch must not import repository Tools/json.py")
        self.assertEqual(1, len(hook._dirty_markers(state_root, self.session_id, self.root)))

        isolated_payload = dict(payload, session_id="isolated-session")
        isolated_process = subprocess.run(
            [sys.executable, "-B", "-I", "-X", "utf8", str(copied_hook)],
            input=json.dumps(isolated_payload, ensure_ascii=False),
            cwd=self.root,
            env=env,
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=30,
        )
        self.assertEqual(0, isolated_process.returncode, isolated_process.stderr)
        self.assertFalse(sentinel.exists())
        self.assertEqual(
            1,
            len(hook._dirty_markers(state_root, "isolated-session", self.root)),
            "the configured isolated launcher must still register the edit",
        )

    def test_main_decodes_utf8_event_payload_independent_of_stdin_locale(self) -> None:
        (self.root / ".git").mkdir()
        source = self.root / "Tools" / "文" / "珍" / "斁.py"
        source.parent.mkdir(parents=True)
        source.write_text("value = 1\n", encoding="utf-8")
        payload = self.edit_payload(source)
        payload["cwd"] = str(self.root)
        raw_stdin = io.TextIOWrapper(
            io.BytesIO(json.dumps(payload, ensure_ascii=False).encode("utf-8")), encoding="cp1252"
        )
        output = io.StringIO()

        with patch.object(sys, "stdin", raw_stdin), patch.object(
            hook, "_default_state_dir", return_value=self.state_dir
        ), contextlib.redirect_stdout(output):
            result = hook.main()

        self.assertEqual(0, result)
        self.assertEqual(1, len(hook._dirty_markers(self.state_dir, self.session_id, self.root)))

    def test_cli_repair_cycle_preserves_pending_work_across_processes(self) -> None:
        """A failed PostToolUse must still block a separate Stop process."""
        local_state = Path(self.temp.name) / "local state"
        local_state.mkdir()
        nested = self.root / "nested cwd"
        nested.mkdir()
        (self.root / ".git").write_text("gitdir: unused-fixture\n", encoding="utf-8")
        for checker in ("verify_swift_integrity.py", "ci_guardrails.py"):
            (self.root / "Tools" / checker).write_text(
                "from pathlib import Path\nassert Path('Tests').is_dir()\n", encoding="utf-8"
            )
        (self.root / "Tests" / "test_fixture.py").write_text(
            "import unittest\n"
            "class Smoke(unittest.TestCase):\n"
            "    def test_ok(self): self.assertEqual(2 + 2, 4)\n",
            encoding="utf-8",
        )
        state_root = local_state if os.name == "nt" else local_state / "lingxi-claude-hooks"
        env = os.environ.copy()
        env.update(
            LOCALAPPDATA=str(local_state),
            TMPDIR=str(local_state),
            CLAUDE_PROJECT_DIR=str(self.root),
            PYTHONUTF8="1",
        )
        for name in ("LINGXI_TEST_BASE_URL", "LINGXI_TEST_ADMIN_TOKEN", "PYTHONIOENCODING"):
            env.pop(name, None)

        def invoke(payload):
            return subprocess.run(
                [sys.executable, "-B", "-I", "-X", "utf8", str(Path(hook.__file__).resolve())],
                input=json.dumps({**payload, "cwd": str(nested)}),
                cwd=nested,
                env=env,
                capture_output=True,
                text=True,
                encoding="utf-8",
                timeout=30,
            )

        source = self.root / "Tools" / "独立 file.py"
        source.write_text("return 1\n", encoding="utf-8")
        bad_edit = invoke(self.edit_payload(source))
        self.assertEqual(2, bad_edit.returncode, bad_edit.stderr)
        self.assertIn("SyntaxError", bad_edit.stderr)
        bad_stop = invoke(self.stop_payload())
        self.assertEqual(0, bad_stop.returncode, bad_stop.stderr)
        decision = json.loads(bad_stop.stdout)
        self.assertEqual("block", decision.get("decision"))
        self.assertIn("SyntaxError", decision.get("reason", ""))

        source.write_bytes(bytes.fromhex("efbbbf") + b"value = 1\n")
        fixed_edit = invoke(self.edit_payload(source))
        self.assertEqual(0, fixed_edit.returncode, fixed_edit.stderr)
        repaired_stop = invoke({**self.stop_payload(), "stop_hook_active": True})
        self.assertEqual(0, repaired_stop.returncode, repaired_stop.stderr)
        outcome = json.loads(repaired_stop.stdout)
        self.assertNotEqual("block", outcome.get("decision"))
        self.assertIn("通过", outcome.get("systemMessage", ""))
        quiet_stop = invoke(self.stop_payload())
        self.assertEqual((0, "", ""), (quiet_stop.returncode, quiet_stop.stdout, quiet_stop.stderr))
        self.assertEqual([], list(state_root.rglob("*.marker")))
        self.assertEqual([], list(state_root.rglob("*.json")))

    def test_posix_permission_validation_rejects_shared_unsticky_parent(self) -> None:
        with self.assertRaisesRegex(ValueError, "shared writable"):
            hook._validate_posix_state_permissions(
                parent_mode=0o777,
                parent_uid=0,
                state_mode=0o700,
                state_uid=1000,
                expected_uid=1000,
            )

    def test_posix_permission_validation_accepts_sticky_shared_parent_and_private_state(self) -> None:
        hook._validate_posix_state_permissions(
            parent_mode=0o1777,
            parent_uid=0,
            state_mode=0o700,
            state_uid=1000,
            expected_uid=1000,
        )

    def test_posix_permission_validation_rejects_public_or_foreign_state_directory(self) -> None:
        for state_mode, state_uid in ((0o755, 1000), (0o700, 1001)):
            with self.subTest(state_mode=oct(state_mode), state_uid=state_uid):
                with self.assertRaisesRegex(ValueError, "not private"):
                    hook._validate_posix_state_permissions(
                        parent_mode=0o1777,
                        parent_uid=0,
                        state_mode=state_mode,
                        state_uid=state_uid,
                        expected_uid=1000,
                    )

    def test_posix_state_directory_rejects_shared_unsticky_parent(self) -> None:
        if os.name == "nt":
            self.skipTest("POSIX temporary-directory permissions")
        shared_parent = Path(self.temp.name) / "shared-temp"
        shared_parent.mkdir()
        os.chmod(shared_parent, 0o777)
        try:
            with self.assertRaisesRegex(ValueError, "shared writable"):
                hook._secure_posix_state_dir(shared_parent)
        finally:
            os.chmod(shared_parent, 0o700)

    def test_posix_state_directory_rejects_precreated_public_directory(self) -> None:
        if os.name == "nt":
            self.skipTest("POSIX temporary-directory permissions")
        secure_parent = Path(self.temp.name) / "secure-temp"
        secure_parent.mkdir()
        state_dir = secure_parent / "lingxi-claude-hooks"
        state_dir.mkdir(mode=0o777)
        os.chmod(state_dir, 0o777)

        with self.assertRaisesRegex(ValueError, "not private"):
            hook._secure_posix_state_dir(secure_parent)

    def test_posix_state_directory_is_created_private(self) -> None:
        if os.name == "nt":
            self.skipTest("POSIX temporary-directory permissions")
        secure_parent = Path(self.temp.name) / "secure-temp"
        secure_parent.mkdir()

        state_dir = hook._secure_posix_state_dir(secure_parent)

        self.assertTrue(state_dir.is_dir())
        self.assertEqual(0o700, state_dir.stat().st_mode & 0o777)

    def test_windows_state_directory_rejects_reparse_redirect_after_local_base_check(self) -> None:
        if os.name != "nt":
            self.skipTest("Windows reparse-point path validation")

        local_base = self.root.resolve()
        state_path = local_base / "Lingxi" / "ClaudeCodeQualityHook"
        remote_target = Path(r"\\\\server\\share\\hook-state")
        original_resolve = Path.resolve

        def resolve_with_redirect(path, *args, **kwargs):
            if path == state_path:
                return remote_target
            return original_resolve(path, *args, **kwargs)

        class FakeDriveType:
            argtypes = None
            restype = None

            def __call__(self, path):
                return 4 if str(path).startswith("\\\\") else 3

        class FakeKernel32:
            GetDriveTypeW = FakeDriveType()

        previous = os.environ.get("LOCALAPPDATA")
        try:
            os.environ["LOCALAPPDATA"] = str(local_base)
            with patch.object(Path, "resolve", resolve_with_redirect), patch.object(
                hook.ctypes, "WinDLL", return_value=FakeKernel32
            ):
                with self.assertRaises(ValueError):
                    hook._default_state_dir()
        finally:
            if previous is None:
                os.environ.pop("LOCALAPPDATA", None)
            else:
                os.environ["LOCALAPPDATA"] = previous

    def test_windows_state_directory_uses_local_appdata_and_rejects_network_paths(self) -> None:
        if os.name != "nt":
            self.skipTest("native Windows path validation")
        previous = os.environ.get("LOCALAPPDATA")
        try:
            os.environ["LOCALAPPDATA"] = str(self.root)
            self.assertEqual(self.root / "Lingxi" / "ClaudeCodeQualityHook", hook._default_state_dir())
            os.environ["LOCALAPPDATA"] = r"\\server\share"
            with self.assertRaises(ValueError):
                hook._default_state_dir()
        finally:
            if previous is None:
                os.environ.pop("LOCALAPPDATA", None)
            else:
                os.environ["LOCALAPPDATA"] = previous

    def test_stale_cleanup_only_removes_expired_hook_owned_state(self) -> None:
        self.state_dir.mkdir()
        old_key = "a" * 24
        keep_key = "b" * 24
        old_dirty = self.state_dir / f"{old_key}.dirty"
        old_dirty.mkdir()
        old_marker = old_dirty / ("c" * 32 + ".marker")
        old_marker.touch()
        old_state = self.state_dir / f"{old_key}.json"
        old_state.write_text("{}", encoding="utf-8")
        keep_dirty = self.state_dir / f"{keep_key}.dirty"
        keep_dirty.mkdir()
        keep_marker = keep_dirty / ("d" * 32 + ".marker")
        keep_marker.touch()
        unrelated = self.state_dir / "unrelated.tmp"
        unrelated.write_text("keep", encoding="utf-8")
        old_time = 1
        os.utime(old_marker, (old_time, old_time))
        old_state.write_text("{}", encoding="utf-8")
        os.utime(old_state, (old_time, old_time))

        hook._cleanup_expired_state(
            self.state_dir,
            current_session_id="current-session",
            current_root=self.root,
        )

        self.assertFalse(old_marker.exists())
        self.assertFalse(old_state.exists())
        self.assertTrue(keep_marker.exists())
        self.assertTrue(unrelated.exists())

    def test_stop_sanitizes_parent_python_encoding_environment(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        previous_utf8 = os.environ.get("PYTHONUTF8")
        previous_io = os.environ.get("PYTHONIOENCODING")
        os.environ["PYTHONUTF8"] = "1"
        os.environ["PYTHONIOENCODING"] = "utf-8"
        child_envs: list[dict[str, str] | None] = []

        def runner(command, **kwargs):
            child_envs.append(kwargs.get("env"))
            return SimpleNamespace(returncode=0, stdout="ok\n", stderr="")

        try:
            self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))
        finally:
            if previous_utf8 is None:
                os.environ.pop("PYTHONUTF8", None)
            else:
                os.environ["PYTHONUTF8"] = previous_utf8
            if previous_io is None:
                os.environ.pop("PYTHONIOENCODING", None)
            else:
                os.environ["PYTHONIOENCODING"] = previous_io

        self.assertTrue(child_envs)
        self.assertTrue(all(env is not None for env in child_envs))
        self.assertTrue(all(env.get("PYTHONUTF8") == "1" for env in child_envs if env is not None))
        self.assertTrue(all("PYTHONIOENCODING" not in env for env in child_envs if env is not None))

    def test_stop_without_code_edits_does_not_run_the_suite(self) -> None:
        calls: list[list[str]] = []

        def runner(command, **kwargs):
            calls.append(list(command))
            return SimpleNamespace(returncode=0, stdout="ok\n", stderr="")

        self.assertEqual(0, self.capture(self.stop_payload(), runner=runner))
        self.assertEqual([], calls)


if __name__ == "__main__":
    unittest.main()
