"""Exercise Tools/check_release_evidence.py with local temp directories (no network)."""
import contextlib
import hashlib
import importlib.util
import io
import json
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
MODULE_PATH = ROOT / "Tools" / "check_release_evidence.py"

spec = importlib.util.spec_from_file_location("check_release_evidence", MODULE_PATH)
check_release_evidence = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(check_release_evidence)

COMMIT = "abcdef1234567890abcdef1234567890abcdef12"
PAGES = "https://lingxi-ime.pages.dev"
WORKER = "https://lingxi-cloud.1455952.workers.dev"


def probe_report(commit=COMMIT, passed=True, contract=True, urls=(PAGES, WORKER), version="5.3.0"):
    checks = []
    for base in urls:
        checks.append({
            "base": base, "name": "health", "method": "GET", "path": "/api/v1/health",
            "status": 200, "expected": "200", "ok": True,
            "detail": f"version={version} commit={commit[:12]}",
        })
        if "pages.dev" in base:
            checks.append({
                "base": base, "name": "pages_proxy", "method": "GET", "path": "/api/v1/health",
                "status": 200, "expected": "X-Lingxi-Pages-Proxy", "ok": True,
                "detail": "X-Lingxi-Pages-Proxy=v1",
            })
        checks.append({
            "base": base, "name": "admin_overview", "method": "GET",
            "path": "/api/v1/dashboard/overview", "status": 401, "expected": "401/403/503",
            "ok": True, "detail": "code=ADMIN_AUTH_REQUIRED",
        })
        for name in check_release_evidence.EXPECTED_CONTRACT_CHECKS:
            checks.append({
                "base": base, "name": name, "method": "POST", "path": "/api/v1/x",
                "status": 400, "expected": "400", "ok": True, "detail": "code=BAD_REQUEST",
            })
    return {
        "schema_version": 1,
        "tool": "probe_backend.py",
        "generated_at": "2026-12-20T00:00:00Z",
        "urls": list(urls),
        "attempts": 1,
        "expect_version": version,
        "expect_commit": commit[:12],
        "commit": commit[:12],
        "contract": contract,
        "admin_token_checked": False,
        "passed": passed,
        "issues": [] if passed else ["health returned 500"],
        "checks": checks,
    }


def verify_report():
    return {
        "status": "ok",
        "app_bundle_id": "com.lingxi.ime",
        "keyboard_bundle_id": "com.lingxi.ime.keyboard",
        "app_id_count": 2,
        "version": "5.3.0",
        "build": "42",
        "offline_resources_present": True,
        "signature_verified": False,
    }


class EvidenceFixture:
    def __init__(self, directory: pathlib.Path):
        self.directory = directory
        self.ipa_bytes = b"PK\x03\x04fake-ipa-bytes"
        self.ipa_digest = hashlib.sha256(self.ipa_bytes).hexdigest()

    def write(self, relative, content):
        path = self.directory / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, (dict, list)):
            content = json.dumps(content, ensure_ascii=False, indent=2)
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content, encoding="utf-8")
        return path

    def build_valid(self, commit=COMMIT, version="5.3.0"):
        self.write("probe-report-production.json", probe_report(commit=commit, version=version))
        self.write("verify_ipa.json", verify_report())
        self.write("Lingxi-unsigned.ipa", self.ipa_bytes)
        self.write(
            "Lingxi-unsigned.ipa.sha256",
            f"{self.ipa_digest}  Lingxi-unsigned.ipa\n",
        )
        self.write("LingxiTests.xcresult/Info.plist", b"plist-bytes")
        self.write(
            "release-evidence.json",
            {
                "commit": commit,
                "verify_ipa": verify_report(),
                "ipa_sha256": self.ipa_digest,
                "ipa_filename": "Lingxi-unsigned.ipa",
                "xcresult": "LingxiTests.xcresult",
                "backend_version": version,
            },
        )
        return self


class CheckReleaseEvidenceTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="lingxi-evidence-")
        self.root = pathlib.Path(self._tmp.name)
        self.fixture = EvidenceFixture(self.root).build_valid()

    def tearDown(self):
        self._tmp.cleanup()

    def evaluate(self, **kwargs):
        return check_release_evidence.evaluate(self.root, COMMIT, **kwargs)

    def test_complete_evidence_for_commit_passes(self):
        issues, summary = self.evaluate(expect_version="5.3.0")
        self.assertEqual([], issues)
        self.assertIn("probe-report-production.json", summary["probe_reports"])
        self.assertIn("verify_ipa.json", summary["verify_ipa_reports"])
        self.assertIn("release-evidence.json", summary["manifests"])
        self.assertIn("LingxiTests.xcresult", summary["xcresults"])

    def test_full_sha_matches_short_evidence_commit(self):
        issues, _summary = self.evaluate()
        self.assertEqual([], issues)
        short_issues, _ = check_release_evidence.evaluate(self.root, COMMIT[:12])
        self.assertEqual([], short_issues)

    def test_missing_probe_report_fails(self):
        (self.root / "probe-report-production.json").unlink()
        issues, _ = self.evaluate()
        self.assertTrue(any("missing probe report" in issue for issue in issues), issues)

    def test_probe_report_for_other_commit_fails(self):
        self.fixture.write(
            "probe-report-production.json",
            probe_report(commit="0000000000000000000000000000000000000000"),
        )
        issues, _ = self.evaluate()
        self.assertTrue(any("no probe report is bound to commit" in issue for issue in issues), issues)

    def test_probe_report_without_contract_flag_fails(self):
        self.fixture.write("probe-report-production.json", probe_report(contract=False))
        issues, _ = self.evaluate()
        self.assertTrue(any("not run with --contract" in issue for issue in issues), issues)

    def test_probe_report_missing_contract_check_for_one_entrypoint_fails(self):
        report = probe_report()
        report["checks"] = [
            c for c in report["checks"]
            if not (c["base"] == WORKER and c["name"] == "contract_sync_pull_requires_auth")
        ]
        self.fixture.write("probe-report-production.json", report)
        issues, _ = self.evaluate()
        self.assertTrue(
            any("contract_sync_pull_requires_auth" in issue and WORKER in issue for issue in issues),
            issues,
        )

    def test_probe_report_missing_pages_proxy_check_fails(self):
        report = probe_report()
        report["checks"] = [c for c in report["checks"] if c["name"] != "pages_proxy"]
        self.fixture.write("probe-report-production.json", report)
        issues, _ = self.evaluate()
        self.assertTrue(any("pages_proxy" in issue and PAGES in issue for issue in issues), issues)

    def test_probe_report_failed_check_or_status_fails(self):
        report = probe_report()
        report["checks"][0]["ok"] = False
        report["checks"][0]["status"] = 500
        self.fixture.write("probe-report-production.json", report)
        issues, _ = self.evaluate()
        self.assertTrue(any("health" in issue and "failed" in issue for issue in issues), issues)

        self.fixture.write("probe-report-production.json", probe_report(passed=False))
        issues, _ = self.evaluate()
        self.assertTrue(any("not passing" in issue for issue in issues), issues)

    def test_probe_report_missing_required_url_fails(self):
        self.fixture.write("probe-report-production.json", probe_report(urls=(PAGES,)))
        issues, _ = self.evaluate()
        self.assertTrue(any(WORKER in issue and "no checks" in issue for issue in issues), issues)

    def test_probe_report_version_mismatch_fails(self):
        issues, _ = self.evaluate(expect_version="5.3.1")
        self.assertTrue(any("expect_version" in issue for issue in issues), issues)

    def test_probe_health_detail_commit_must_match_requested_commit(self):
        report = probe_report()
        for check in report["checks"]:
            if check["name"] == "health":
                check["detail"] = "version=5.3.0 commit=000000000000"
        self.fixture.write("probe-report-production.json", report)
        issues, _ = self.evaluate()
        self.assertTrue(
            any("recorded commit='000000000000'" in issue for issue in issues),
            issues,
        )

    def test_missing_verify_ipa_json_fails(self):
        (self.root / "verify_ipa.json").unlink()
        manifest = json.loads((self.root / "release-evidence.json").read_text(encoding="utf-8"))
        manifest.pop("verify_ipa")
        self.fixture.write("release-evidence.json", manifest)
        issues, _ = self.evaluate()
        self.assertTrue(any("missing verify_ipa JSON" in issue for issue in issues), issues)

    def test_invalid_verify_ipa_report_fails(self):
        bad = verify_report()
        bad["status"] = "error"
        bad["keyboard_bundle_id"] = "com.other.keyboard"
        bad["offline_resources_present"] = False
        self.fixture.write("verify_ipa.json", bad)
        issues, _ = self.evaluate()
        joined = " ".join(issues)
        self.assertIn("status='error'", joined)
        self.assertIn("keyboard_bundle_id", joined)
        self.assertIn("offline_resources_present", joined)

    def test_ipa_hash_mismatch_fails(self):
        self.fixture.write("Lingxi-unsigned.ipa", b"tampered-ipa-bytes")
        issues, _ = self.evaluate()
        self.assertTrue(any("SHA-256 mismatch" in issue for issue in issues), issues)

    def test_ipa_hash_missing_or_malformed_fails(self):
        self.fixture.write("Lingxi-unsigned.ipa.sha256", "not-a-hash\n")
        issues, _ = self.evaluate()
        self.assertTrue(any("no valid" in issue for issue in issues), issues)

        (self.root / "Lingxi-unsigned.ipa.sha256").unlink()
        issues, _ = self.evaluate()
        self.assertTrue(any("missing IPA SHA-256" in issue for issue in issues), issues)

    def test_manifest_hash_mismatch_fails(self):
        manifest = json.loads((self.root / "release-evidence.json").read_text(encoding="utf-8"))
        manifest["ipa_sha256"] = "f" * 64
        self.fixture.write("release-evidence.json", manifest)
        issues, _ = self.evaluate()
        self.assertTrue(any("ipa_sha256 does not match" in issue for issue in issues), issues)

    def test_missing_or_empty_xcresult_fails(self):
        (self.root / "LingxiTests.xcresult" / "Info.plist").unlink()
        (self.root / "LingxiTests.xcresult").rmdir()
        issues, _ = self.evaluate()
        self.assertTrue(any("missing xcresult" in issue for issue in issues), issues)

        self.fixture.write("LingxiTests.xcresult/Info.plist", b"")
        issues, _ = self.evaluate()
        self.assertTrue(any("xcresult bundle is empty" in issue for issue in issues), issues)

    def test_manifest_for_other_commit_fails(self):
        manifest = json.loads((self.root / "release-evidence.json").read_text(encoding="utf-8"))
        manifest["commit"] = "1111111111111111111111111111111111111111"
        self.fixture.write("release-evidence.json", manifest)
        issues, _ = self.evaluate()
        self.assertTrue(any("not bound to commit" in issue for issue in issues), issues)

    def test_missing_manifest_fails_commit_binding(self):
        (self.root / "release-evidence.json").unlink()
        issues, _ = self.evaluate()
        self.assertTrue(any("missing release evidence manifest" in issue for issue in issues), issues)

    def test_verify_ipa_json_with_commit_binds_evidence(self):
        (self.root / "release-evidence.json").unlink()
        report = verify_report()
        report["commit"] = COMMIT[:12]
        self.fixture.write("verify_ipa.json", report)
        issues, _ = self.evaluate()
        self.assertEqual([], issues)

    def test_optional_requirements_can_be_disabled(self):
        for name in ("probe-report-production.json", "verify_ipa.json", "Lingxi-unsigned.ipa.sha256",
                     "Lingxi-unsigned.ipa", "release-evidence.json"):
            (self.root / name).unlink()
        import shutil
        shutil.rmtree(self.root / "LingxiTests.xcresult")
        issues, _ = self.evaluate()
        self.assertTrue(issues)
        issues, _ = self.evaluate(require_probe=False, require_ipa=False, require_xcresult=False)
        self.assertEqual([], issues)

    def test_checker_output_inside_evidence_dir_is_ignored(self):
        check_release_evidence.main([
            "--dir", str(self.root), "--commit", COMMIT,
            "--report-json", str(self.root / "release-evidence-check.json"),
        ])
        issues, summary = self.evaluate()
        self.assertEqual([], issues)
        self.assertIn("release-evidence-check.json", summary.get("ignored", []))

    def test_cli_success_and_failure_exit_codes_and_report_json(self):
        output = io.StringIO()
        report_path = self.root / "out" / "check.json"
        with contextlib.redirect_stdout(output):
            code = check_release_evidence.main([
                "--dir", str(self.root), "--commit", COMMIT,
                "--expect-version", "5.3.0", "--report-json", str(report_path),
            ])
        self.assertEqual(0, code)
        self.assertIn("PASS: release evidence complete", output.getvalue())
        result = json.loads(report_path.read_text(encoding="utf-8"))
        self.assertTrue(result["ok"])
        self.assertEqual(COMMIT[:12], result["commit"])

        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = check_release_evidence.main(["--dir", str(self.root), "--commit", "0" * 40])
        self.assertEqual(1, code)
        self.assertIn("FAIL: no probe report is bound to commit", output.getvalue())

    def test_invalid_commit_argument_fails(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = check_release_evidence.main(["--dir", str(self.root), "--commit", "not-a-sha"])
        self.assertEqual(1, code)
        self.assertIn("invalid --commit", output.getvalue())

    def test_missing_directory_fails(self):
        issues, _summary = check_release_evidence.evaluate(self.root / "does-not-exist", COMMIT)
        self.assertTrue(any("evidence directory not found" in issue for issue in issues), issues)

    def test_d1_bookmark_is_optional_by_default(self):
        issues, summary = self.evaluate()
        self.assertEqual([], issues)
        self.assertEqual([], summary["d1_recovery"])
        self.assertFalse(summary["d1_bookmark"])

    def test_valid_d1_bookmark_json_is_accepted_and_listed(self):
        self.fixture.write(
            "d1-time-travel-bookmark.json",
            {"database_id": "db-1", "bookmark": "00000000-0000-0000-0000-000000000000",
             "current_timestamp": "2026-12-20T00:00:00Z"},
        )
        issues, summary = self.evaluate(require_d1_bookmark=True)
        self.assertEqual([], issues)
        self.assertIn("d1-time-travel-bookmark.json", summary["d1_recovery"])
        self.assertTrue(summary["d1_bookmark"])

    def test_valid_d1_bookmark_plain_text_and_recovery_alias_accepted(self):
        self.fixture.write(
            "d1-recovery.json",
            "Time Travel is enabled for lingxi-cloud-db\nBookmark: 00000000-0000-0000-0000-000000000000\n",
        )
        issues, summary = self.evaluate(require_d1_bookmark=True)
        self.assertEqual([], issues)
        self.assertIn("d1-recovery.json", summary["d1_recovery"])
        self.assertTrue(summary["d1_bookmark"])

    def test_nested_d1_bookmark_json_accepted(self):
        self.fixture.write("d1-time-travel-bookmark.json", {"data": {"bookmark": "abc-123"}})
        issues, _summary = self.evaluate(require_d1_bookmark=True)
        self.assertEqual([], issues)

    def test_empty_d1_bookmark_fails(self):
        self.fixture.write("d1-time-travel-bookmark.json", "   \n")
        issues, summary = self.evaluate()
        self.assertTrue(any("D1 bookmark evidence is empty" in issue for issue in issues), issues)
        self.assertFalse(summary["d1_bookmark"])

    def test_d1_bookmark_with_raw_sql_export_fails(self):
        self.fixture.write(
            "d1-time-travel-bookmark.json",
            "INSERT INTO users (id, email) VALUES ('u1', 'a@example.com');\n",
        )
        issues, summary = self.evaluate()
        joined = " ".join(issues)
        self.assertIn("SQL INSERT statement", joined)
        self.assertFalse(summary["d1_bookmark"])

    def test_d1_bookmark_with_raw_user_json_keys_fails(self):
        self.fixture.write(
            "d1-time-travel-bookmark.json",
            {"bookmark": "abc", "rows": [{"user_id": "u1", "email": "a@example.com"}]},
        )
        issues, summary = self.evaluate()
        joined = " ".join(issues)
        self.assertIn("raw user-data/export key", joined)
        self.assertFalse(summary["d1_bookmark"])

    def test_d1_bookmark_unavailable_status_fails(self):
        self.fixture.write("d1-time-travel-bookmark.json", {"status": "unavailable"})
        issues, summary = self.evaluate()
        self.assertTrue(any("status='unavailable'" in issue for issue in issues), issues)
        self.assertFalse(summary["d1_bookmark"])

    def test_require_d1_bookmark_flag_requires_presence(self):
        issues, _summary = self.evaluate(require_d1_bookmark=True)
        self.assertTrue(any("missing D1 Time Travel bookmark evidence" in issue for issue in issues), issues)

        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = check_release_evidence.main([
                "--dir", str(self.root), "--commit", COMMIT, "--require-d1-bookmark",
            ])
        self.assertEqual(1, code)
        self.assertIn("missing D1 Time Travel bookmark evidence", output.getvalue())

        self.fixture.write("d1-time-travel-bookmark.json", {"bookmark": "00000000-0000-0000-0000-000000000000"})
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = check_release_evidence.main([
                "--dir", str(self.root), "--commit", COMMIT, "--require-d1-bookmark",
                "--no-ipa", "--no-xcresult",
            ])
        self.assertEqual(0, code, output.getvalue())
        self.assertIn("PASS: release evidence complete", output.getvalue())

    def test_helpers(self):
        self.assertTrue(check_release_evidence.commit_matches(COMMIT[:12], COMMIT))
        self.assertTrue(check_release_evidence.commit_matches(COMMIT.upper(), COMMIT[:12]))
        self.assertFalse(check_release_evidence.commit_matches("", COMMIT))
        self.assertFalse(check_release_evidence.commit_matches("abc", "abc"))
        self.assertFalse(check_release_evidence.commit_matches("abcdef0", "abcdef1"))
        parsed = check_release_evidence.parse_sha256_file(f"{'a' * 64}  Lingxi-unsigned.ipa\n")
        self.assertEqual(("a" * 64, "Lingxi-unsigned.ipa"), parsed)
        self.assertIsNone(check_release_evidence.parse_sha256_file("garbage"))


if __name__ == "__main__":
    unittest.main()
