"""Backend API contract & Python/Cloudflare Worker parity tests."""
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request


ROOT = Path(__file__).resolve().parents[1]
SERVER_DIR = ROOT / "Server"
WORKER_PATH = ROOT / "CloudflareWorker" / "src" / "worker.js"
if str(SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(SERVER_DIR))

import lingxi_server  # noqa: E402


class BackendContractTests(unittest.TestCase):
    def setUp(self):
        self._tmpdir = tempfile.TemporaryDirectory(prefix="lingxi-contract-")
        self.db_path = Path(self._tmpdir.name) / "contract.sqlite3"
        self.server = lingxi_server.create_server("127.0.0.1", 0, self.db_path, quiet=True)
        self.port = self.server.server_address[1]
        self.base_url = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self._prev_admin = os.environ.get("LINGXI_ADMIN_TOKEN")
        os.environ.pop("LINGXI_ADMIN_TOKEN", None)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self._tmpdir.cleanup()
        if self._prev_admin is None:
            os.environ.pop("LINGXI_ADMIN_TOKEN", None)
        else:
            os.environ["LINGXI_ADMIN_TOKEN"] = self._prev_admin

    def request_json(self, method: str, path: str, payload=None, headers=None):
        req_headers = {"Content-Type": "application/json"}
        if headers:
            req_headers.update(headers)
        data = json.dumps(payload).encode("utf-8") if payload is not None else None
        req = urllib.request.Request(self.base_url + path, data=data, headers=req_headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as err:
            return err.code, json.loads(err.read().decode("utf-8"))

    def test_health_is_minimal_and_non_sensitive(self):
        for route in ("/api/v1/health", "/v1/health"):
            code, body = self.request_json("GET", route)
            self.assertEqual(code, 200)
            self.assertEqual(body.get("status"), "ok")
            self.assertEqual(body.get("version"), lingxi_server.SERVER_VERSION)
            for forbidden in ("users", "syncRecords", "habitEvents", "aiApiLogs", "b2bClients"):
                self.assertNotIn(forbidden, body, f"{route} must not leak private metric {forbidden}")

    def test_sustainability_status_omits_private_user_counts(self):
        code, body = self.request_json("GET", "/api/v1/sustainability/status")
        self.assertEqual(code, 200)
        self.assertEqual(body.get("version"), lingxi_server.SERVER_VERSION)
        self.assertIn("openCoreLicense", body)
        self.assertNotIn("serverStats", body)

    def test_admin_endpoints_fail_closed_503_then_401_then_200(self):
        # Unset LINGXI_ADMIN_TOKEN -> 503 ADMIN_NOT_CONFIGURED
        for method, route, payload in [
            ("GET", "/api/v1/dashboard/overview", None),
            ("POST", "/api/v1/b2b/clients", {"org": "ContractCorp"}),
            ("POST", "/api/v1/dashboard/seed-demo", {}),
            ("POST", "/api/v1/community/packs", {"name": "测试包", "tsv": "cs\t测试\n"}),
        ]:
            code, body = self.request_json(method, route, payload)
            self.assertEqual(code, 503, f"{method} {route} should fail-closed 503, got {code}: {body}")
            self.assertEqual(body.get("error", {}).get("code"), "ADMIN_NOT_CONFIGURED")

        # Set LINGXI_ADMIN_TOKEN -> missing/wrong returns 401, valid returns 200/201
        os.environ["LINGXI_ADMIN_TOKEN"] = "contract-secret-token"
        code_no_hdr, _ = self.request_json("GET", "/api/v1/dashboard/overview")
        self.assertEqual(code_no_hdr, 401)
        code_wrong, _ = self.request_json("GET", "/api/v1/dashboard/overview", headers={"X-Admin-Token": "wrong"})
        self.assertEqual(code_wrong, 401)
        code_ok, overview = self.request_json(
            "GET", "/api/v1/dashboard/overview", headers={"X-Admin-Token": "contract-secret-token"}
        )
        self.assertEqual(code_ok, 200)
        self.assertIn("stats", overview)
        self.assertEqual(overview.get("version"), lingxi_server.SERVER_VERSION)

    def test_clipboard_relay_contract_fields_and_sensitive_filter(self):
        code, created = self.request_json(
            "POST",
            "/api/v1/relay/clipboard",
            {"pairCode": "654321", "contentText": "验证码 123456 请查收", "senderDevice": "UnitTest"},
        )
        self.assertEqual(code, 201)
        for key in ("id", "pairCode", "contentText", "category", "extractedCode", "senderDevice", "createdAt"):
            self.assertIn(key, created)
        self.assertEqual(created["extractedCode"], "123456")

        code_get, pulled = self.request_json("GET", "/api/v1/relay/clipboard?code=654321")
        self.assertEqual(code_get, 200)
        self.assertEqual(len(pulled["items"]), 1)
        self.assertEqual(pulled["items"][0]["contentText"], "验证码 123456 请查收")

        code_blocked, _ = self.request_json(
            "POST",
            "/api/v1/relay/clipboard",
            {"pairCode": "654321", "contentText": "LXBRIDGE1:should-never-relay"},
        )
        self.assertEqual(code_blocked, 400)

    def test_worker_js_parity_with_python_server(self):
        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        ver_match = re.search(r'const\s+VERSION\s*=\s*"([^"]+)"', worker_src)
        self.assertIsNotNone(ver_match, "Cloudflare Worker must define const VERSION")
        self.assertEqual(
            ver_match.group(1),
            lingxi_server.SERVER_VERSION,
            "Cloudflare Worker VERSION must match Python SERVER_VERSION",
        )
        self.assertIn("ADMIN_NOT_CONFIGURED", worker_src)
        self.assertIn("503", worker_src)
        self.assertIn("401", worker_src)
        self.assertNotIn("if (admin.configured && !admin.authorized)", worker_src, "Worker must not use fail-open admin guard")
        for route in (
            "/api/v1/health",
            "/api/v1/dashboard/overview",
            "/api/v1/sustainability/status",
            "/api/v1/community/packs",
            "/api/v1/auth/apple-device",
            "/api/v1/auth/password/change",
            "/api/v1/relay/clipboard",
            "/api/v1/analytics/lexicon-habits",
        ):
            self.assertIn(route, worker_src, f"Worker missing route {route}")


if __name__ == "__main__":
    unittest.main()
