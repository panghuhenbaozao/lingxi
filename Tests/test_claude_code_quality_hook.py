"""Behavioral tests for the optional local Claude Code quality hooks."""
from __future__ import annotations

import contextlib
import importlib
import io
import json
import os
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

    def test_event_cwd_uses_git_root_when_checker_file_is_missing(self) -> None:
        worktree = Path(self.temp.name) / "git-worktree"
        (worktree / ".git").mkdir(parents=True)
        (worktree / "Tools").mkdir()
        (worktree / "Tests").mkdir()
        nested = worktree / "App" / "Views"
        nested.mkdir(parents=True)

        self.assertEqual(worktree.resolve(), hook._event_root({"cwd": str(nested)}, self.root))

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

    def test_stop_does_not_inherit_remote_backend_override(self) -> None:
        source = self.root / "Tools" / "sample.py"
        source.write_text("value = 1\n", encoding="utf-8")
        self.assertEqual(0, self.capture(self.edit_payload(source)))
        child_envs: list[dict[str, str] | None] = []
        previous = os.environ.get("LINGXI_TEST_BASE_URL")
        os.environ["LINGXI_TEST_BASE_URL"] = "https://example.invalid"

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

        self.assertTrue(child_envs)
        self.assertTrue(all(env is not None for env in child_envs))
        self.assertTrue(all("LINGXI_TEST_BASE_URL" not in env for env in child_envs if env is not None))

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
                [sys.executable, "-B", str(Path(hook.__file__).resolve())],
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
