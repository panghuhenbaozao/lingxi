"""Exercise Tools/probe_backend.py with a fake fetch (no network)."""
import importlib.util
import pathlib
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

    def __call__(self, url, headers=None):
        path = "/" + url.split("?", 1)[0].split("://", 1)[-1].split("/", 1)[-1]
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


if __name__ == "__main__":
    unittest.main()
