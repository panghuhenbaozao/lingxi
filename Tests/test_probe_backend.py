"""Exercise Tools/probe_backend.py with a fake fetch (no network)."""
import contextlib
import importlib.util
import io
import json
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
MODULE_PATH = ROOT / "Tools" / "probe_backend.py"

spec = importlib.util.spec_from_file_location("probe_backend", MODULE_PATH)
probe_backend = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(probe_backend)


class FakeFetch:
    def __init__(self, responses):
        self.responses = responses
        self.calls = []

    def __call__(self, url, headers=None, method="GET", json_body=None):
        path = "/" + url.split("?", 1)[0].split("://", 1)[-1].split("/", 1)[-1]
        self.calls.append({"path": path, "method": method, "json_body": json_body, "headers": headers or {}})
        response = self.responses[path]
        if headers and headers.get("X-Admin-Token") == "good-token" and path == "/api/v1/dashboard/overview":
            response = self.responses.get("/admin-with-token", response)
        return response


def healthy(admin_status=401):
    headers = {"X-Lingxi-Pages-Proxy": "v1"}
    return {
        "/api/v1/health": (
            200,
            {"ok": True, "status": "ok", "service": "s", "version": "5.2.0", "commit": "abcdef123456"},
            {"X-Lingxi-Pages-Proxy": "v1"},
        ),
        "/api/v1/dashboard/overview": (
            admin_status,
            {"error": {"code": "ADMIN_AUTH_REQUIRED"}},
            headers,
        ),
        "/admin-with-token": (200, {"profiles": []}, headers),
    }


def contract_responses():
    """Responses matching the hardened Worker/Python contract for the probe requests."""
    return {
        "/api/v1/auth/apple-device": (400, {"error": {"code": "BAD_REQUEST"}}, {}),
        "/api/v1/auth/passkey/challenge": (400, {"error": {"code": "BAD_REQUEST"}}, {}),
        "/api/v1/auth/passkey/exchange": (401, {"error": {"code": "AUTH_CODE_INVALID"}}, {}),
        "/api/v1/b2b/aggregate-profiles": (401, {"error": {"code": "UNAUTHORIZED"}}, {}),
        "/api/v1/sync/pull": (401, {"error": {"code": "UNAUTHORIZED"}}, {}),
    }


class ProbeBackendTests(unittest.TestCase):
    def run_probe(self, responses, **kwargs):
        old = probe_backend.fetch
        probe_backend.fetch = FakeFetch(responses)
        try:
            return probe_backend.probe("https://lingxi-ime.pages.dev", **kwargs)
        finally:
            probe_backend.fetch = old

    def test_healthy_pages_proxy_passes(self):
        issues = self.run_probe(healthy())
        self.assertEqual([], issues)

    def test_health_leaking_counters_fails(self):
        responses = healthy()
        responses["/api/v1/health"][1]["users"] = 1
        issues = self.run_probe(responses)
        self.assertTrue(any("leaks private counters" in i for i in issues), issues)

    def test_health_unexpected_field_fails(self):
        responses = healthy()
        responses["/api/v1/health"][1]["avgAiLatencyMs"] = 100
        issues = self.run_probe(responses)
        self.assertTrue(any("unexpected fields" in i for i in issues), issues)

    def test_missing_pages_proxy_header_fails(self):
        responses = healthy()
        responses["/api/v1/health"] = (200, responses["/api/v1/health"][1], {})
        issues = self.run_probe(responses)
        self.assertTrue(any("missing X-Lingxi-Pages-Proxy" in i for i in issues), issues)

    def test_open_admin_overview_fails(self):
        issues = self.run_probe(healthy(admin_status=200))
        self.assertTrue(any("OPEN" in i for i in issues), issues)

    def test_admin_fail_closed_statuses_pass(self):
        for status in (401, 403, 503):
            responses = healthy(admin_status=status)
            issues = self.run_probe(responses)
            self.assertEqual([], issues, (status, issues))

    def test_valid_admin_token_must_return_200(self):
        responses = healthy()
        issues = self.run_probe(responses, admin_token="good-token")
        self.assertEqual([], issues)
        responses["/admin-with-token"] = (401, {}, {"X-Lingxi-Pages-Proxy": "v1"})
        issues = self.run_probe(responses, admin_token="good-token")
        self.assertTrue(any("valid token returned 401" in i for i in issues), issues)

    def test_version_and_commit_mismatch_fail(self):
        issues = self.run_probe(healthy(), expect_version="5.2.1", expect_commit="000000000000")
        joined = " ".join(issues)
        self.assertIn("expected '5.2.1'", joined)
        self.assertIn("expected '000000000000'", joined)

    def test_non_pages_host_does_not_require_proxy_header(self):
        old = probe_backend.fetch
        probe_backend.fetch = FakeFetch({
            "/api/v1/health": (200, {"ok": True, "status": "ok", "version": "5.2.0"}, {}),
            "/api/v1/dashboard/overview": (401, {"error": {"code": "X"}}, {}),
        })
        try:
            issues = probe_backend.probe("https://lingxi-cloud.1455952.workers.dev")
        finally:
            probe_backend.fetch = old
        self.assertEqual([], issues)

    def test_default_probe_skips_contract_checks(self):
        responses = healthy()
        fake = FakeFetch(responses)
        old = probe_backend.fetch
        probe_backend.fetch = fake
        try:
            issues = probe_backend.probe("https://lingxi-ime.pages.dev")
        finally:
            probe_backend.fetch = old
        self.assertEqual([], issues)
        paths = [call["path"] for call in fake.calls]
        self.assertNotIn("/api/v1/auth/apple-device", paths)
        self.assertNotIn("/api/v1/b2b/aggregate-profiles", paths)

    def test_contract_checks_pass_when_hardened_endpoints_reject_invalid_input(self):
        responses = healthy()
        responses.update(contract_responses())
        fake = FakeFetch(responses)
        old = probe_backend.fetch
        probe_backend.fetch = fake
        try:
            records = []
            issues = probe_backend.probe("https://lingxi-ime.pages.dev", contract=True, records=records)
        finally:
            probe_backend.fetch = old
        self.assertEqual([], issues)
        contract_checks = [r for r in records if r["name"].startswith("contract_")]
        self.assertEqual(len(probe_backend.CONTRACT_CHECKS), len(contract_checks))
        self.assertTrue(all(check["ok"] for check in contract_checks))
        by_path = {call["path"]: call for call in fake.calls}
        self.assertEqual("POST", by_path["/api/v1/auth/apple-device"]["method"])
        self.assertIsNone(by_path["/api/v1/auth/apple-device"]["json_body"])
        self.assertEqual("POST", by_path["/api/v1/auth/passkey/challenge"]["method"])
        self.assertNotIn("Authorization", by_path["/api/v1/sync/pull"]["headers"])
        self.assertNotIn("X-Service-Key", by_path["/api/v1/b2b/aggregate-profiles"]["headers"])

    def test_contract_failures_are_reported(self):
        cases = {
            "/api/v1/auth/apple-device": (200, {"ok": True}),
            "/api/v1/auth/passkey/challenge": (500, {"error": {"code": "BOOM"}}),
            "/api/v1/auth/passkey/exchange": (200, {"accessToken": "leak"}),
            "/api/v1/b2b/aggregate-profiles": (200, {"optedInCohortSize": 0}),
            "/api/v1/sync/pull": (200, {"changes": []}),
        }
        names_by_path = {path.split("?", 1)[0]: name for name, _m, path, *_rest in probe_backend.CONTRACT_CHECKS}
        for path, bad_response in cases.items():
            with self.subTest(path=path):
                responses = healthy()
                responses.update(contract_responses())
                responses[path] = bad_response
                issues = self.run_probe(responses, contract=True)
                self.assertTrue(any(names_by_path[path] in issue for issue in issues), issues)

    def test_contract_exchange_forged_code_is_sent(self):
        responses = healthy()
        responses.update(contract_responses())
        fake = FakeFetch(responses)
        old = probe_backend.fetch
        probe_backend.fetch = fake
        try:
            issues = probe_backend.probe("https://lingxi-ime.pages.dev", contract=True)
        finally:
            probe_backend.fetch = old
        self.assertEqual([], issues)
        exchange_call = next(c for c in fake.calls if c["path"] == "/api/v1/auth/passkey/exchange")
        self.assertEqual("POST", exchange_call["method"])
        self.assertIn("code", exchange_call["json_body"])
        self.assertEqual("forged-code", exchange_call["json_body"]["code"])

    def test_report_json_is_structured_and_secret_free(self):
        responses = healthy()
        responses.update(contract_responses())
        fake = FakeFetch(responses)
        old_fetch = probe_backend.fetch
        old_argv = probe_backend.sys.argv
        probe_backend.fetch = fake
        with tempfile.TemporaryDirectory() as directory:
            report_path = pathlib.Path(directory) / "nested" / "probe-report.json"
            probe_backend.sys.argv = [
                "probe_backend.py",
                "--url", "https://lingxi-ime.pages.dev",
                "--expect-version", "5.2.0",
                "--expect-commit", "abcdef123456",
                "--admin-token-file", str(self._token_file(directory)),
                "--contract",
                "--report-json", str(report_path),
            ]
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    exit_code = probe_backend.main()
            finally:
                probe_backend.fetch = old_fetch
                probe_backend.sys.argv = old_argv
            self.assertEqual(0, exit_code)
            self.assertTrue(report_path.exists())
            raw = report_path.read_text(encoding="utf-8")
            report = json.loads(raw)
        self.assertNotIn("good-token", raw)
        self.assertNotIn("X-Admin-Token", raw)
        self.assertEqual("probe_backend.py", report["tool"])
        self.assertTrue(report["passed"])
        self.assertTrue(report["contract"])
        self.assertTrue(report["admin_token_checked"])
        self.assertEqual("abcdef123456", report["commit"])
        self.assertEqual([], report["issues"])
        names = {check["name"] for check in report["checks"]}
        self.assertIn("health", names)
        self.assertIn("pages_proxy", names)
        self.assertIn("admin_overview_with_token", names)
        for check_name, *_rest in probe_backend.CONTRACT_CHECKS:
            self.assertIn(check_name, names)

    def test_report_json_written_even_when_probe_fails(self):
        responses = healthy(admin_status=200)
        fake = FakeFetch(responses)
        old_fetch = probe_backend.fetch
        old_argv = probe_backend.sys.argv
        probe_backend.fetch = fake
        with tempfile.TemporaryDirectory() as directory:
            report_path = pathlib.Path(directory) / "probe-report.json"
            probe_backend.sys.argv = [
                "probe_backend.py",
                "--url", "https://lingxi-ime.pages.dev",
                "--report-json", str(report_path),
            ]
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    exit_code = probe_backend.main()
            finally:
                probe_backend.fetch = old_fetch
                probe_backend.sys.argv = old_argv
            self.assertEqual(1, exit_code)
            report = json.loads(report_path.read_text(encoding="utf-8"))
        self.assertFalse(report["passed"])
        self.assertFalse(report["contract"])
        self.assertTrue(report["issues"])

    def _token_file(self, directory):
        token_path = pathlib.Path(directory) / "admin-token.txt"
        token_path.write_text("good-token\n", encoding="utf-8")
        return token_path


if __name__ == "__main__":
    unittest.main()
