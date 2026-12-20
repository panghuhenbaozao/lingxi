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
        self.assertEqual([], ci_guardrails.forbidden_errors_for_file("Shared/Sample.swift", '// do not call fatalError("boom")\n'))
        self.assertEqual(1, len(ci_guardrails.forbidden_errors_for_file("Shared/Sample.swift", 'fatalError("boom")\n')))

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
        self.assertIn("python -X utf8 -B Tools/verify_swift_integrity.py", text)
        self.assertIn("python -X utf8 -B Tools/ci_guardrails.py", text)
        self.assertIn("python -X utf8 -B Tools/check_docs_stats.py", text)
        self.assertIn("python -X utf8 -B Tools/check_d1_migrations.py CloudflareWorker/migrations", text)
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

    def test_pr_checks_installs_pyyaml_before_python_tests(self):
        text = _workflow_text("pr-checks.yml")
        install = text.find("pip install --quiet pyyaml")
        tests = text.find('python -m unittest discover -s Tests -p "test_*.py"')
        self.assertGreaterEqual(install, 0, "PyYAML install step missing")
        self.assertLess(install, tests, "PyYAML must be installed before Python tests so YAML guardrail tests do not skip")

    def test_deploy_worker_triggers_on_pull_request_and_push_main(self):
        text = _workflow_text("deploy-worker.yml")
        triggers = _trigger_block(text)
        self.assertRegex(triggers, r"(?m)^\s*pull_request:")
        self.assertRegex(triggers, r"(?m)^\s*push:\n\s+branches:\s*\[main\]")
        self.assertIn("workflow_dispatch:", triggers)
        for section in ("pull_request", "push"):
            block = triggers.split(section, 1)[1].split("  push:" if section == "pull_request" else "concurrency:", 1)[0]
            self.assertIn('"Server/**"', block, f"{section} paths must include Server/**")
            self.assertIn('"docs/api/contract.json"', block, f"{section} paths must include docs/api/contract.json")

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


def _yaml_workflow(name):
    try:
        import yaml  # type: ignore
    except ImportError:
        raise unittest.SkipTest("PyYAML not installed")
    return yaml.safe_load(_workflow_text(name))


def _job_step_runs(job, name_fragment):
    return [
        step.get("run", "")
        for step in job.get("steps", [])
        if step.get("run") and name_fragment in str(step.get("name", ""))
    ]


class ReleaseOpsHardeningTests(unittest.TestCase):
    """P1-11: D1 bookmark evidence, pre-deploy migration guard, rollback guidance."""

    def test_deploy_worker_captures_d1_bookmark_into_evidence_dirs(self):
        text = _workflow_text("deploy-worker.yml")
        staging = _job_block(text, "deploy-staging")
        production = _job_block(text, "deploy-production")
        self.assertIn("release-evidence-staging/d1-time-travel-bookmark.json", staging)
        self.assertIn("release-evidence-production/d1-time-travel-bookmark.json", production)
        self.assertIn("wrangler d1 time-travel info", staging)
        self.assertIn("wrangler d1 time-travel info", production)
        # Both artifact uploads include the evidence directories that hold the bookmark metadata.
        self.assertIn("path: release-evidence-staging/", staging)
        self.assertIn("path: release-evidence-production/", production)
        # No raw D1 export/backup command is run or uploaded from the deploy workflow.
        self.assertNotIn("wrangler d1 export", text)
        self.assertNotIn("d1-backup-", text)
        # The evidence checker is invoked with the bookmark requirement in production.
        check_steps = [block for block in production.split("- name:") if "check_release_evidence.py" in block]
        self.assertTrue(check_steps)
        self.assertIn("--require-d1-bookmark", check_steps[0])

    def test_deploy_worker_guards_pre_deploy_migrations_before_apply(self):
        data = _yaml_workflow("deploy-worker.yml")
        guard_script = (ROOT / "Tools" / "check_d1_migrations.py").read_text(encoding="utf-8")
        for needle in ("DROP TABLE", "DROP COLUMN", "RENAME TO", "DELETE FROM", "ALTER TABLE"):
            self.assertIn(needle, guard_script)
        self.assertIn("migrations_post_deploy", guard_script)
        for job_name in ("deploy-staging", "deploy-production"):
            job = data["jobs"][job_name]
            runs = [step.get("run", "") for step in job["steps"]]
            guard_idx = next(
                (i for i, run in enumerate(runs) if "check_d1_migrations.py" in run),
                None,
            )
            self.assertIsNotNone(guard_idx, f"{job_name}: migration guard step missing")
            apply_idx = next(
                (i for i, run in enumerate(runs) if "d1 migrations apply" in run),
                None,
            )
            self.assertIsNotNone(apply_idx, f"{job_name}: migrations apply step missing")
            self.assertLess(guard_idx, apply_idx, f"{job_name}: guard must run before migrations apply")
        # Production bookmark is captured before the guard and before migrations apply.
        production = _job_block(_workflow_text("deploy-worker.yml"), "deploy-production")
        bookmark_idx = production.index("d1-time-travel-bookmark.json")
        guard_idx = production.index("check_d1_migrations.py")
        apply_idx = production.index("npx wrangler d1 migrations apply")
        self.assertLess(bookmark_idx, guard_idx)
        self.assertLess(guard_idx, apply_idx)

    def test_migration_guard_script_allows_safe_and_blocks_destructive_sql(self):
        import subprocess
        import tempfile

        data = _yaml_workflow("deploy-worker.yml")
        guard_runs = _job_step_runs(data["jobs"]["deploy-production"], "预部署迁移破坏性语句守卫")
        self.assertEqual(1, len(guard_runs))
        self.assertIn("check_d1_migrations.py", guard_runs[0])
        guard_path = ROOT / "Tools" / "check_d1_migrations.py"
        safe_sql = (
            "-- comment mentioning DROP TABLE and DELETE FROM is fine\n"
            "ALTER TABLE passkey_challenges ADD COLUMN mode TEXT NOT NULL DEFAULT 'login';\n"
            "CREATE TABLE t (id TEXT, user_id TEXT REFERENCES users(id) ON DELETE CASCADE);\n"
            "INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (5, 'x');\n"
            "CREATE TABLE note (text TEXT DEFAULT 'DROP TABLE literal');\n"
        )
        cases = {
            "DROP TABLE IF EXISTS clipboard_relays;": 1,
            "ALTER TABLE users DROP COLUMN old;": 1,
            "ALTER TABLE users RENAME TO users_old;": 1,
            "DELETE FROM users WHERE id = 'x';": 1,
            "/* DROP TABLE hidden in block comment */ SELECT 1;": 0,
        }
        with tempfile.TemporaryDirectory(prefix="lingxi-migrations-") as tmp:
            root = pathlib.Path(tmp)
            (root / "0001_safe.sql").write_text(safe_sql, encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "-X", "utf8", "-B", str(guard_path), str(root)], text=True, encoding="utf-8", capture_output=True
            )
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)
            for index, (sql, expected) in enumerate(cases.items()):
                case_dir = root / f"case{index}"
                case_dir.mkdir()
                (case_dir / "0002_case.sql").write_text(sql + "\n", encoding="utf-8")
                case_result = subprocess.run(
                    [sys.executable, "-X", "utf8", "-B", str(guard_path), str(case_dir)], text=True, encoding="utf-8", capture_output=True
                )
                self.assertEqual(expected == 0, case_result.returncode == 0, sql + case_result.stdout)

    def test_rollback_step_references_time_travel_restore_and_bookmark(self):
        text = _workflow_text("deploy-worker.yml")
        production = _job_block(text, "deploy-production")
        rollback = production.split("- name: 失败自动回滚", 1)
        self.assertEqual(2, len(rollback), "rollback step missing")
        rollback_block = rollback[1]
        self.assertIn("rollback.log", rollback_block)
        self.assertIn("d1-time-travel-bookmark.json", rollback_block)
        self.assertIn("--bookmark", rollback_block)
        self.assertIn("time-travel restore", rollback_block)
        self.assertIn("steps.apply_migrations.outcome", rollback_block)
        self.assertIn("steps.post_deploy_migration.outcome", rollback_block)
        # CI must not auto-run the destructive restore: it is only logged/echoed for a human operator.
        restore_lines = [line for line in rollback_block.splitlines() if "time-travel restore" in line]
        self.assertTrue(restore_lines)
        for line in restore_lines:
            self.assertIn("echo", line, f"rollback must not execute time-travel restore: {line}")

    def test_post_deploy_0005_runs_only_after_deploy_and_probe(self):
        data = _yaml_workflow("deploy-worker.yml")
        production = data["jobs"]["deploy-production"]["steps"]
        names = [step.get("name", "") for step in production]
        deploy_idx = next(i for i, n in enumerate(names) if "发布到 100%" in n)
        probe_idx = next(i for i, n in enumerate(names) if "生产验收探测" in n)
        evidence_idx = next(i for i, n in enumerate(names) if "校验生产探测报告证据" in n)
        post_idx = next(i for i, n in enumerate(names) if "部署后迁移" in n)
        self.assertGreater(post_idx, deploy_idx)
        self.assertGreater(post_idx, probe_idx)
        self.assertGreater(post_idx, evidence_idx)
        post_run = production[post_idx].get("run", "")
        self.assertIn("migrations_post_deploy/0005_drop_legacy_relay.sql", post_run)
        # Pre-deploy migrations apply must not include the post-deploy 0005 file.
        apply_run = next(step.get("run", "") for step in production if "d1 migrations apply" in step.get("run", ""))
        self.assertNotIn("0005_drop_legacy_relay", apply_run)
        # Staging 0005 step still present, guarded by success() after smoke/evidence.
        staging = data["jobs"]["deploy-staging"]["steps"]
        staging_names = [step.get("name", "") for step in staging]
        staging_post_idx = next(i for i, n in enumerate(staging_names) if "部署后迁移" in n)
        staging_smoke_idx = next(i for i, n in enumerate(staging_names) if "staging 冒烟" in n)
        self.assertGreater(staging_post_idx, staging_smoke_idx)
        self.assertEqual("success()", staging[staging_post_idx].get("if"))
        self.assertIn("migrations_post_deploy/0005_drop_legacy_relay.sql", staging[staging_post_idx].get("run", ""))

    def test_deploy_artifacts_upload_only_bookmark_metadata_not_d1_exports(self):
        for name in ("deploy-worker.yml", "build-ipa.yml"):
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
                    self.assertNotIn("d1 export", lower)
                    self.assertNotIn("predeploy.sql", lower)
                    self.assertNotIn("backup.sql", lower)

    def test_build_ipa_compatibility_with_evidence_checker(self):
        data = _yaml_workflow("build-ipa.yml")
        steps = data["jobs"]["build-and-test"]["steps"]
        joined = "\n".join(step.get("run", "") for step in steps)
        self.assertIn("verify_ipa.json", joined)
        self.assertIn("Lingxi-unsigned.ipa.sha256", joined)
        self.assertIn("release-evidence.json", joined)
        self.assertIn("--backup-drill", joined)
        self.assertIn("backup-drill.json", joined)
        self.assertIn("Tools/check_release_evidence.py", joined)
        self.assertNotIn("--require-d1-bookmark", joined)
        upload = next(
            step for step in steps if step.get("uses") == "actions/upload-artifact@v4"
            and step.get("with", {}).get("name") == "Lingxi-build-diagnostics"
        )
        paths = str(upload["with"]["path"])
        for expected in (
            "release-evidence/verify_ipa.json",
            "release-evidence/release-evidence.json",
            "release-evidence/backup-drill.json",
            "release-evidence/Lingxi-unsigned.ipa.sha256",
            "LingxiTests.xcresult",
        ):
            self.assertIn(expected, paths)


if __name__ == "__main__":
    unittest.main()
