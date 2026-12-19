"""Backend API contract & Python/Cloudflare Worker parity tests."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import uuid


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
        self._run_id = uuid.uuid4().hex[:8]
        # 若设置了 LINGXI_TEST_BASE_URL，则改为对一个已运行的 Worker（如 wrangler dev --local
        # 或预发/生产实例）跑 HTTP 契约测试，而不启动 Python 参考服务。依赖 Python 参考实现内部
        # 的用例会在此模式下自动跳过（见各用例的 self.server is None 判断）。
        self._remote_base = os.environ.get("LINGXI_TEST_BASE_URL", "").strip()
        if self._remote_base:
            self.base_url = self._remote_base.rstrip("/")
            self.server = None
        else:
            self.server = lingxi_server.create_server("127.0.0.1", 0, self.db_path, quiet=True)
            self.port = self.server.server_address[1]
            self.base_url = f"http://127.0.0.1:{self.port}"
            self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
            self.thread.start()
        self._prev_admin = os.environ.get("LINGXI_ADMIN_TOKEN")
        os.environ.pop("LINGXI_ADMIN_TOKEN", None)

    def _require_local_server(self):
        if self.server is None:
            self.skipTest("Python reference server not running in LINGXI_TEST_BASE_URL mode")

    def tearDown(self):
        if self.server is not None:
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
        admin_cases = [
            ("GET", "/api/v1/dashboard/overview", None),
            ("POST", "/api/v1/b2b/clients", {"org": "ContractCorp"}),
            ("POST", "/api/v1/dashboard/seed-demo", {}),
            ("POST", "/api/v1/community/packs", {"name": "测试包", "tsv": "cs\t测试\n"}),
        ]

        if self.server is None:
            # 外部服务（如 wrangler dev --local）的 ADMIN_TOKEN 由外部进程环境决定，
            # Python 测试进程无法在运行时动态切换它。根据是否传入 LINGXI_TEST_ADMIN_TOKEN
            # 验证对应模式下的 fail-closed 行为。
            external_admin = os.environ.get("LINGXI_TEST_ADMIN_TOKEN", "").strip()
            for method, route, payload in admin_cases:
                code, body = self.request_json(method, route, payload)
                err_code = body.get("error", {}).get("code")
                if external_admin:
                    self.assertEqual(code, 401, f"{method} {route} without token should return 401, got {code}: {body}")
                    self.assertEqual(err_code, "ADMIN_AUTH_REQUIRED")
                else:
                    self.assertIn(code, (401, 503), f"{method} {route} must fail-closed (401/503), got {code}: {body}")
                    expected_code = "ADMIN_NOT_CONFIGURED" if code == 503 else "ADMIN_AUTH_REQUIRED"
                    self.assertEqual(err_code, expected_code)

            code_wrong, wrong_body = self.request_json(
                "GET", "/api/v1/dashboard/overview", headers={"X-Admin-Token": "wrong"}
            )
            if external_admin:
                self.assertEqual(code_wrong, 401)
                self.assertEqual(wrong_body.get("error", {}).get("code"), "ADMIN_AUTH_REQUIRED")
                code_ok, overview = self.request_json(
                    "GET", "/api/v1/dashboard/overview", headers={"X-Admin-Token": external_admin}
                )
                self.assertEqual(code_ok, 200)
                self.assertIn("stats", overview)
                self.assertEqual(overview.get("version"), lingxi_server.SERVER_VERSION)
            else:
                self.assertIn(code_wrong, (401, 503))
            return

        # Unset LINGXI_ADMIN_TOKEN -> 503 ADMIN_NOT_CONFIGURED
        for method, route, payload in admin_cases:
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

    @staticmethod
    def _relay_secret() -> str:
        return base64.urlsafe_b64encode(os.urandom(32)).rstrip(b"=").decode("ascii")

    @staticmethod
    def _relay_ciphertext() -> str:
        # 结构上合法的 LXRL2 密文：nonce(12) + ciphertext + tag(16)；服务端不解密也不提取内容
        raw = os.urandom(12) + os.urandom(32) + os.urandom(16)
        return "LXRL2:" + base64.b64encode(raw).decode("ascii")

    def _relay_push(self, secret: str, ciphertext: str = None, item_id: str = None, expires_at: int = None, sender: str = "UnitTest"):
        item_id = item_id or uuid.uuid4().hex
        expires_at = expires_at if expires_at is not None else int(time.time()) + 600
        ciphertext = ciphertext or self._relay_ciphertext()
        body = {"itemId": item_id, "ciphertext": ciphertext, "senderDevice": sender, "expiresAt": expires_at}
        return self.request_json(
            "POST",
            "/api/v1/relay/clipboard",
            body,
            headers={"X-Relay-Channel-Secret": secret},
        )

    def test_clipboard_relay_v2_requires_channel_secret_and_e2ee_ciphertext(self):
        secret = self._relay_secret()

        # 未认证（缺失/猜码/把 6 位码放 query）一律 401
        code, _ = self.request_json("POST", "/api/v1/relay/clipboard", {"itemId": uuid.uuid4().hex, "ciphertext": self._relay_ciphertext(), "senderDevice": "UnitTest", "expiresAt": int(time.time()) + 600})
        self.assertEqual(code, 401, "relay POST without channel secret must be 401")
        for guess in ("123456", "886699", "LXR2.123456." + self._relay_secret()[:10]):
            code, _ = self._relay_push(guess)
            self.assertEqual(code, 401, f"guessed/low-entropy secret {guess} must be rejected")
        code, _ = self.request_json("GET", "/api/v1/relay/clipboard?code=123456")
        self.assertEqual(code, 401, "legacy query-string pair code must be rejected")
        code, _ = self.request_json("GET", "/api/v1/relay/clipboard", headers={"X-Relay-Channel-Secret": "123456"})
        self.assertEqual(code, 401)
        code, _ = self.request_json("GET", "/api/v1/relay/stream?code=123456")
        self.assertEqual(code, 401, "relay stream without channel secret must be 401")

        # 带合法密钥但发送明文/旧格式/无效密文必须 400（服务端不再接受或存储明文）
        for bad_body in (
            {"pairCode": "886699", "contentText": "验证码 123456 请查收", "senderDevice": "UnitTest"},
            {"pairCode": "886699", "contentText": "身份证号 11010519900307281X", "senderDevice": "UnitTest"},
            {"itemId": uuid.uuid4().hex, "ciphertext": "验证码 123456 请查收", "senderDevice": "UnitTest", "expiresAt": int(time.time()) + 600},
            {"itemId": uuid.uuid4().hex, "ciphertext": "LXRL1:" + base64.b64encode(os.urandom(48)).decode(), "senderDevice": "UnitTest", "expiresAt": int(time.time()) + 600},
            {"itemId": uuid.uuid4().hex, "ciphertext": "LXRL2:not-base64!", "senderDevice": "UnitTest", "expiresAt": int(time.time()) + 600},
        ):
            code, err = self.request_json("POST", "/api/v1/relay/clipboard", bad_body, headers={"X-Relay-Channel-Secret": secret})
            self.assertEqual(code, 400, f"plaintext/invalid relay body must be rejected: {bad_body} -> {code} {err}")
            self.assertEqual(err.get("error", {}).get("code"), "BAD_REQUEST")

        # itemId / expiresAt 校验
        code, _ = self._relay_push(secret, item_id="not-a-hex-id")
        self.assertEqual(code, 400)
        code, _ = self._relay_push(secret, expires_at=int(time.time()) - 1)
        self.assertEqual(code, 400)
        code, _ = self._relay_push(secret, expires_at=int(time.time()) + 5000)
        self.assertEqual(code, 400)

        # 合法密文写入：响应与拉取结果只包含密文/元数据，不包含明文、pairCode、extractedCode
        item_id = uuid.uuid4().hex
        ciphertext = self._relay_ciphertext()
        code, created = self._relay_push(secret, ciphertext=ciphertext, item_id=item_id)
        self.assertEqual(code, 201, f"valid LXRL2 push failed: {created}")
        for key in ("id", "itemId", "ciphertext", "senderDevice", "createdAt", "expiresAt"):
            self.assertIn(key, created)
        for forbidden in ("pairCode", "contentText", "extractedCode", "category"):
            self.assertNotIn(forbidden, created)
        self.assertEqual(created["itemId"], item_id)
        self.assertEqual(created["ciphertext"], ciphertext)

        code_get, pulled = self.request_json("GET", "/api/v1/relay/clipboard", headers={"X-Relay-Channel-Secret": secret})
        self.assertEqual(code_get, 200)
        self.assertEqual(len(pulled["items"]), 1)
        item = pulled["items"][0]
        self.assertEqual(item["itemId"], item_id)
        self.assertEqual(item["ciphertext"], ciphertext)
        serialized = json.dumps(pulled, ensure_ascii=False)
        for forbidden in ("pairCode", "contentText", "extractedCode"):
            self.assertNotIn(forbidden, serialized)

        # 另一个高熵密钥（不同 channelId）看不到该频道数据
        other = self._relay_secret()
        code_other, pulled_other = self.request_json("GET", "/api/v1/relay/clipboard", headers={"X-Relay-Channel-Secret": other})
        self.assertEqual(code_other, 200)
        self.assertEqual(pulled_other.get("items"), [])
        code_other_get, pulled_other_bearer = self.request_json(
            "GET", "/api/v1/relay/clipboard", headers={"Authorization": f"Bearer {other}"}
        )
        self.assertEqual(code_other_get, 200)
        self.assertEqual(pulled_other_bearer.get("items"), [])

        # Authorization: Bearer 也接受高熵密钥（不得把 6 位码当 bearer）
        code_bearer, pulled_bearer = self.request_json(
            "GET", "/api/v1/relay/clipboard", headers={"Authorization": f"Bearer {secret}"}
        )
        self.assertEqual(code_bearer, 200)
        self.assertEqual([i["itemId"] for i in pulled_bearer["items"]], [item_id])
        code_bad_bearer, _ = self.request_json("GET", "/api/v1/relay/clipboard", headers={"Authorization": "Bearer 123456"})
        self.assertEqual(code_bad_bearer, 401)

        # SSE 带合法密钥才建立事件流
        req = urllib.request.Request(
            self.base_url + "/api/v1/relay/stream",
            headers={"Accept": "text/event-stream", "X-Relay-Channel-Secret": secret},
            method="GET",
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            self.assertEqual(resp.status, 200)
            self.assertIn("text/event-stream", resp.headers.get("Content-Type", ""))
            first = resp.readline().decode("utf-8")
            while first and not first.startswith("data:"):
                first = resp.readline().decode("utf-8")
            payload = json.loads(first[len("data:"):].strip())
            self.assertEqual(payload["items"][0]["itemId"], item_id)
        resp.close()

        if self.server is not None:
            # Python 本地库直接核验：表中无明文列、无 pair_code，只保存 channel_id 哈希与 LXRL2 密文
            db = sqlite3.connect(str(self.db_path))
            try:
                columns = [row[1] for row in db.execute("PRAGMA table_info(clipboard_relays_v2)").fetchall()]
                self.assertEqual(columns, ["id", "channel_id", "item_id", "ciphertext", "sender_device", "created_at", "expires_at"])
                row = db.execute(
                    "SELECT channel_id, ciphertext FROM clipboard_relays_v2 WHERE item_id = ?", (item_id,)
                ).fetchone()
                self.assertIsNotNone(row)
                self.assertNotEqual(row[0], secret)
                expected_channel = lingxi_server.relay_channel_id_from_secret(secret)
                self.assertEqual(row[0], expected_channel)
                self.assertEqual(row[1], ciphertext)
                legacy = db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='clipboard_relays'").fetchone()
                self.assertIsNone(legacy, "legacy plaintext clipboard_relays table must not exist")
            finally:
                db.close()

    def test_clipboard_relay_v2_expired_rows_are_physically_deleted_on_access(self):
        self._require_local_server()
        secret = self._relay_secret()
        item_id = uuid.uuid4().hex
        expires_at = int(time.time()) + 2
        code, created = self._relay_push(secret, item_id=item_id, expires_at=expires_at)
        self.assertEqual(code, 201, created)
        time.sleep(2.5)

        # 没有任何新的 POST，仅一次 GET（带鉴权）就必须把过期密文从 SQLite 物理删除
        code_get, pulled = self.request_json("GET", "/api/v1/relay/clipboard", headers={"X-Relay-Channel-Secret": secret})
        self.assertEqual(code_get, 200)
        self.assertEqual(pulled.get("items"), [])
        db = sqlite3.connect(str(self.db_path))
        try:
            remaining = db.execute("SELECT COUNT(*) FROM clipboard_relays_v2 WHERE item_id = ?", (item_id,)).fetchone()[0]
            self.assertEqual(remaining, 0, "expired relay ciphertext must be physically deleted without any later POST")
        finally:
            db.close()

        # 离线清扫入口也会删除过期行（模拟定时/启动清扫）
        db = sqlite3.connect(str(self.db_path))
        try:
            db.execute(
                "INSERT INTO clipboard_relays_v2 (channel_id,item_id,ciphertext,sender_device,created_at,expires_at) VALUES (?,?,?,?,?,?)",
                (lingxi_server.relay_channel_id_from_secret(secret), uuid.uuid4().hex, self._relay_ciphertext(), "UnitTest", int(time.time()) - 100, int(time.time()) - 1),
            )
            db.commit()
        finally:
            db.close()
        purged = self.server.RequestHandlerClass.db.purge_expired_clipboard_relays()
        self.assertGreaterEqual(purged, 1)
        db = sqlite3.connect(str(self.db_path))
        try:
            remaining = db.execute("SELECT COUNT(*) FROM clipboard_relays_v2 WHERE expires_at < ?", (int(time.time()),)).fetchone()[0]
            self.assertEqual(remaining, 0)
        finally:
            db.close()

        # SSE 访问同样会清理已过期行；无后续 POST 也删除
        item_id2 = uuid.uuid4().hex
        code2, created2 = self._relay_push(secret, item_id=item_id2, expires_at=int(time.time()) + 3)
        self.assertEqual(code2, 201, created2)
        time.sleep(3.3)
        req = urllib.request.Request(
            self.base_url + "/api/v1/relay/stream",
            headers={"X-Relay-Channel-Secret": secret},
            method="GET",
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            resp.readline()
        resp.close()
        db = sqlite3.connect(str(self.db_path))
        try:
            remaining = db.execute("SELECT COUNT(*) FROM clipboard_relays_v2 WHERE item_id = ?", (item_id2,)).fetchone()[0]
            self.assertEqual(remaining, 0, "SSE access must purge expired relay rows")
        finally:
            db.close()

    def test_clipboard_relay_v2_channel_id_matches_swift_and_js_vector(self):
        secret = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        self.assertEqual(
            lingxi_server.relay_channel_id_from_secret(secret),
            "Xir-o1foZrKmCKnNSRB1qKsOM_itQLhi8OhWQXSKBQg",
            "channelId derivation must match Swift ClipboardRelayCrypto / dashboard.js",
        )
        self.assertIsNone(lingxi_server.relay_channel_id_from_secret("123456"))
        self.assertIsNone(lingxi_server.relay_channel_id_from_secret("A" * 42))

    def test_analytics_ingestion_requires_explicit_consent(self):
        code, reg = self.request_json(
            "POST",
            "/api/v1/auth/register",
            {"email": f"consent-{self._run_id}@lingxi.im", "username": f"consent_user_{self._run_id}", "password": "password123"},
        )
        self.assertEqual(code, 201)
        self.assertFalse(reg.get("analyticsOptIn"))
        bearer = {"Authorization": f"Bearer {reg['accessToken']}"}

        analytics_cases = [
            ("/api/v1/analytics/typing-events", {"digests": [{"durationSeconds": 10, "committedChars": 5, "committedWords": 2}]}),
            ("/api/v1/analytics/api-usage", {"feature": "polish", "provider": "gemini", "inputChars": 10, "outputChars": 12}),
            ("/api/v1/analytics/lexicon-habits", {"words": ["私密词条"], "domainScores": {"科技与研发": 3}, "analyzedWordCount": 3}),
        ]

        # 1. Fail-closed before explicit opt-in
        for route, payload in analytics_cases:
            c, body = self.request_json("POST", route, payload, headers=bearer)
            self.assertEqual(c, 403, f"{route} without consent must return 403, got {c}: {body}")
            self.assertEqual(body.get("error", {}).get("code"), "CONSENT_REQUIRED")

        # 2. Grant explicit consent -> ingestion succeeds without storing plaintext terms
        c_grant, grant_body = self.request_json(
            "POST",
            "/api/v1/compliance/consent",
            {"scope": "typing_analytics", "granted": True, "policyVersion": "2026.11-v1"},
            headers=bearer,
        )
        self.assertEqual(c_grant, 200)
        self.assertTrue(grant_body.get("granted"))

        for route, payload in analytics_cases:
            c, body = self.request_json("POST", route, payload, headers=bearer)
            self.assertEqual(c, 200, f"{route} after consent failed: {c} {body}")
            self.assertIn("profile", body)
            if route.endswith("typing-events"):
                self.assertEqual(body.get("ingested"), 1)
            elif route.endswith("api-usage"):
                self.assertTrue(body.get("recorded") or body.get("ok"))
            elif route.endswith("lexicon-habits"):
                self.assertTrue(body.get("analyzed") or body.get("ok"))
                serialized = json.dumps(body, ensure_ascii=False)
                self.assertNotIn("私密词条", serialized)
                self.assertEqual(body.get("profile", {}).get("domainAffinity", {}).get("topTerms"), [])

        # 3. Revoke consent -> fail-closed again
        c_revoke, revoke_body = self.request_json(
            "POST",
            "/api/v1/compliance/consent",
            {"scope": "typing_analytics", "granted": False, "policyVersion": "2026.11-v1"},
            headers=bearer,
        )
        self.assertEqual(c_revoke, 200)
        self.assertFalse(revoke_body.get("granted"))

        c_after, after_body = self.request_json(
            "POST",
            "/api/v1/analytics/typing-events",
            analytics_cases[0][1],
            headers=bearer,
        )
        self.assertEqual(c_after, 403)
        self.assertEqual(after_body.get("error", {}).get("code"), "CONSENT_REQUIRED")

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
        self.assertIn("CONSENT_REQUIRED", worker_src)
        self.assertIn("requireAnalyticsConsent", worker_src)
        self.assertGreaterEqual(worker_src.count("requireAnalyticsConsent("), 3)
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
            "/api/v1/relay/stream",
            "/api/v1/analytics/lexicon-habits",
        ):
            self.assertIn(route, worker_src, f"Worker missing route {route}")

        server_src = (SERVER_DIR / "lingxi_server.py").read_text(encoding="utf-8")
        for label, src in (("worker.js", worker_src), ("lingxi_server.py", server_src)):
            self.assertIn("clipboard_relays_v2", src, f"{label} must use ciphertext-only clipboard_relays_v2")
            self.assertIn("LXRL2:", src, f"{label} must enforce LXRL2 ciphertext prefix")
            self.assertIn("X-Relay-Channel-Secret", src, f"{label} must authenticate relay via header")
            self.assertIn("lingxi-relay-channel.v2|", src, f"{label} must derive channelId with domain separation")
            self.assertIn("Authorization", src)
        for label, src in (("worker.js", worker_src), ("lingxi_server.py", server_src)):
            relay_area = src[src.find("/api/v1/relay/clipboard"):]
            self.assertNotIn("extractOTP", relay_area, f"{label} must not extract OTP on the server")
            self.assertNotIn("extract_otp_code", relay_area, f"{label} must not extract OTP on the server")
        self.assertIn("purgeExpiredRelayRows", worker_src)
        self.assertIn("scheduled", worker_src)
        self.assertIn("purge_expired_clipboard_relays", server_src)

    def test_contract_json_matches_worker_and_python_reference(self):
        contract_path = ROOT / "docs" / "api" / "contract.json"
        self.assertTrue(contract_path.exists(), "docs/api/contract.json must exist")
        contract = json.loads(contract_path.read_text(encoding="utf-8"))
        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        server_src = (SERVER_DIR / "lingxi_server.py").read_text(encoding="utf-8")

        for code in contract["errorCodes"]["shared"]:
            self.assertIn(code, worker_src, f"Worker missing shared error code {code}")
            self.assertIn(code, server_src, f"Python server missing shared error code {code}")
        for code in contract["errorCodes"]["worker"]:
            self.assertIn(code, worker_src, f"Worker missing error code {code}")

        for route in contract["routes"]:
            path = route["path"]
            self.assertIn(path, worker_src, f"Worker missing contracted route {path}")
            if route.get("pythonReference"):
                self.assertIn(path, server_src, f"Python reference missing contracted route {path}")
            if path in ("/api/v1/relay/clipboard", "/api/v1/relay/stream"):
                self.assertEqual(route["auth"], "relay-channel-secret", f"{route['method']} {path} must require high-entropy channel secret")
                self.assertEqual(route.get("authHeader"), "X-Relay-Channel-Secret")

        relay_meta = contract.get("relay", {})
        self.assertEqual(relay_meta.get("protocol"), "LXRL2")
        self.assertEqual(relay_meta.get("table"), "clipboard_relays_v2")
        self.assertFalse(relay_meta.get("secretInQuery"))
        self.assertIn("lingxi-relay-channel.v2|", worker_src, "Worker must derive channelId with domain separation")
        dashboard_src = (ROOT / "CloudflareWorker" / "src" / "dashboard.js").read_text(encoding="utf-8")
        for token in ("lingxi-relay-channel.v2|", "lingxi-relay-kdf-salt.v2", "lingxi-relay-aes256gcm.v2", "LXRL2-AAD|v2"):
            self.assertIn(token, dashboard_src, f"Dashboard missing relay crypto constant {token}")
        self.assertIn("lingxi-relay-channel.v2|", server_src)
        self.assertIn("LXRL2-AAD|v2", server_src)
        self.assertNotIn("LXRL1", dashboard_src)
        self.assertIn("X-Relay-Channel-Secret", dashboard_src)

    def test_d1_migration_sql_and_worker_security_headers(self):
        migration_dir = ROOT / "CloudflareWorker" / "migrations"
        migration_path = migration_dir / "0001_initial_schema.sql"
        self.assertTrue(migration_path.exists(), "CloudflareWorker/migrations/0001_initial_schema.sql must exist")
        relay_migration = migration_dir / "0002_relay_e2ee.sql"
        self.assertTrue(relay_migration.exists(), "CloudflareWorker/migrations/0002_relay_e2ee.sql must exist")

        conn = sqlite3.connect(":memory:")
        try:
            for path in sorted(migration_dir.glob("*.sql")):
                conn.executescript(path.read_text(encoding="utf-8"))
            tables = {
                row[0]
                for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
            }
            applied = conn.execute("SELECT version, name FROM schema_migrations").fetchall()
            relay_columns = [row[1] for row in conn.execute("PRAGMA table_info(clipboard_relays_v2)").fetchall()]
        finally:
            conn.close()

        self.assertIn((1, "0001_initial_schema"), applied)
        self.assertIn((2, "0002_relay_e2ee"), applied)
        self.assertIn("clipboard_relays_v2", tables)
        self.assertNotIn("clipboard_relays", tables, "legacy plaintext relay table must be dropped by migration 0002")
        self.assertEqual(relay_columns, ["id", "channel_id", "item_id", "ciphertext", "sender_device", "created_at", "expires_at"])
        for forbidden in ("pair_code", "content_text", "extracted_code", "category"):
            self.assertNotIn(forbidden, relay_columns)
        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        referenced_tables = set(re.findall(r"\b(?:FROM|INTO|UPDATE|TABLE IF NOT EXISTS)\s+([a-z_][a-z0-9_]*)", worker_src))
        self.assertTrue(referenced_tables, "Expected worker.js to reference D1 tables")
        missing = referenced_tables - tables
        self.assertEqual(set(), missing, f"D1 migration missing tables referenced in worker.js: {missing}")

        for token in ("resolveRequestId", "withSecurityHeaders", "X-Request-Id", "X-Content-Type-Options", "Referrer-Policy"):
            self.assertIn(token, worker_src)

    def _raw_request(self, method: str, path: str, body_bytes=None, headers=None):
        req_headers = {"Content-Type": "application/json"}
        if headers:
            req_headers.update(headers)
        req = urllib.request.Request(self.base_url + path, data=body_bytes, headers=req_headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, dict(resp.headers), json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as err:
            return err.code, dict(err.headers), json.loads(err.read().decode("utf-8"))

    def test_server_security_headers_body_limits_rate_limit_and_sanitized_500(self):
        self._require_local_server()
        code, hdrs, _ = self._raw_request("GET", "/api/v1/health", headers={"X-Request-Id": "req-wave4-check"})
        self.assertEqual(code, 200)
        self.assertEqual(hdrs.get("X-Request-Id"), "req-wave4-check")
        self.assertEqual(hdrs.get("X-Content-Type-Options"), "nosniff")
        self.assertEqual(hdrs.get("Referrer-Policy"), "no-referrer")

        bad_json_code, _, bad_json_body = self._raw_request("POST", "/api/v1/auth/login", b"{broken-json")
        self.assertEqual(bad_json_code, 400)
        self.assertEqual(bad_json_body.get("error", {}).get("code"), "INVALID_JSON")

        oversized = (b'{"account":"a@b.c","password":"' + (b"x" * (270 * 1024)) + b'"}')
        big_code, _, big_body = self._raw_request("POST", "/api/v1/auth/login", oversized)
        self.assertEqual(big_code, 413)
        self.assertEqual(big_body.get("error", {}).get("code"), "PAYLOAD_TOO_LARGE")

        rate_hit = None
        for idx in range(35):
            payload = json.dumps({"account": f"user{idx}@example.com", "password": "wrong-password"}).encode("utf-8")
            c, h, b = self._raw_request("POST", "/api/v1/auth/login", payload)
            if c == 429:
                rate_hit = (c, h, b)
                break
        self.assertIsNotNone(rate_hit, "Expected IP auth rate limiting (429 RATE_LIMITED) on rapid login attempts")
        self.assertEqual(rate_hit[2].get("error", {}).get("code"), "RATE_LIMITED")
        self.assertEqual(rate_hit[1].get("Retry-After"), "60")

        handler_db = self.server.RequestHandlerClass.db
        orig_list = handler_db.list_community_packs
        def boom():
            raise RuntimeError("INTERNAL_SQL_SECRET_SHOULD_NOT_LEAK")
        handler_db.list_community_packs = boom
        try:
            err_code, err_hdrs, err_body = self._raw_request(
                "GET", "/api/v1/community/packs", headers={"X-Request-Id": "req-500-probe"}
            )
            self.assertEqual(err_code, 500)
            self.assertEqual(err_body.get("error", {}).get("code"), "INTERNAL_ERROR")
            self.assertEqual(err_body.get("error", {}).get("requestId"), "req-500-probe")
            self.assertEqual(err_hdrs.get("X-Request-Id"), "req-500-probe")
            self.assertNotIn("INTERNAL_SQL_SECRET_SHOULD_NOT_LEAK", json.dumps(err_body))
        finally:
            handler_db.list_community_packs = orig_list

    def test_worker_rate_limit_body_limit_and_sanitized_500_contract(self):
        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        for token in (
            "MAX_BODY_BYTES",
            "MAX_AUTH_BODY_BYTES",
            "PAYLOAD_TOO_LARGE",
            "INVALID_JSON",
            "checkAuthRateLimit",
            "RATE_LIMITED",
            "Retry-After",
            "requestId",
        ):
            self.assertIn(token, worker_src, f"Worker missing hardening token {token}")
        self.assertNotIn(
            'eres(500, "INTERNAL_ERROR", (err && err.message)',
            worker_src,
            "Worker must not expose raw internal exception message in HTTP 500 response",
        )

    def test_apple_auth_rejects_unverified_and_verifies_rs256_jwt(self):
        self._require_local_server()
        p = 0xC000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000123460D
        q = 0xC00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000076543ED
        e = 65537
        n = p * q
        d = pow(e, -1, (p - 1) * (q - 1))
        k = (n.bit_length() + 7) // 8
        jwk = {
            "kty": "RSA",
            "kid": "apple-test-kid-1",
            "alg": "RS256",
            "use": "sig",
            "n": lingxi_server._b64url_encode(n.to_bytes(k, "big")),
            "e": lingxi_server._b64url_encode(e.to_bytes(3, "big")),
        }

        def sign_rs256_jwt(header_obj, payload_obj):
            h_b64 = lingxi_server._b64url_encode(json.dumps(header_obj, separators=(",", ":")).encode("utf-8"))
            p_b64 = lingxi_server._b64url_encode(json.dumps(payload_obj, separators=(",", ":")).encode("utf-8"))
            signing_input = f"{h_b64}.{p_b64}".encode("ascii")
            digest_info = lingxi_server._RSA_SHA256_DIGESTINFO_PREFIX + hashlib.sha256(signing_input).digest()
            ps = b"\xff" * (k - len(digest_info) - 3)
            em = b"\x00\x01" + ps + b"\x00" + digest_info
            sig_int = pow(int.from_bytes(em, "big"), d, n)
            return f"{h_b64}.{p_b64}.{lingxi_server._b64url_encode(sig_int.to_bytes(k, 'big'))}"

        prev_jwks = os.environ.get("LINGXI_APPLE_JWKS_JSON")
        os.environ["LINGXI_APPLE_JWKS_JSON"] = json.dumps({"keys": [jwk]})
        try:
            now = int(time.time())
            base_hdr = {"alg": "RS256", "kid": "apple-test-kid-1"}
            valid_claims = {
                "iss": "https://appleid.apple.com",
                "sub": "verified-apple-sub-001",
                "aud": "com.lingxi.ime",
                "iat": now,
                "exp": now + 600,
            }
            valid_jwt = sign_rs256_jwt(base_hdr, valid_claims)
            parts = valid_jwt.split(".")
            tampered_sig = parts[2][:-4] + ("AAAA" if not parts[2].endswith("AAAA") else "BBBB")
            tampered_jwt = f"{parts[0]}.{parts[1]}.{tampered_sig}"
            wrong_iss_jwt = sign_rs256_jwt(base_hdr, {**valid_claims, "iss": "https://evil.example"})
            expired_jwt = sign_rs256_jwt(base_hdr, {**valid_claims, "exp": now - 3600})

            for label, body in [
                ("raw_user_without_token", {"user": "victim-apple-sub"}),
                ("tampered_signature", {"identityToken": tampered_jwt, "user": "verified-apple-sub-001"}),
                ("wrong_issuer", {"identityToken": wrong_iss_jwt, "user": "verified-apple-sub-001"}),
                ("expired_token", {"identityToken": expired_jwt, "user": "verified-apple-sub-001"}),
                ("mismatched_claimed_user", {"identityToken": valid_jwt, "user": "attacker-sub"}),
            ]:
                code, resp = self.request_json("POST", "/api/v1/auth/apple", body)
                self.assertEqual(code, 401, f"{label} expected 401, got {code}: {resp}")
                self.assertEqual(resp.get("error", {}).get("code"), "INVALID_APPLE_TOKEN", label)

            code_raw, res_raw = self.request_json(
                "POST",
                "/api/v1/auth/apple",
                {"identityToken": valid_jwt, "user": "verified-apple-sub-001"},
            )
            self.assertEqual(code_raw, 200, f"Valid RS256 JWT failed: {code_raw} {res_raw}")
            self.assertTrue(res_raw.get("accessToken"))

            wrapped_b64 = base64.b64encode(valid_jwt.encode("utf-8")).decode("ascii")
            code_b64, res_b64 = self.request_json(
                "POST",
                "/api/v1/auth/apple",
                {"identityToken": wrapped_b64, "user": "verified-apple-sub-001"},
            )
            self.assertEqual(code_b64, 200, f"Base64-wrapped RS256 JWT failed: {code_b64} {res_b64}")
            self.assertEqual(res_b64.get("userID"), res_raw.get("userID"))
        finally:
            if prev_jwks is None:
                os.environ.pop("LINGXI_APPLE_JWKS_JSON", None)
            else:
                os.environ["LINGXI_APPLE_JWKS_JSON"] = prev_jwks

    def test_passkey_prevents_credential_hijack_and_enforces_webauthn_checks(self):
        self._require_local_server()
        priv_d = 0x519B423D715F8B581F4FA8EE59F4771A5B44C8130B4E3EACCA54A56DDA72B464
        pub_pt = lingxi_server._p256_scalar_mult(priv_d, lingxi_server._P256_G)
        assert pub_pt is not None
        spki_prefix = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")
        pub_spki = spki_prefix + b"\x04" + pub_pt[0].to_bytes(32, "big") + pub_pt[1].to_bytes(32, "big")
        pub_spki_b64 = lingxi_server._b64url_encode(pub_spki)
        cred_id = "cred-wave5-unique-id"

        c_ch1, ch1 = self.request_json("POST", "/api/v1/auth/passkey/challenge", {})
        self.assertEqual(c_ch1, 200)
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/passkey/register",
            {
                "challengeID": ch1["challengeID"],
                "credentialID": cred_id,
                "publicKeySPKI": pub_spki_b64,
                "username": "PasskeyOwner",
            },
        )
        self.assertEqual(c_reg, 201, f"Passkey register failed: {c_reg} {reg}")

        # Duplicate credentialID must return 409 CREDENTIAL_EXISTS instead of overwriting existing user
        _, ch_dup = self.request_json("POST", "/api/v1/auth/passkey/challenge", {})
        c_dup, dup_resp = self.request_json(
            "POST",
            "/api/v1/auth/passkey/register",
            {
                "challengeID": ch_dup["challengeID"],
                "credentialID": cred_id,
                "publicKeySPKI": pub_spki_b64,
                "username": "Attacker",
            },
        )
        self.assertEqual(c_dup, 409)
        self.assertEqual(dup_resp.get("error", {}).get("code"), "CREDENTIAL_EXISTS")

        def der_int(val: int) -> bytes:
            raw = val.to_bytes((val.bit_length() + 7) // 8 or 1, "big")
            if raw[0] & 0x80:
                raw = b"\x00" + raw
            return b"\x02" + bytes([len(raw)]) + raw

        def sign_assertion(challenge_str: str, cd_type: str, cd_origin: str, rp_id_hash: bytes, flags_byte: int):
            client_data = json.dumps(
                {"type": cd_type, "challenge": challenge_str, "origin": cd_origin},
                separators=(",", ":"),
            ).encode("utf-8")
            auth_data = rp_id_hash + bytes([flags_byte]) + (1).to_bytes(4, "big")
            signed_digest = hashlib.sha256(auth_data + hashlib.sha256(client_data).digest()).digest()
            z = int.from_bytes(signed_digest, "big") % lingxi_server._P256_N
            k_nonce = 0xA2B3C4D5E6F708192A3B4C5D6E7F8091A2B3C4D5E6F708192A3B4C5D6E7F8091 % lingxi_server._P256_N
            k_pt = lingxi_server._p256_scalar_mult(k_nonce, lingxi_server._P256_G)
            assert k_pt is not None
            r = k_pt[0] % lingxi_server._P256_N
            s = (pow(k_nonce, lingxi_server._P256_N - 2, lingxi_server._P256_N) * (z + r * priv_d)) % lingxi_server._P256_N
            r_der = der_int(r)
            s_der = der_int(s)
            sig_der = b"\x30" + bytes([len(r_der) + len(s_der)]) + r_der + s_der
            return {
                "credentialID": cred_id,
                "clientDataJSON": lingxi_server._b64url_encode(client_data),
                "authenticatorData": lingxi_server._b64url_encode(auth_data),
                "signature": lingxi_server._b64url_encode(sig_der),
            }

        valid_rp_hash = hashlib.sha256(b"127.0.0.1").digest()
        valid_origin = f"http://127.0.0.1:{self.port}"
        bad_cases = [
            ("wrong_type", "webauthn.create", valid_origin, valid_rp_hash, 0x01),
            ("wrong_origin", "webauthn.get", "https://evil.example", valid_rp_hash, 0x01),
            ("wrong_rpid_hash", "webauthn.get", valid_origin, b"\xaa" * 32, 0x01),
            ("missing_up_bit", "webauthn.get", valid_origin, valid_rp_hash, 0x00),
        ]
        for label, cd_type, cd_origin, rp_hash, flags in bad_cases:
            _, ch = self.request_json("POST", "/api/v1/auth/passkey/challenge", {})
            payload = sign_assertion(ch["challenge"], cd_type, cd_origin, rp_hash, flags)
            payload["challengeID"] = ch["challengeID"]
            c_bad, bad_resp = self.request_json("POST", "/api/v1/auth/passkey/verify", payload)
            self.assertEqual(c_bad, 401, f"{label} expected 401, got {c_bad}: {bad_resp}")
            self.assertEqual(bad_resp.get("error", {}).get("code"), "INVALID_WEBAUTHN_ASSERTION", label)

        _, ch_ok = self.request_json("POST", "/api/v1/auth/passkey/challenge", {})
        ok_payload = sign_assertion(ch_ok["challenge"], "webauthn.get", valid_origin, valid_rp_hash, 0x01)
        ok_payload["challengeID"] = ch_ok["challengeID"]
        c_ok, ok_resp = self.request_json("POST", "/api/v1/auth/passkey/verify", ok_payload)
        self.assertEqual(c_ok, 200, f"Valid WebAuthn assertion failed: {c_ok} {ok_resp}")
        self.assertEqual(ok_resp.get("userID"), reg.get("userID"))

    def test_password_change_revokes_refresh_tokens_and_batch_caps_enforced(self):
        email = f"revoke-{self._run_id}@lingxi.im"
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/register",
            {"email": email, "username": f"revoke_user_{self._run_id}", "password": "oldpassword123"},
        )
        self.assertEqual(c_reg, 201)
        old_refresh = reg["refreshToken"]
        bearer = {"Authorization": f"Bearer {reg['accessToken']}"}

        c_pw, pw_res = self.request_json(
            "POST",
            "/api/v1/auth/password/change",
            {"newPassword": "newpassword123", "rotateE2EESalt": True},
            headers=bearer,
        )
        self.assertEqual(c_pw, 200)
        self.assertTrue(pw_res.get("sessionsRevoked"))

        c_ref, _ = self.request_json("POST", "/api/v1/auth/refresh", {"refreshToken": old_refresh})
        self.assertEqual(c_ref, 401, "Old refresh token must be revoked after password change")

        c_login, login_res = self.request_json(
            "POST",
            "/api/v1/auth/login",
            {"account": email, "password": "newpassword123"},
        )
        self.assertEqual(c_login, 200)
        fresh_bearer = {"Authorization": f"Bearer {login_res['accessToken']}"}

        oversized_changes = [
            {"namespace": "settings", "key": f"k{i}", "ciphertext": "AA==", "lamportTS": i}
            for i in range(201)
        ]
        c_sync, sync_res = self.request_json(
            "POST", "/api/v1/sync/push", {"changes": oversized_changes}, headers=fresh_bearer
        )
        self.assertEqual(c_sync, 400)
        self.assertEqual(sync_res.get("error", {}).get("code"), "BATCH_TOO_LARGE")

        self.request_json(
            "POST",
            "/api/v1/compliance/consent",
            {"scope": "typing_analytics", "granted": True},
            headers=fresh_bearer,
        )
        oversized_digests = [{"durationSeconds": 5, "committedChars": 10} for _ in range(101)]
        c_ana, ana_res = self.request_json(
            "POST", "/api/v1/analytics/typing-events", {"digests": oversized_digests}, headers=fresh_bearer
        )
        self.assertEqual(c_ana, 400)
        self.assertEqual(ana_res.get("error", {}).get("code"), "BATCH_TOO_LARGE")

    def test_random_persisted_jwt_secret_and_xss_csp_worker_hardening(self):
        self._require_local_server()
        handler_db = self.server.RequestHandlerClass.db
        self.assertNotEqual(handler_db.jwt_secret, "lingxi-dev-hmac-secret-change-in-prod")
        self.assertGreaterEqual(len(handler_db.jwt_secret), 32)
        reopened = lingxi_server.LingxiDatabase(self.db_path)
        self.assertEqual(reopened.jwt_secret, handler_db.jwt_secret)

        for html_path in ("/", "/auth/apple-passkey"):
            req = urllib.request.Request(self.base_url + html_path, method="GET")
            with urllib.request.urlopen(req, timeout=5) as resp:
                self.assertEqual(resp.status, 200)
                self.assertEqual(resp.headers.get("X-Frame-Options"), "DENY")
                csp = resp.headers.get("Content-Security-Policy") or ""
                self.assertIn("frame-ancestors 'none'", csp)

        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        for required in (
            "SERVER_SECRET_NOT_CONFIGURED",
            "INVALID_APPLE_TOKEN",
            "CREDENTIAL_EXISTS",
            "INVALID_WEBAUTHN_ASSERTION",
            "BATCH_TOO_LARGE",
            "https://appleid.apple.com/auth/keys",
            "X-Frame-Options",
            "Content-Security-Policy",
        ):
            self.assertIn(required, worker_src, f"Worker missing security token {required}")
        self.assertNotIn("lingxi-cf-signing-key", worker_src)
        self.assertNotIn("clipboard_relays (pair_code", worker_src)
        self.assertNotIn("extractOTP", worker_src)
        self.assertNotIn("INSERT OR REPLACE INTO passkey_credentials", worker_src)

        dashboard_src = (ROOT / "CloudflareWorker" / "src" / "dashboard.js").read_text(encoding="utf-8")
        self.assertNotIn('onclick="simB2B(\'', dashboard_src)
        self.assertIn("data-b2b-id=", dashboard_src)

    def test_sync_pull_server_seq_pagination_does_not_skip_same_lamport_records(self):
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/register",
            {"email": f"seqpull-{self._run_id}@lingxi.im", "username": f"seqpull_user_{self._run_id}", "password": "password123"},
        )
        self.assertEqual(c_reg, 201)
        bearer = {"Authorization": f"Bearer {reg['accessToken']}"}

        # Push 3 distinct records all sharing the exact same lamportTS = 5
        changes = [
            {"namespace": "settings", "key": f"k{i}", "ciphertext": "AA==", "lamportTS": 5, "deviceID": f"dev-{i}"}
            for i in range(3)
        ]
        c_push, push_res = self.request_json("POST", "/api/v1/sync/push", {"changes": changes}, headers=bearer)
        self.assertEqual(c_push, 200)
        self.assertEqual(push_res.get("accepted"), 3)

        c_p1, page1 = self.request_json("GET", "/api/v1/sync/pull?namespace=settings&since=0&limit=2", headers=bearer)
        self.assertEqual(c_p1, 200)
        self.assertEqual(len(page1["changes"]), 2)
        self.assertTrue(page1["hasMore"])
        cursor1 = page1["nextCursor"]
        self.assertGreater(cursor1, 0)

        c_p2, page2 = self.request_json(
            "GET", f"/api/v1/sync/pull?namespace=settings&since={cursor1}&limit=2", headers=bearer
        )
        self.assertEqual(c_p2, 200)
        self.assertEqual(len(page2["changes"]), 1)
        self.assertFalse(page2["hasMore"])
        all_keys = {c["key"] for c in page1["changes"] + page2["changes"]}
        self.assertEqual(all_keys, {"k0", "k1", "k2"})

    def test_duplicate_username_login_returns_409_ambiguous_account_and_email_still_works(self):
        dup1 = f"dup1-{self._run_id}@lingxi.im"
        dup2 = f"dup2-{self._run_id}@lingxi.im"
        shared_nick = f"shared_nick_{self._run_id}"
        for email in (dup1, dup2):
            c_reg, _ = self.request_json(
                "POST",
                "/api/v1/auth/register",
                {"email": email, "username": shared_nick, "password": "password123"},
            )
            self.assertEqual(c_reg, 201)

        c_amb, amb_body = self.request_json(
            "POST",
            "/api/v1/auth/login",
            {"account": shared_nick, "password": "password123"},
        )
        self.assertEqual(c_amb, 409)
        self.assertEqual(amb_body.get("error", {}).get("code"), "AMBIGUOUS_ACCOUNT")

        c_ok, ok_body = self.request_json(
            "POST",
            "/api/v1/auth/login",
            {"account": dup2, "password": "password123"},
        )
        self.assertEqual(c_ok, 200)
        self.assertEqual(ok_body.get("email"), dup2)

    def test_worker_d1_migration_has_server_seq_index_and_apple_sub_hash(self):
        for sql_path in (
            ROOT / "Server" / "schema.sql",
            ROOT / "CloudflareWorker" / "migrations" / "0001_initial_schema.sql",
        ):
            sql = sql_path.read_text(encoding="utf-8")
            self.assertIn("idx_sync_pull_seq", sql, f"{sql_path} missing server_seq pull index")
        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        self.assertIn("AMBIGUOUS_ACCOUNT", worker_src)
        self.assertIn("subHash", worker_src)
        self.assertNotIn("apple_${sub.slice(0, 8)}", worker_src)


if __name__ == "__main__":
    unittest.main()
