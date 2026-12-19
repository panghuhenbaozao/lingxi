import importlib.util
import json
import pathlib
import re
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
MODULE_PATH = ROOT / "Tools" / "ci_guardrails.py"
WORKFLOWS_DIR = ROOT / ".github" / "workflows"

spec = importlib.util.spec_from_file_location("ci_guardrails", MODULE_PATH)
ci_guardrails = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(ci_guardrails)


def _workflow_text(name):
    return (WORKFLOWS_DIR / name).read_text(encoding="utf-8")


def _trigger_block(text):
    match = re.search(r"^on:\n(.*?)^[A-Za-z_][\w-]*:", text, re.MULTILINE | re.DOTALL)
    return match.group(1) if match else ""


def _job_block(text, job_name):
    pattern = re.compile(
        r"^  " + re.escape(job_name) + r":\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)",
        re.MULTILINE | re.DOTALL,
    )
    match = pattern.search(text)
    return match.group(1) if match else ""


class GuardrailTests(unittest.TestCase):
    def test_repository_passes_current_guardrails(self):
        errors, _warnings = ci_guardrails.evaluate()
        self.assertEqual([], errors)

    def test_forbidden_patterns_detected(self):
        sample = 'try! foo()\n_ = x as! String\n_ = URL(string: "https://example.com")!\nprint("x")\nDispatchQueue.main.sync {}\n'
        hits = []
        for label, pattern in ci_guardrails.FORBIDDEN_SWIFT:
            if pattern.search(sample):
                hits.append(label)
        self.assertEqual({"try!", "as!", "URL(string:...)!", "print(", "DispatchQueue.main.sync"}, set(hits))

    def test_force_cast_and_url_force_unwrap_reported_by_file_scanner(self):
        errs = ci_guardrails.forbidden_errors_for_file(
            "Shared/Sample.swift",
            'let s = obj as! String\nlet u = URL(string: "https://example.com")!\n',
        )
        self.assertEqual(2, len(errs))
        self.assertIn("as!", errs[0])
        self.assertIn("URL(string:...)!", errs[1])

    def test_app_and_keyboard_uiimage_data_pattern_detected(self):
        app_errs = ci_guardrails.forbidden_errors_for_file("App/Views/SampleView.swift", "let img = UIImage(data: raw)")
        kb_errs = ci_guardrails.forbidden_errors_for_file("Keyboard/UI/Panel.swift", "let img = UIImage(data: raw)")
        self.assertEqual(1, len(app_errs))
        self.assertEqual(1, len(kb_errs))
        self.assertIn("UIImage(data:", kb_errs[0])

    def test_fatal_error_allowlist(self):
        allowed = 'fatalError("init(coder:) has not been implemented")'
        rejected = 'fatalError("boom")'
        self.assertTrue(ci_guardrails.FATAL_ERROR_OK.search(allowed))
        self.assertFalse(ci_guardrails.FATAL_ERROR_OK.search(rejected))

    def test_design_md_changelog_is_rejected(self):
        self.assertEqual([], ci_guardrails.design_doc_errors("# Design\n\n## 1. Rules\n"))
        errs = ci_guardrails.design_doc_errors("# Design\n\n## Changelog\n- v1\n")
        self.assertEqual(1, len(errs))
        self.assertIn("CHANGELOG.md", errs[0])

    def test_test_line_ceiling_ratchet_enforced(self):
        allowlist = ci_guardrails.load_allowlist()
        self.assertEqual(800, allowlist.get("default_max_test_swift_lines"))
        self.assertIn("Tests/LingxiTests.swift", allowlist.get("test_max_swift_lines", {}))
        errors, warnings = ci_guardrails.line_limit_errors(allowlist)
        self.assertEqual([], errors)
        self.assertEqual([], warnings)


class WorkflowGuardrailTests(unittest.TestCase):
    """P2-2: PR CI workflow + deployment guards that must never run on pull_request."""

    def test_pr_checks_workflow_triggers_on_pull_request(self):
        text = _workflow_text("pr-checks.yml")
        triggers = _trigger_block(text)
        self.assertRegex(triggers, r"(?m)^\s*pull_request:")
        self.assertIn("workflow_dispatch:", triggers)

    def test_pr_checks_workflow_runs_windows_and_linux_runnable_checks(self):
        text = _workflow_text("pr-checks.yml")
        self.assertIn("node --test Tests/*.mjs", text)
        self.assertIn('python -m unittest discover -s Tests -p "test_*.py"', text)
        self.assertIn("python -X utf8 -B Tools/ci_guardrails.py", text)
        self.assertIn("python Server/lingxi_server.py --self-test", text)
        self.assertIn("yaml.safe_load", text)
        self.assertIn("json.loads", text)
        self.assertIn("runs-on: ubuntu-latest", text)
        self.assertNotIn("xcodebuild", text)
        self.assertNotIn("macos-", text)

    def test_pr_checks_workflow_declares_read_only_permissions(self):
        text = _workflow_text("pr-checks.yml")
        self.assertIn("permissions:\n  contents: read", text)

    def test_workflow_files_are_valid_yaml_with_jobs(self):
        try:
            import yaml  # type: ignore
        except ImportError:
            self.skipTest("PyYAML not installed")
        workflow_paths = sorted(WORKFLOWS_DIR.glob("*.yml"))
        self.assertTrue(workflow_paths)
        for path in workflow_paths:
            with self.subTest(workflow=path.name):
                data = yaml.safe_load(path.read_text(encoding="utf-8"))
                self.assertIsInstance(data, dict)
                self.assertIsInstance(data.get("jobs"), dict)
                self.assertTrue(data["jobs"])

    def test_deploy_worker_triggers_on_pull_request_and_push_main(self):
        text = _workflow_text("deploy-worker.yml")
        triggers = _trigger_block(text)
        self.assertRegex(triggers, r"(?m)^\s*pull_request:")
        self.assertRegex(triggers, r"(?m)^\s*push:\n\s+branches:\s*\[main\]")
        self.assertIn("workflow_dispatch:", triggers)

    def test_deploy_worker_deploy_jobs_are_guarded_against_pull_request(self):
        text = _workflow_text("deploy-worker.yml")
        for job_name in ("deploy-staging", "deploy-production"):
            with self.subTest(job=job_name):
                block = _job_block(text, job_name)
                self.assertTrue(block, f"missing job {job_name}")
                guard_match = re.search(r"(?m)^\s{4}if:\s*(.+)$", block)
                self.assertIsNotNone(guard_match, f"{job_name} has no job-level if guard")
                guard = guard_match.group(1)
                self.assertIn("github.event_name == 'workflow_dispatch'", guard)
                self.assertIn("github.event_name == 'push'", guard)
                self.assertIn("github.ref == 'refs/heads/main'", guard)
                self.assertNotIn("pull_request", guard)

    def test_deploy_worker_test_job_has_no_deploy_guard(self):
        text = _workflow_text("deploy-worker.yml")
        block = _job_block(text, "test")
        self.assertTrue(block)
        self.assertNotRegex(block, r"(?m)^    if:")

    def test_deploy_worker_probes_both_production_entrypoints_and_uploads_evidence(self):
        text = _workflow_text("deploy-worker.yml")
        production = _job_block(text, "deploy-production")
        self.assertIn("--url https://lingxi-ime.pages.dev", production)
        self.assertIn("--url https://lingxi-cloud.1455952.workers.dev", production)
        self.assertIn("--contract", production)
        self.assertIn("--report-json", production)
        self.assertIn("Tools/check_release_evidence.py", production)
        self.assertIn("actions/upload-artifact@v4", production)
        self.assertIn("if: always()", production)
        self.assertIn("APPLE_CLIENT_ID_PROD", production)
        staging = _job_block(text, "deploy-staging")
        self.assertIn("--contract", staging)
        self.assertIn("--report-json", staging)
        self.assertIn("actions/upload-artifact@v4", staging)
        self.assertIn("vars.APPLE_CLIENT_ID", staging)
        self.assertIn("vars.STAGING_URL", staging)

    def test_build_ipa_records_and_uploads_commit_bound_evidence(self):
        text = _workflow_text("build-ipa.yml")
        self.assertIn("verify_ipa.py Lingxi-unsigned.ipa > ../release-evidence/verify_ipa.json", text)
        self.assertIn("release-evidence.json", text)
        self.assertIn('"commit": os.environ["GITHUB_SHA"]', text)
        self.assertIn("Tools/check_release_evidence.py", text)
        self.assertIn("--no-probe", text)
        upload_step = text.split("name: Upload Test Results and Build Logs", 1)
        self.assertEqual(2, len(upload_step), "diagnostics upload step missing")
        self.assertIn("if: always()", upload_step[1][:200])
        self.assertIn("release-evidence/verify_ipa.json", upload_step[1])
        self.assertIn("release-evidence/release-evidence.json", upload_step[1])
        self.assertIn("LingxiTests.xcresult", upload_step[1])
        self.assertIn("test.log", upload_step[1])
        self.assertIn("release.log", upload_step[1])

    def test_artifact_uploads_do_not_include_secret_material(self):
        for name in ("deploy-worker.yml", "build-ipa.yml", "pr-checks.yml"):
            text = _workflow_text(name)
            for block in re.split(r"(?m)^\s*- name:", text)[1:]:
                if "upload-artifact" not in block:
                    continue
                with self.subTest(workflow=name):
                    lower = block.lower()
                    self.assertNotIn("secret", lower)
                    self.assertNotIn(".env", lower)
                    self.assertNotIn("admin-token", lower)
                    self.assertNotIn("lingxi-secrets", lower)

    def test_probe_and_evidence_tools_exist_and_compile(self):
        for relative in ("Tools/probe_backend.py", "Tools/check_release_evidence.py"):
            path = ROOT / relative
            self.assertTrue(path.is_file(), relative)
            source = path.read_text(encoding="utf-8")
            compile(source, str(path), "exec")
        allowlist = json.loads((ROOT / "Tools" / "ci_guardrails_allowlist.json").read_text(encoding="utf-8"))
        self.assertEqual(800, allowlist["default_max_test_swift_lines"])


if __name__ == "__main__":
    unittest.main()
