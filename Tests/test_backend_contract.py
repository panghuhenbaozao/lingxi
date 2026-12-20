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
from typing import Any, Dict, Optional
import unittest
import urllib.error
import urllib.parse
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

        # Apple 登录相关环境变量由具体用例显式设置/清理，避免宿主机环境污染。
        self._prev_apple_env = {
            key: os.environ.get(key) for key in ("LINGXI_APPLE_CLIENT_ID", "APPLE_CLIENT_ID", "LINGXI_APPLE_JWKS_JSON")
        }
        for key in self._prev_apple_env:
            os.environ.pop(key, None)
        # 每个用例使用独立的模拟来源 IP（由 run_id 派生两个八位组）：Worker dev 进程在用例间共享内存
        # 限流桶，按 IP 隔离可避免不同用例互相触发 429；Python 参考实现忽略该头（使用真实 client_address）。
        self._client_ip = f"198.51.{int(self._run_id[:2], 16)}.{int(self._run_id[2:4], 16) % 250 + 1}"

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
        for key, value in self._prev_apple_env.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value

    def request_json(self, method: str, path: str, payload=None, headers=None):
        req_headers = {"Content-Type": "application/json", "CF-Connecting-IP": self._client_ip}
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
            "/api/v1/auth/apple-device/challenge",
            "/api/v1/auth/passkey/exchange",
            "/api/v1/auth/logout",
            "/api/v1/auth/logout-all",
            "/api/v1/auth/password/change",
            "/api/v1/relay/clipboard",
            "/api/v1/relay/stream",
            "/api/v1/analytics/lexicon-habits",
        ):
            self.assertIn(route, worker_src, f"Worker missing route {route}")

        server_src = (SERVER_DIR / "lingxi_server.py").read_text(encoding="utf-8")
        for label, src in (("worker.js", worker_src), ("lingxi_server.py", server_src)):
            for token in (
                "STEP_UP_REQUIRED",
                "INVALID_CHALLENGE",
                "AUTH_CODE_INVALID",
                "APPLE_CLIENT_ID_NOT_CONFIGURED",
                "lingxi-apple-device.v1|",
                "lingxi://auth-callback?code=",
                "callbackPayload",
            ):
                if token == "callbackPayload":
                    self.assertNotIn(token, src, f"{label} must not return base64 session callbackPayload")
                else:
                    self.assertIn(token, src, f"{label} missing auth hardening token {token}")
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
        auth_migration = migration_dir / "0003_auth_hardening.sql"
        self.assertTrue(auth_migration.exists(), "CloudflareWorker/migrations/0003_auth_hardening.sql must exist")
        post_deploy_dir = ROOT / "CloudflareWorker" / "migrations_post_deploy"
        drop_migration = post_deploy_dir / "0005_drop_legacy_relay.sql"
        self.assertTrue(drop_migration.exists(), "CloudflareWorker/migrations_post_deploy/0005_drop_legacy_relay.sql must exist")
        # 0005 is deliberately outside `migrations/` so pre-deploy `wrangler d1 migrations apply` cannot drop
        # the legacy table before the new Worker is live.
        self.assertFalse((migration_dir / "0005_drop_legacy_relay.sql").exists(),
                         "0005 must not be auto-applied before deploy")

        conn = sqlite3.connect(":memory:")
        try:
            for path in sorted(migration_dir.glob("*.sql")) + sorted(post_deploy_dir.glob("*.sql")):
                conn.executescript(path.read_text(encoding="utf-8"))
            tables = {
                row[0]
                for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
            }
            applied = conn.execute("SELECT version, name FROM schema_migrations").fetchall()
            relay_columns = [row[1] for row in conn.execute("PRAGMA table_info(clipboard_relays_v2)").fetchall()]
            auth_code_columns = [row[1] for row in conn.execute("PRAGMA table_info(auth_codes)").fetchall()]
            device_challenge_columns = [row[1] for row in conn.execute("PRAGMA table_info(device_challenges)").fetchall()]
            passkey_challenge_columns = [row[1] for row in conn.execute("PRAGMA table_info(passkey_challenges)").fetchall()]
            passkey_credential_columns = [row[1] for row in conn.execute("PRAGMA table_info(passkey_credentials)").fetchall()]
            auth_indexes = {row[1] for row in conn.execute("PRAGMA index_list(auth_codes)").fetchall()}
            challenge_indexes = {row[1] for row in conn.execute("PRAGMA index_list(device_challenges)").fetchall()}
        finally:
            conn.close()

        self.assertIn((1, "0001_initial_schema"), applied)
        self.assertIn((2, "0002_relay_e2ee"), applied)
        self.assertIn((3, "0003_auth_hardening"), applied)
        self.assertIn((5, "0005_drop_legacy_relay"), applied)
        self.assertIn("clipboard_relays_v2", tables)
        self.assertNotIn("clipboard_relays", tables, "legacy plaintext relay table must be dropped by migration 0005")
        self.assertNotIn("DROP TABLE", relay_migration.read_text(encoding="utf-8").split("INSERT OR IGNORE", 1)[0],
                         "0002 must stay additive so the old Worker keeps working during rollout")
        self.assertIn("DROP TABLE IF EXISTS clipboard_relays", drop_migration.read_text(encoding="utf-8"))
        self.assertEqual(relay_columns, ["id", "channel_id", "item_id", "ciphertext", "sender_device", "created_at", "expires_at"])
        for forbidden in ("pair_code", "content_text", "extracted_code", "category"):
            self.assertNotIn(forbidden, relay_columns)
        self.assertIn("auth_codes", tables)
        self.assertIn("device_challenges", tables)
        self.assertEqual(
            auth_code_columns,
            ["code_hash", "user_id", "state", "code_challenge", "device_id", "mode", "expires_at", "used", "created_at"],
        )
        self.assertEqual(device_challenge_columns, ["id", "hardware_id", "nonce", "expires_at", "used", "created_at"])
        for col in ("mode", "state", "code_challenge", "device_id"):
            self.assertIn(col, passkey_challenge_columns, f"passkey_challenges missing {col}")
        self.assertIn("sign_count", passkey_credential_columns, "passkey_credentials missing sign_count")
        self.assertTrue(any("expires" in name for name in auth_indexes), f"auth_codes missing expires_at index: {auth_indexes}")
        self.assertTrue(any("expires" in name for name in challenge_indexes), f"device_challenges missing expires_at index: {challenge_indexes}")

        # Server/schema.sql fresh schema must expose the same tables/columns for existing SQLite deployments.
        fresh = sqlite3.connect(":memory:")
        try:
            fresh.executescript((SERVER_DIR / "schema.sql").read_text(encoding="utf-8"))
            fresh_tables = {row[0] for row in fresh.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
            fresh_pc = {row[1] for row in fresh.execute("PRAGMA table_info(passkey_challenges)").fetchall()}
            fresh_cred = {row[1] for row in fresh.execute("PRAGMA table_info(passkey_credentials)").fetchall()}
        finally:
            fresh.close()
        self.assertTrue({"auth_codes", "device_challenges"} <= fresh_tables)
        self.assertTrue({"mode", "state", "code_challenge", "device_id"} <= fresh_pc)
        self.assertIn("sign_count", fresh_cred)
        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        referenced_tables = set(re.findall(r"\b(?:FROM|INTO|UPDATE|TABLE IF NOT EXISTS)\s+([a-z_][a-z0-9_]*)", worker_src))
        self.assertTrue(referenced_tables, "Expected worker.js to reference D1 tables")
        missing = referenced_tables - tables
        self.assertEqual(set(), missing, f"D1 migration missing tables referenced in worker.js: {missing}")

        for token in ("resolveRequestId", "withSecurityHeaders", "X-Request-Id", "X-Content-Type-Options", "Referrer-Policy"):
            self.assertIn(token, worker_src)

    def _raw_request(self, method: str, path: str, body_bytes=None, headers=None):
        req_headers = {"Content-Type": "application/json", "CF-Connecting-IP": self._client_ip}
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
            raw_nonce = "nonce-" + uuid.uuid4().hex
            nonce_hash = hashlib.sha256(raw_nonce.encode("utf-8")).hexdigest()
            valid_claims = {
                "iss": "https://appleid.apple.com",
                "sub": "verified-apple-sub-001",
                "aud": "com.lingxi.ime",
                "nonce": nonce_hash,
                "iat": now,
                "exp": now + 600,
            }
            valid_jwt = sign_rs256_jwt(base_hdr, valid_claims)
            parts = valid_jwt.split(".")
            tampered_sig = parts[2][:-4] + ("AAAA" if not parts[2].endswith("AAAA") else "BBBB")
            tampered_jwt = f"{parts[0]}.{parts[1]}.{tampered_sig}"
            wrong_iss_jwt = sign_rs256_jwt(base_hdr, {**valid_claims, "iss": "https://evil.example"})
            expired_jwt = sign_rs256_jwt(base_hdr, {**valid_claims, "exp": now - 3600})
            wrong_aud_jwt = sign_rs256_jwt(base_hdr, {**valid_claims, "aud": "com.evil.other"})

            # APPLE_CLIENT_ID / LINGXI_APPLE_CLIENT_ID 未配置必须 fail-closed 503，绝不跳过 aud 校验
            # （仅 Python 参考实现可在测试进程内动态切换环境变量；远端 Worker 的 APPLE_CLIENT_ID 由外部进程提供）
            if self.server is not None:
                os.environ.pop("LINGXI_APPLE_CLIENT_ID", None)
                os.environ.pop("APPLE_CLIENT_ID", None)
                code_unset, resp_unset = self.request_json(
                    "POST", "/api/v1/auth/apple", {"identityToken": valid_jwt, "user": "verified-apple-sub-001", "nonce": raw_nonce}
                )
                self.assertEqual(code_unset, 503, f"Unconfigured Apple client id must fail closed 503: {code_unset} {resp_unset}")
                self.assertEqual(resp_unset.get("error", {}).get("code"), "APPLE_CLIENT_ID_NOT_CONFIGURED")
                os.environ["LINGXI_APPLE_CLIENT_ID"] = "com.lingxi.ime,com.lingxi.ime.staging"
                os.environ.pop("APPLE_CLIENT_ID", None)

            for label, body in [
                ("raw_user_without_token", {"user": "victim-apple-sub", "nonce": raw_nonce}),
                ("missing_nonce", {"identityToken": valid_jwt, "user": "verified-apple-sub-001"}),
                ("wrong_nonce", {"identityToken": valid_jwt, "user": "verified-apple-sub-001", "nonce": "attacker-nonce"}),
                ("tampered_signature", {"identityToken": tampered_jwt, "user": "verified-apple-sub-001", "nonce": raw_nonce}),
                ("wrong_issuer", {"identityToken": wrong_iss_jwt, "user": "verified-apple-sub-001", "nonce": raw_nonce}),
                ("expired_token", {"identityToken": expired_jwt, "user": "verified-apple-sub-001", "nonce": raw_nonce}),
                ("wrong_audience", {"identityToken": wrong_aud_jwt, "user": "verified-apple-sub-001", "nonce": raw_nonce}),
                ("mismatched_claimed_user", {"identityToken": valid_jwt, "user": "attacker-sub", "nonce": raw_nonce}),
            ]:
                code, resp = self.request_json("POST", "/api/v1/auth/apple", body)
                self.assertEqual(code, 401, f"{label} expected 401, got {code}: {resp}")
                self.assertEqual(resp.get("error", {}).get("code"), "INVALID_APPLE_TOKEN", label)

            code_raw, res_raw = self.request_json(
                "POST",
                "/api/v1/auth/apple",
                {"identityToken": valid_jwt, "user": "verified-apple-sub-001", "nonce": raw_nonce},
            )
            self.assertEqual(code_raw, 200, f"Valid RS256 JWT failed: {code_raw} {res_raw}")
            self.assertTrue(res_raw.get("accessToken"))

            # nonce claim 为十六进制时大小写不敏感
            upper_nonce_jwt = sign_rs256_jwt(base_hdr, {**valid_claims, "nonce": nonce_hash.upper()})
            code_upper, res_upper = self.request_json(
                "POST",
                "/api/v1/auth/apple",
                {"identityToken": upper_nonce_jwt, "user": "verified-apple-sub-001", "nonce": raw_nonce},
            )
            self.assertEqual(code_upper, 200, f"Uppercase hex nonce claim must be accepted: {code_upper} {res_upper}")

            wrapped_b64 = base64.b64encode(valid_jwt.encode("utf-8")).decode("ascii")
            code_b64, res_b64 = self.request_json(
                "POST",
                "/api/v1/auth/apple",
                {"identityToken": wrapped_b64, "user": "verified-apple-sub-001", "nonce": raw_nonce},
            )
            self.assertEqual(code_b64, 200, f"Base64-wrapped RS256 JWT failed: {code_b64} {res_b64}")
            self.assertEqual(res_b64.get("userID"), res_raw.get("userID"))
        finally:
            if prev_jwks is None:
                os.environ.pop("LINGXI_APPLE_JWKS_JSON", None)
            else:
                os.environ["LINGXI_APPLE_JWKS_JSON"] = prev_jwks

    # ---------------------------------------------------------------- WebAuthn / P-256 helpers

    @staticmethod
    def _b64u(data: bytes) -> str:
        return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")

    @staticmethod
    def _der_int(val: int) -> bytes:
        raw = val.to_bytes((val.bit_length() + 7) // 8 or 1, "big")
        if raw[0] & 0x80:
            raw = b"\x00" + raw
        return b"\x02" + bytes([len(raw)]) + raw

    @staticmethod
    def _p256_spki(priv_d: int):
        pub_pt = lingxi_server._p256_scalar_mult(priv_d, lingxi_server._P256_G)
        assert pub_pt is not None
        raw = b"\x04" + pub_pt[0].to_bytes(32, "big") + pub_pt[1].to_bytes(32, "big")
        prefix = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")
        return prefix + raw, raw

    def _passkey_origin_and_rp(self):
        parsed = urllib.parse.urlparse(self.base_url)
        origin = f"{parsed.scheme}://{parsed.netloc}"
        rp_id = (parsed.hostname or "127.0.0.1").lower()
        return origin, hashlib.sha256(rp_id.encode("utf-8")).digest()

    @staticmethod
    def _webauthn_client_data(kind: str, challenge: str, origin: str) -> bytes:
        return json.dumps(
            {"type": kind, "challenge": challenge, "origin": origin}, separators=(",", ":")
        ).encode("utf-8")

    @staticmethod
    def _webauthn_auth_data(rp_hash: bytes, flags: int, sign_count: int) -> bytes:
        return rp_hash + bytes([flags]) + int(sign_count).to_bytes(4, "big")

    @staticmethod
    def _sign_ecdsa_p256(priv_d: int, digest_bytes: bytes, k_seed: int = 1) -> bytes:
        z = int.from_bytes(digest_bytes, "big") % lingxi_server._P256_N
        k = (0xA2B3C4D5E6F708192A3B4C5D6E7F8091A2B3C4D5E6F708192A3B4C5D6E7F8091 + k_seed) % lingxi_server._P256_N
        k_pt = lingxi_server._p256_scalar_mult(k, lingxi_server._P256_G)
        assert k_pt is not None
        r = k_pt[0] % lingxi_server._P256_N
        s = (pow(k, lingxi_server._P256_N - 2, lingxi_server._P256_N) * (z + r * priv_d)) % lingxi_server._P256_N
        return r.to_bytes(32, "big") + s.to_bytes(32, "big")

    def _sign_webauthn_assertion(self, priv_d: int, auth_data: bytes, client_data: bytes, k_seed: int = 1) -> bytes:
        signed_digest = hashlib.sha256(auth_data + hashlib.sha256(client_data).digest()).digest()
        raw = self._sign_ecdsa_p256(priv_d, signed_digest, k_seed)
        # DER 编码同时被 Worker (derToP1363) 与 Python 参考实现接受
        r_der = self._der_int(int.from_bytes(raw[:32], "big"))
        s_der = self._der_int(int.from_bytes(raw[32:], "big"))
        return b"\x30" + bytes([len(r_der) + len(s_der)]) + r_der + s_der

    @staticmethod
    def _me_user_id(me_body: dict):
        # Worker 返回嵌套 user.userID，Python 参考实现返回顶层 userID
        return (me_body.get("user") or {}).get("userID") or me_body.get("userID")

    def _passkey_challenge(self, mode: str, state: str, code_challenge: str, device_id: str):
        return self.request_json(
            "POST",
            "/api/v1/auth/passkey/challenge",
            {"mode": mode, "state": state, "codeChallenge": code_challenge, "deviceID": device_id},
        )

    def _new_passkey_ctx(self, device_id: str = "ios-passkey"):
        state = self._b64u(os.urandom(32))
        verifier = self._b64u(os.urandom(32))
        code_challenge = self._b64u(hashlib.sha256(verifier.encode("ascii")).digest())
        return {"state": state, "verifier": verifier, "code_challenge": code_challenge, "device_id": device_id}

    def test_passkey_challenge_binding_and_register_exchange_issue_pkce_bound_session(self):
        priv_d = 0x519B423D715F8B581F4FA8EE59F4771A5B44C8130B4E3EACCA54A56DDA72B464
        spki, _ = self._p256_spki(priv_d)
        spki_b64 = self._b64u(spki)
        cred_id = f"cred-{self._run_id}-reg"

        # challenge 必须严格校验 mode / state / codeChallenge / deviceID
        for bad in (
            {"mode": "signup", "state": "a" * 43, "codeChallenge": "b" * 43, "deviceID": "ios-passkey"},
            {"mode": "register", "state": "short", "codeChallenge": "b" * 43, "deviceID": "ios-passkey"},
            {"mode": "register", "state": "a" * 43, "codeChallenge": "short", "deviceID": "ios-passkey"},
            {"mode": "register", "state": "a" * 43, "codeChallenge": "b" * 43, "deviceID": "bad device!"},
            {"mode": "register", "state": "a" * 43, "codeChallenge": "b" * 43, "deviceID": "x" * 65},
            {},
        ):
            c_bad, bad_resp = self.request_json("POST", "/api/v1/auth/passkey/challenge", bad)
            self.assertEqual(c_bad, 400, f"invalid challenge body must be 400: {bad} -> {c_bad} {bad_resp}")

        ctx = self._new_passkey_ctx()
        c_ch, ch = self._passkey_challenge("register", ctx["state"], ctx["code_challenge"], ctx["device_id"])
        self.assertEqual(c_ch, 200, f"passkey challenge failed: {c_ch} {ch}")
        self.assertEqual(ch.get("expiresIn"), 300)
        self.assertTrue(ch.get("challengeID") and ch.get("challenge") and ch.get("userHandle"))
        origin, rp_hash = self._passkey_origin_and_rp()
        client_data = self._webauthn_client_data("webauthn.create", ch["challenge"], origin)
        auth_data = self._webauthn_auth_data(rp_hash, 0x45, 1)
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/passkey/register",
            {
                "challengeID": ch["challengeID"],
                "credentialID": cred_id,
                "publicKeySPKI": spki_b64,
                "username": "PasskeyOwner",
                "deviceID": ctx["device_id"],
                "state": ctx["state"],
                "clientDataJSON": self._b64u(client_data),
                "authenticatorData": self._b64u(auth_data),
            },
        )
        self.assertEqual(c_reg, 201, f"Passkey register failed: {c_reg} {reg}")
        self.assertEqual(set(reg.keys()), {"authCode", "state", "expiresIn"})
        self.assertEqual(reg["state"], ctx["state"])
        self.assertEqual(reg["expiresIn"], 120)
        self.assertRegex(reg["authCode"], r"^[A-Za-z0-9_-]{43}$")
        for forbidden in ("accessToken", "refreshToken", "apiKey", "callbackPayload", "e2eeSalt"):
            self.assertNotIn(forbidden, reg, f"register must only return authCode, leaked {forbidden}")

        # exchange 必须同时校验 code / state / deviceID / PKCE codeVerifier
        base_exchange = {
            "code": reg["authCode"],
            "state": ctx["state"],
            "deviceID": ctx["device_id"],
            "codeVerifier": ctx["verifier"],
        }
        bad_exchanges = [
            ("wrong_state", {**base_exchange, "state": self._b64u(os.urandom(32))}),
            ("wrong_device", {**base_exchange, "deviceID": "other-device"}),
            ("wrong_verifier", {**base_exchange, "codeVerifier": self._b64u(os.urandom(32))}),
            ("forged_code", {**base_exchange, "code": self._b64u(os.urandom(32))}),
            ("missing_code", {k: v for k, v in base_exchange.items() if k != "code"}),
        ]
        for label, body in bad_exchanges:
            c_bad, bad_resp = self.request_json("POST", "/api/v1/auth/passkey/exchange", body)
            self.assertEqual(c_bad, 401, f"{label} expected 401, got {c_bad}: {bad_resp}")
            self.assertEqual(bad_resp.get("error", {}).get("code"), "AUTH_CODE_INVALID", label)

        c_ex, session = self.request_json("POST", "/api/v1/auth/passkey/exchange", base_exchange)
        self.assertEqual(c_ex, 200, f"Valid exchange failed: {c_ex} {session}")
        for key in ("accessToken", "refreshToken", "userID", "e2eeSalt", "apiKeyPrefix"):
            self.assertIn(key, session, f"exchange session missing {key}")
        self.assertEqual(session.get("issuer"), "lingxi-cloud")
        self.assertEqual(session.get("audience"), "lingxi-ios-app")
        self.assertEqual(session.get("nonce"), ctx["state"])
        self.assertEqual(session.get("accountStatus"), "active")
        self.assertNotIn("apiKey", session, "exchange must not hand out the raw API key")
        self.assertNotIn("callbackPayload", session)

        # 授权码一次性：重放必须失败
        c_replay, replay_resp = self.request_json("POST", "/api/v1/auth/passkey/exchange", base_exchange)
        self.assertEqual(c_replay, 401, f"Replayed auth code must be 401: {c_replay} {replay_resp}")
        self.assertEqual(replay_resp.get("error", {}).get("code"), "AUTH_CODE_INVALID")

        bearer = {"Authorization": f"Bearer {session['accessToken']}"}
        c_me, me = self.request_json("GET", "/api/v1/me", headers=bearer)
        self.assertEqual(c_me, 200, f"Exchanged session bearer failed: {c_me} {me}")
        self.assertEqual(self._me_user_id(me), session.get("userID"))

    def test_passkey_register_rejects_bad_assertions_duplicate_and_expired_code(self):
        priv_d = 0x519B423D715F8B581F4FA8EE59F4771A5B44C8130B4E3EACCA54A56DDA72B464
        spki, _ = self._p256_spki(priv_d)
        spki_b64 = self._b64u(spki)
        cred_id = f"cred-{self._run_id}-val"
        origin, rp_hash = self._passkey_origin_and_rp()
        ctx = self._new_passkey_ctx()

        def fresh_challenge(mode="register"):
            c, ch = self._passkey_challenge(mode, ctx["state"], ctx["code_challenge"], ctx["device_id"])
            self.assertEqual(c, 200, f"challenge failed: {c} {ch}")
            return ch

        def reg_body(ch, *, cd_type="webauthn.create", cd_origin=None, rp=None, flags=0x45, sign_count=1, st=None, dev=None):
            cd = self._webauthn_client_data(cd_type, ch["challenge"], cd_origin or origin)
            ad = self._webauthn_auth_data(rp if rp is not None else rp_hash, flags, sign_count)
            return {
                "challengeID": ch["challengeID"],
                "credentialID": cred_id,
                "publicKeySPKI": spki_b64,
                "username": "PasskeyOwner",
                "deviceID": ctx["device_id"] if dev is None else dev,
                "state": ctx["state"] if st is None else st,
                "clientDataJSON": self._b64u(cd),
                "authenticatorData": self._b64u(ad),
            }

        bad_cases = [
            ("wrong_type", dict(cd_type="webauthn.get")),
            ("wrong_origin", dict(cd_origin="https://evil.example")),
            ("wrong_rpid_hash", dict(rp=b"\xaa" * 32)),
            ("missing_uv_bit", dict(flags=0x41)),
            ("missing_up_bit", dict(flags=0x04)),
            ("wrong_state", dict(st=self._b64u(os.urandom(32)))),
            ("wrong_device", dict(dev="other-device")),
        ]
        for label, overrides in bad_cases:
            ch = fresh_challenge()
            c_bad, bad_resp = self.request_json("POST", "/api/v1/auth/passkey/register", reg_body(ch, **overrides))
            self.assertEqual(c_bad, 401, f"{label} expected 401, got {c_bad}: {bad_resp}")
            self.assertEqual(bad_resp.get("error", {}).get("code"), "INVALID_WEBAUTHN_ASSERTION", label)

        # 挑战绑定 mode：login 挑战不能用于 register
        c_ch, ch_login = self._passkey_challenge("login", ctx["state"], ctx["code_challenge"], ctx["device_id"])
        self.assertEqual(c_ch, 200, ch_login)
        c_mode, mode_resp = self.request_json("POST", "/api/v1/auth/passkey/register", reg_body(ch_login))
        self.assertEqual(c_mode, 400, f"register with login-mode challenge must be 400: {c_mode} {mode_resp}")
        self.assertEqual(mode_resp.get("error", {}).get("code"), "EXPIRED_CHALLENGE")

        ch_ok = fresh_challenge()
        c_ok, reg = self.request_json("POST", "/api/v1/auth/passkey/register", reg_body(ch_ok, sign_count=7))
        self.assertEqual(c_ok, 201, f"Valid passkey register failed: {c_ok} {reg}")

        # 重复 credentialID 必须 409 CREDENTIAL_EXISTS，不能覆盖已有账号
        ch_dup = fresh_challenge()
        c_dup, dup_resp = self.request_json("POST", "/api/v1/auth/passkey/register", reg_body(ch_dup, sign_count=8))
        self.assertEqual(c_dup, 409, f"Duplicate credential must be 409: {c_dup} {dup_resp}")
        self.assertEqual(dup_resp.get("error", {}).get("code"), "CREDENTIAL_EXISTS")

        # 过期授权码必须 401 AUTH_CODE_INVALID（仅本地 Python 可直接改库；远端模式跳过）
        if self.server is not None:
            db = sqlite3.connect(str(self.db_path))
            try:
                db.execute(
                    "UPDATE auth_codes SET expires_at = ? WHERE code_hash = ?",
                    (int(time.time()) - 5, hashlib.sha256(reg["authCode"].encode("utf-8")).hexdigest()),
                )
                db.commit()
            finally:
                db.close()
            c_exp, exp_resp = self.request_json(
                "POST",
                "/api/v1/auth/passkey/exchange",
                {
                    "code": reg["authCode"],
                    "state": ctx["state"],
                    "deviceID": ctx["device_id"],
                    "codeVerifier": ctx["verifier"],
                },
            )
            self.assertEqual(c_exp, 401, f"Expired auth code must be 401: {c_exp} {exp_resp}")
            self.assertEqual(exp_resp.get("error", {}).get("code"), "AUTH_CODE_INVALID")

    def test_passkey_verify_enforces_uv_rpid_origin_signcount_and_exchange(self):
        priv_d = 0x519B423D715F8B581F4FA8EE59F4771A5B44C8130B4E3EACCA54A56DDA72B464
        spki, _ = self._p256_spki(priv_d)
        spki_b64 = self._b64u(spki)
        cred_id = f"cred-{self._run_id}-verify"
        origin, rp_hash = self._passkey_origin_and_rp()
        ctx = self._new_passkey_ctx()

        # 注册时 signCount=5，随后换出注册会话
        c_ch, ch = self._passkey_challenge("register", ctx["state"], ctx["code_challenge"], ctx["device_id"])
        self.assertEqual(c_ch, 200, ch)
        cd = self._webauthn_client_data("webauthn.create", ch["challenge"], origin)
        ad = self._webauthn_auth_data(rp_hash, 0x45, 5)
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/passkey/register",
            {
                "challengeID": ch["challengeID"],
                "credentialID": cred_id,
                "publicKeySPKI": spki_b64,
                "username": "VerifyOwner",
                "deviceID": ctx["device_id"],
                "state": ctx["state"],
                "clientDataJSON": self._b64u(cd),
                "authenticatorData": self._b64u(ad),
            },
        )
        self.assertEqual(c_reg, 201, f"register failed: {c_reg} {reg}")
        c_ex_reg, reg_session = self.request_json(
            "POST",
            "/api/v1/auth/passkey/exchange",
            {"code": reg["authCode"], "state": ctx["state"], "deviceID": ctx["device_id"], "codeVerifier": ctx["verifier"]},
        )
        self.assertEqual(c_ex_reg, 200, f"register exchange failed: {c_ex_reg} {reg_session}")

        def login_challenge():
            c, ch_resp = self._passkey_challenge("login", ctx["state"], ctx["code_challenge"], ctx["device_id"])
            self.assertEqual(c, 200, f"login challenge failed: {c} {ch_resp}")
            return ch_resp

        def verify_payload(ch_resp, *, cd_type="webauthn.get", cd_origin=None, rp=None, flags=0x05, sign_count=6, st=None, dev=None, k_seed=1):
            client_data = self._webauthn_client_data(cd_type, ch_resp["challenge"], cd_origin or origin)
            auth_data = self._webauthn_auth_data(rp if rp is not None else rp_hash, flags, sign_count)
            sig = self._sign_webauthn_assertion(priv_d, auth_data, client_data, k_seed)
            return {
                "challengeID": ch_resp["challengeID"],
                "credentialID": cred_id,
                "clientDataJSON": self._b64u(client_data),
                "authenticatorData": self._b64u(auth_data),
                "signature": self._b64u(sig),
                "deviceID": ctx["device_id"] if dev is None else dev,
                "state": ctx["state"] if st is None else st,
            }

        bad_cases = [
            ("wrong_type", dict(cd_type="webauthn.create")),
            ("wrong_origin", dict(cd_origin="https://evil.example")),
            ("wrong_rpid_hash", dict(rp=b"\xaa" * 32)),
            ("missing_up_bit", dict(flags=0x04)),
            ("missing_uv_bit", dict(flags=0x01)),
            ("wrong_state", dict(st=self._b64u(os.urandom(32)))),
            ("wrong_device", dict(dev="other-device")),
        ]
        for label, overrides in bad_cases:
            ch_bad = login_challenge()
            c_bad, bad_resp = self.request_json("POST", "/api/v1/auth/passkey/verify", verify_payload(ch_bad, **overrides))
            self.assertEqual(c_bad, 401, f"{label} expected 401, got {c_bad}: {bad_resp}")
            self.assertEqual(bad_resp.get("error", {}).get("code"), "INVALID_WEBAUTHN_ASSERTION", label)

        # 已存 signCount=5：相同或更小都视为疑似克隆验证器
        for label, sc in (("signcount_same", 5), ("signcount_lower", 4)):
            ch_sc = login_challenge()
            c_bad, bad_resp = self.request_json("POST", "/api/v1/auth/passkey/verify", verify_payload(ch_sc, sign_count=sc))
            self.assertEqual(c_bad, 401, f"{label} expected 401, got {c_bad}: {bad_resp}")
            self.assertEqual(bad_resp.get("error", {}).get("code"), "INVALID_WEBAUTHN_ASSERTION", label)

        # signCount 递增被接受：仅返回 authCode，exchange 后得到同一用户的新会话
        ch_ok = login_challenge()
        c_ok, ok_resp = self.request_json("POST", "/api/v1/auth/passkey/verify", verify_payload(ch_ok, sign_count=6))
        self.assertEqual(c_ok, 200, f"Valid WebAuthn assertion failed: {c_ok} {ok_resp}")
        self.assertEqual(set(ok_resp.keys()), {"authCode", "state", "expiresIn"})
        self.assertEqual(ok_resp["state"], ctx["state"])
        for forbidden in ("accessToken", "refreshToken", "apiKey", "callbackPayload"):
            self.assertNotIn(forbidden, ok_resp)
        c_ex, login_session = self.request_json(
            "POST",
            "/api/v1/auth/passkey/exchange",
            {"code": ok_resp["authCode"], "state": ctx["state"], "deviceID": ctx["device_id"], "codeVerifier": ctx["verifier"]},
        )
        self.assertEqual(c_ex, 200, f"verify exchange failed: {c_ex} {login_session}")
        self.assertEqual(login_session.get("userID"), reg_session.get("userID"))
        self.assertEqual(login_session.get("issuer"), "lingxi-cloud")
        self.assertEqual(login_session.get("audience"), "lingxi-ios-app")
        self.assertEqual(login_session.get("nonce"), ctx["state"])
        self.assertEqual(login_session.get("accountStatus"), "active")

        # 已更新为 6：再次提交 6 仍被拒，7 通过
        ch_same = login_challenge()
        c_same, same_resp = self.request_json("POST", "/api/v1/auth/passkey/verify", verify_payload(ch_same, sign_count=6))
        self.assertEqual(c_same, 401, f"Repeated signCount must be 401: {c_same} {same_resp}")
        self.assertEqual(same_resp.get("error", {}).get("code"), "INVALID_WEBAUTHN_ASSERTION")
        ch_next = login_challenge()
        c_next, next_resp = self.request_json("POST", "/api/v1/auth/passkey/verify", verify_payload(ch_next, sign_count=7, k_seed=2))
        self.assertEqual(c_next, 200, f"Increasing signCount must be accepted: {c_next} {next_resp}")

    def test_apple_device_challenge_response_prevents_replay(self):
        priv_d = 0x1A2B3C4D5E6F77889900AABBCCDDEEFF112233445566778899AABBCCDDEEFF01
        _, raw_pub = self._p256_spki(priv_d)
        hw_id = hashlib.sha256(raw_pub).hexdigest()[:32]
        pub_b64 = self._b64u(raw_pub)

        def new_challenge(hw=hw_id):
            c, ch = self.request_json("POST", "/api/v1/auth/apple-device/challenge", {"hardwareID": hw})
            self.assertEqual(c, 200, f"hardware challenge failed: {c} {ch}")
            self.assertEqual(set(ch.keys()), {"challengeID", "nonce", "expiresAt", "serverTime"})
            self.assertRegex(ch["nonce"], r"^[A-Za-z0-9_-]{43}$")
            return ch

        def hw_payload(ch, *, hw=hw_id, nonce=None, ts=None, sig=None, k_seed=3):
            ts_val = int(time.time()) if ts is None else ts
            nonce_val = ch["nonce"] if nonce is None else nonce
            msg = f"lingxi-apple-device.v1|{hw}|{nonce_val}|{ts_val}"
            sig_val = sig if sig is not None else self._sign_ecdsa_p256(
                priv_d, hashlib.sha256(msg.encode("utf-8")).digest(), k_seed
            )
            return {
                "hardwareID": hw,
                "publicKeyRawB64": pub_b64,
                "signatureB64": self._b64u(sig_val),
                "timestamp": ts_val,
                "challengeID": ch["challengeID"],
                "nonce": nonce_val,
                "username": "Apple 硬件用户",
                "deviceID": "iphone-16-pro",
            }

        # hardwareID 格式非法 -> 400；缺少挑战字段/公钥 -> 400
        c_fmt, _ = self.request_json("POST", "/api/v1/auth/apple-device/challenge", {"hardwareID": "hw_test_0123456789abcdef"})
        self.assertEqual(c_fmt, 400)
        c_old, _ = self.request_json("POST", "/api/v1/auth/apple-device", {"hardwareID": hw_id, "username": "伪造用户"})
        self.assertEqual(c_old, 400, f"Unsigned hardware login must return 400, got {c_old}")

        # 正常流程：取 challenge -> 签 "lingxi-apple-device.v1|<hw>|<nonce>|<ts>" -> 200
        ch = new_challenge()
        payload = hw_payload(ch)
        c_ok, hw_res = self.request_json("POST", "/api/v1/auth/apple-device", payload)
        self.assertEqual(c_ok, 200, f"Signed hardware login failed: {c_ok} {hw_res}")
        self.assertTrue(hw_res.get("accessToken"))

        # 同一挑战/签名重放必须 401 INVALID_CHALLENGE
        c_replay, replay_resp = self.request_json("POST", "/api/v1/auth/apple-device", payload)
        self.assertEqual(c_replay, 401, f"Hardware replay must fail 401: {c_replay} {replay_resp}")
        self.assertEqual(replay_resp.get("error", {}).get("code"), "INVALID_CHALLENGE")

        # bad nonce / bad challengeID / hardware mismatch / stale timestamp -> 401 INVALID_CHALLENGE
        ch = new_challenge()
        for label, mutate in (
            ("bad_nonce", lambda p: {**p, "nonce": self._b64u(os.urandom(32))}),
            ("bad_challenge_id", lambda p: {**p, "challengeID": str(uuid.uuid4())}),
            ("stale_timestamp", lambda p: {**p, "timestamp": int(time.time()) - 600}),
            ("hardware_mismatch", lambda p: {**p, "hardwareID": "0" * 32}),
        ):
            c_bad, bad_resp = self.request_json("POST", "/api/v1/auth/apple-device", mutate(hw_payload(ch)))
            self.assertEqual(c_bad, 401, f"{label} expected 401, got {c_bad}: {bad_resp}")
            self.assertEqual(bad_resp.get("error", {}).get("code"), "INVALID_CHALLENGE", label)

        # 公钥与 hardwareID 不匹配 -> 401
        other_priv = 0x2B3C4D5E6F708192A3B4C5D6E7F8091A2B3C4D5E6F708192A3B4C5D6E7F8091
        _, other_pub = self._p256_spki(other_priv)
        ch_mis = new_challenge()
        p_mis = hw_payload(ch_mis)
        p_mis["publicKeyRawB64"] = self._b64u(other_pub)
        other_msg = f"lingxi-apple-device.v1|{hw_id}|{ch_mis['nonce']}|{p_mis['timestamp']}"
        p_mis["signatureB64"] = self._b64u(
            self._sign_ecdsa_p256(other_priv, hashlib.sha256(other_msg.encode("utf-8")).digest(), 4)
        )
        c_mis, mis_resp = self.request_json("POST", "/api/v1/auth/apple-device", p_mis)
        self.assertEqual(c_mis, 401, f"hardwareID/pubkey mismatch must be 401: {c_mis} {mis_resp}")

        # 签名错误 -> 401（挑战已消费）
        ch_badsig = new_challenge()
        c_bs, bs_resp = self.request_json(
            "POST", "/api/v1/auth/apple-device", hw_payload(ch_badsig, sig=b"\x00" * 64)
        )
        self.assertEqual(c_bs, 401, f"Bad hardware signature must be 401: {c_bs} {bs_resp}")

        # 过期挑战 -> 401 INVALID_CHALLENGE（仅本地 Python 可直接改库；远端模式跳过）
        if self.server is not None:
            ch_exp = new_challenge()
            db = sqlite3.connect(str(self.db_path))
            try:
                db.execute(
                    "UPDATE device_challenges SET expires_at = ? WHERE id = ?",
                    (int(time.time()) - 5, ch_exp["challengeID"]),
                )
                db.commit()
            finally:
                db.close()
            c_exp, exp_resp = self.request_json("POST", "/api/v1/auth/apple-device", hw_payload(ch_exp))
            self.assertEqual(c_exp, 401, f"Expired hardware challenge must be 401: {c_exp} {exp_resp}")
            self.assertEqual(exp_resp.get("error", {}).get("code"), "INVALID_CHALLENGE")

    def test_password_change_requires_step_up_rotates_api_key_and_revokes_sessions(self):
        email = f"revoke-{self._run_id}@lingxi.im"
        old_password = "oldpassword123"
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/register",
            {"email": email, "username": f"revoke_user_{self._run_id}", "password": old_password},
        )
        self.assertEqual(c_reg, 201)
        old_refresh = reg["refreshToken"]
        old_api_key = reg["apiKey"]
        old_salt = reg["e2eeSalt"]
        bearer = {"Authorization": f"Bearer {reg['accessToken']}"}

        # 缺少/错误当前密码 -> 401 STEP_UP_REQUIRED
        for label, payload in (
            ("missing_step_up", {"newPassword": "newpassword123", "rotateE2EESalt": True}),
            ("wrong_step_up", {"currentPassword": "not-the-password", "newPassword": "newpassword123", "rotateE2EESalt": True}),
        ):
            c_bad, bad_resp = self.request_json("POST", "/api/v1/auth/password/change", payload, headers=bearer)
            self.assertEqual(c_bad, 401, f"{label} expected 401, got {c_bad}: {bad_resp}")
            self.assertEqual(bad_resp.get("error", {}).get("code"), "STEP_UP_REQUIRED", label)

        # 弱新密码 -> 400 WEAK_PASSWORD
        c_weak, weak_resp = self.request_json(
            "POST",
            "/api/v1/auth/password/change",
            {"currentPassword": old_password, "newPassword": "short7!", "rotateE2EESalt": False},
            headers=bearer,
        )
        self.assertEqual(c_weak, 400, f"Weak new password must be 400: {c_weak} {weak_resp}")
        self.assertEqual(weak_resp.get("error", {}).get("code"), "WEAK_PASSWORD")

        c_pw, pw_res = self.request_json(
            "POST",
            "/api/v1/auth/password/change",
            {"currentPassword": old_password, "newPassword": "newpassword123", "rotateE2EESalt": True},
            headers=bearer,
        )
        self.assertEqual(c_pw, 200, f"Password change failed: {c_pw} {pw_res}")
        self.assertTrue(pw_res.get("sessionsRevoked"))
        self.assertEqual(pw_res.get("e2eeSalt"), pw_res.get("newE2eeSalt"))
        self.assertTrue(pw_res.get("e2eeSalt"))
        self.assertNotEqual(pw_res.get("e2eeSalt"), old_salt)
        self.assertIsInstance(pw_res.get("rotatedAt"), str)
        new_api_key = pw_res.get("apiKey", "")
        self.assertTrue(new_api_key.startswith("lx_live_"), f"password change must rotate API key: {pw_res}")
        self.assertTrue(pw_res.get("apiKeyPrefix"))
        self.assertNotEqual(new_api_key, old_api_key)

        # 旧 bearer / 旧 refresh / 旧 API key 立即失效
        c_me_old, _ = self.request_json("GET", "/api/v1/me", headers=bearer)
        self.assertEqual(c_me_old, 401, "Old bearer must be revoked after password change")
        c_ref, _ = self.request_json("POST", "/api/v1/auth/refresh", {"refreshToken": old_refresh})
        self.assertEqual(c_ref, 401, "Old refresh token must be revoked after password change")
        c_oldkey, _ = self.request_json("GET", "/api/v1/me", headers={"X-API-Key": old_api_key})
        self.assertEqual(c_oldkey, 401, "Old API key must be revoked after password change")

        # 新 API key 可用
        c_newkey, newkey_me = self.request_json("GET", "/api/v1/me", headers={"X-API-Key": new_api_key})
        self.assertEqual(c_newkey, 200, f"Rotated API key failed: {c_newkey} {newkey_me}")
        self.assertEqual(self._me_user_id(newkey_me), reg.get("userID"))
        newkey_prefix = (newkey_me.get("user") or {}).get("apiKeyPrefix") or newkey_me.get("apiKeyPrefix")
        self.assertEqual(newkey_prefix, pw_res.get("apiKeyPrefix"))

        # 旧密码不能登录，新密码可以
        c_old_login, _ = self.request_json("POST", "/api/v1/auth/login", {"account": email, "password": old_password})
        self.assertEqual(c_old_login, 401)
        c_login, login_res = self.request_json(
            "POST", "/api/v1/auth/login", {"account": email, "password": "newpassword123"}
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

    def test_password_change_without_salt_rotation_preserves_e2ee_salt(self):
        email = f"keepsalt-{self._run_id}@lingxi.im"
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/register",
            {"email": email, "username": f"keepsalt_user_{self._run_id}", "password": "oldpassword123"},
        )
        self.assertEqual(c_reg, 201)
        old_salt = reg["e2eeSalt"]
        bearer = {"Authorization": f"Bearer {reg['accessToken']}"}
        c_pw, pw_res = self.request_json(
            "POST",
            "/api/v1/auth/password/change",
            {"currentPassword": "oldpassword123", "newPassword": "anotherpassword", "rotateE2EESalt": False},
            headers=bearer,
        )
        self.assertEqual(c_pw, 200, f"Password change failed: {c_pw} {pw_res}")
        self.assertEqual(pw_res.get("e2eeSalt"), old_salt, "rotateE2EESalt=false must preserve existing e2eeSalt")
        self.assertEqual(pw_res.get("newE2eeSalt"), old_salt)
        self.assertTrue(pw_res.get("apiKey", "").startswith("lx_live_"))
        c_login, login_res = self.request_json(
            "POST", "/api/v1/auth/login", {"account": email, "password": "anotherpassword"}
        )
        self.assertEqual(c_login, 200)
        self.assertEqual(login_res.get("e2eeSalt"), old_salt)

    def test_logout_and_logout_all_revoke_access_and_refresh_sessions(self):
        email = f"logout-{self._run_id}@lingxi.im"
        c_reg, reg_a = self.request_json(
            "POST",
            "/api/v1/auth/register",
            {"email": email, "username": f"logout_user_{self._run_id}", "password": "password123", "deviceID": "dev-a"},
        )
        self.assertEqual(c_reg, 201)
        c_login, reg_b = self.request_json(
            "POST", "/api/v1/auth/login", {"account": email, "password": "password123", "deviceID": "dev-b"}
        )
        self.assertEqual(c_login, 200)
        bearer_a = {"Authorization": f"Bearer {reg_a['accessToken']}"}
        bearer_b = {"Authorization": f"Bearer {reg_b['accessToken']}"}

        # API-key 认证没有 sid：logout 必须 400 BAD_REQUEST
        c_apikey, apikey_resp = self.request_json(
            "POST", "/api/v1/auth/logout", {}, headers={"X-API-Key": reg_a["apiKey"]}
        )
        self.assertEqual(c_apikey, 400, f"API-key logout must be 400: {c_apikey} {apikey_resp}")
        self.assertEqual(apikey_resp.get("error", {}).get("code"), "BAD_REQUEST")

        # logout 只吊销当前会话
        c_logout, logout_resp = self.request_json("POST", "/api/v1/auth/logout", {}, headers=bearer_a)
        self.assertEqual(c_logout, 200, f"logout failed: {c_logout} {logout_resp}")
        self.assertEqual(logout_resp.get("ok"), True)
        self.assertEqual(logout_resp.get("revokedSessions"), 1)
        c_me_a, _ = self.request_json("GET", "/api/v1/me", headers=bearer_a)
        self.assertEqual(c_me_a, 401, "Logged-out bearer must be rejected")
        c_ref_a, _ = self.request_json("POST", "/api/v1/auth/refresh", {"refreshToken": reg_a["refreshToken"]})
        self.assertEqual(c_ref_a, 401, "Logged-out refresh token must be rejected")
        c_me_b, _ = self.request_json("GET", "/api/v1/me", headers=bearer_b)
        self.assertEqual(c_me_b, 200, "Other device session must remain valid after logout")

        # logout-all 吊销该用户全部设备会话
        c_all, all_resp = self.request_json("POST", "/api/v1/auth/logout-all", {}, headers=bearer_b)
        self.assertEqual(c_all, 200, f"logout-all failed: {c_all} {all_resp}")
        self.assertEqual(all_resp.get("ok"), True)
        self.assertGreaterEqual(all_resp.get("revokedSessions", 0), 1)
        c_me_b2, _ = self.request_json("GET", "/api/v1/me", headers=bearer_b)
        self.assertEqual(c_me_b2, 401, "logout-all must revoke other device bearer")
        c_ref_b, _ = self.request_json("POST", "/api/v1/auth/refresh", {"refreshToken": reg_b["refreshToken"]})
        self.assertEqual(c_ref_b, 401, "logout-all must revoke refresh tokens")

    def test_refresh_rotates_session_and_revokes_old_access_token(self):
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/register",
            {"email": f"refresh-{self._run_id}@lingxi.im", "username": f"refresh_user_{self._run_id}", "password": "password123"},
        )
        self.assertEqual(c_reg, 201)
        old_bearer = {"Authorization": f"Bearer {reg['accessToken']}"}
        c_ref, refreshed = self.request_json("POST", "/api/v1/auth/refresh", {"refreshToken": reg["refreshToken"]})
        self.assertEqual(c_ref, 200, f"refresh failed: {c_ref} {refreshed}")
        self.assertTrue(refreshed.get("accessToken"))
        self.assertNotEqual(refreshed.get("accessToken"), reg["accessToken"])
        c_old, _ = self.request_json("GET", "/api/v1/me", headers=old_bearer)
        self.assertEqual(c_old, 401, "Old access token must be 401 immediately after refresh rotation")
        c_new, _ = self.request_json("GET", "/api/v1/me", headers={"Authorization": f"Bearer {refreshed['accessToken']}"})
        self.assertEqual(c_new, 200)
        c_replay, _ = self.request_json("POST", "/api/v1/auth/refresh", {"refreshToken": reg["refreshToken"]})
        self.assertEqual(c_replay, 401, "Old refresh token must be single-use")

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

        # 通行密钥页：缺少 state/code_challenge 时显示错误且不生成客户端参数；合法参数嵌入页面并只回调 authCode+state
        with urllib.request.urlopen(self.base_url + "/auth/apple-passkey", timeout=5) as resp:
            bare_html = resp.read().decode("utf-8")
        self.assertIn("const CONFIG_OK = false;", bare_html)
        self.assertNotIn("callbackPayload", bare_html)
        state_ok = self._b64u(os.urandom(32))
        cc_ok = self._b64u(os.urandom(32))
        q = urllib.parse.urlencode({"deviceID": "ios-passkey", "state": state_ok, "code_challenge": cc_ok, "code_challenge_method": "S256"})
        with urllib.request.urlopen(self.base_url + "/auth/apple-passkey?" + q, timeout=5) as resp:
            pk_html = resp.read().decode("utf-8")
        self.assertIn("const CONFIG_OK = true;", pk_html)
        self.assertIn(state_ok, pk_html)
        self.assertIn(cc_ok, pk_html)
        self.assertIn("lingxi://auth-callback?code=", pk_html)
        self.assertNotIn("callbackPayload", pk_html)
        self.assertNotIn("payload=", pk_html)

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

    # ------------------------------------------------------------ P1-1 / P1-8 backend fixes

    def _register_user_with_consent(self, tag: str, consent: bool = False):
        c_reg, reg = self.request_json(
            "POST",
            "/api/v1/auth/register",
            {
                "email": f"{tag}-{self._run_id}-{uuid.uuid4().hex[:6]}@lingxi.im",
                "username": f"{tag}_{self._run_id}_{uuid.uuid4().hex[:4]}",
                "password": "password123",
            },
        )
        self.assertEqual(c_reg, 201, f"register failed: {c_reg} {reg}")
        bearer = {"Authorization": f"Bearer {reg['accessToken']}"}
        if consent:
            c_consent, consent_body = self.request_json(
                "POST",
                "/api/v1/compliance/consent",
                {"scope": "typing_analytics", "granted": True, "policyVersion": "2026.11-v1"},
                headers=bearer,
            )
            self.assertEqual(c_consent, 200, f"consent failed: {c_consent} {consent_body}")
        return reg, bearer

    def test_sync_push_atomic_lww_unique_server_seq_and_pagination(self):
        reg, bearer = self._register_user_with_consent("sync-lww")
        user_id = reg["userID"]

        # Concurrent HTTP pushes: many distinct keys + a contended key with varying (lamportTS, deviceID).
        thread_count = 8
        errors = []
        results = []

        def http_worker(i: int) -> None:
            dev = f"dev-{i:02d}"
            changes = [
                {
                    "namespace": "settings",
                    "key": "hot",
                    "ciphertext": base64.b64encode(f"hot-{i}".encode("ascii")).decode("ascii"),
                    "lamportTS": 100 + i,
                    "deviceID": dev,
                    "schemaVersion": 1,
                },
                {
                    "namespace": "settings",
                    "key": f"u-{i}-a",
                    "ciphertext": "AA==",
                    "lamportTS": 5,
                    "deviceID": dev,
                },
                {
                    "namespace": "settings",
                    "key": f"u-{i}-b",
                    "ciphertext": "LXE1" + base64.b64encode(f"legacy-{i}".encode("ascii")).decode("ascii"),
                    "lamportTS": 5,
                    "deviceID": dev,
                },
            ]
            try:
                code, body = self.request_json(
                    "POST", "/api/v1/sync/push", {"changes": changes}, headers=bearer
                )
                results.append((i, code, body))
            except Exception as exc:  # pragma: no cover - surfaced via assertion below
                errors.append((i, exc))

        threads = [threading.Thread(target=http_worker, args=(i,)) for i in range(thread_count)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=20)

        self.assertEqual(errors, [], f"concurrent HTTP push errors: {errors}")
        self.assertEqual(len(results), thread_count)
        for i, code, body in results:
            self.assertEqual(code, 200, f"thread {i} push failed: {code} {body}")
            self.assertEqual(
                body.get("accepted", 0) + len(body.get("conflicts", [])),
                3,
                f"thread {i} response must account for all 3 changes: {body}",
            )

        # Pagination over all settings records must visit each key exactly once and advance cursor.
        seen_keys = []
        cursor = 0
        pages = 0
        while True:
            c_page, page = self.request_json(
                "GET", f"/api/v1/sync/pull?namespace=settings&since={cursor}&limit=2", headers=bearer
            )
            self.assertEqual(c_page, 200, f"pull failed: {c_page} {page}")
            pages += 1
            self.assertLess(pages, 50, "pagination did not terminate")
            for ch in page.get("changes", []):
                seen_keys.append(ch["key"])
            if not page.get("hasMore"):
                break
            next_cursor = page.get("nextCursor", 0)
            self.assertGreater(next_cursor, cursor, "nextCursor must advance")
            cursor = next_cursor

        expected_keys = {"hot"} | {f"u-{i}-{s}" for i in range(thread_count) for s in ("a", "b")}
        self.assertEqual(len(seen_keys), len(set(seen_keys)), f"pagination returned duplicates: {seen_keys}")
        self.assertEqual(set(seen_keys), expected_keys)

        # LWW winner for the contended key: max (lamportTS, deviceID) across concurrent writers.
        c_all, all_page = self.request_json(
            "GET", "/api/v1/sync/pull?namespace=settings&since=0&limit=200", headers=bearer
        )
        self.assertEqual(c_all, 200)
        hot = next(ch for ch in all_page["changes"] if ch["key"] == "hot")
        winner = max((100 + i, f"dev-{i:02d}", i) for i in range(thread_count))
        self.assertEqual(hot["lamportTS"], winner[0])
        self.assertEqual(hot["deviceID"], winner[1])
        self.assertEqual(hot["ciphertext"], base64.b64encode(f"hot-{winner[2]}".encode("ascii")).decode("ascii"))

        if self.server is None:
            return

        # Local: server_seq is unique per user and dense (1..N) after concurrent pushes.
        db = sqlite3.connect(str(self.db_path))
        try:
            count, distinct, min_seq, max_seq = db.execute(
                "SELECT COUNT(*), COUNT(DISTINCT server_seq), MIN(server_seq), MAX(server_seq) "
                "FROM sync_records WHERE user_id = ?",
                (user_id,),
            ).fetchone()
        finally:
            db.close()
        accepted_total = sum(body.get("accepted", 0) for _i, _code, body in results)
        self.assertEqual(count, len(expected_keys))
        self.assertEqual(distinct, count, "server_seq must be unique per user under concurrent pushes")
        # Every accepted insert or LWW update allocates exactly one fresh server_seq starting from 1.
        # (min_seq can exceed 1 only when the row that received seq 1 was later superseded by LWW.)
        self.assertEqual(
            max_seq,
            accepted_total,
            "accepted changes must map 1:1 to unique server_seq values with no gaps or restarts",
        )
        self.assertGreaterEqual(min_seq, 1)
        self.assertGreaterEqual(accepted_total, len(expected_keys))

        # Local: simulate concurrent processes (independent LingxiDatabase instances/connections)
        # pushing the same key; BEGIN IMMEDIATE must serialize them without duplicate server_seq.
        instances = [lingxi_server.LingxiDatabase(self.db_path, jwt_secret="s" * 32) for _ in range(4)]
        proc_errors = []
        proc_conflicts = []

        def db_worker(idx: int, inst) -> None:
            try:
                conflicts = inst.sync_push(
                    user_id,
                    [
                        {
                            "namespace": "settings",
                            "key": "proc-hot",
                            "ciphertext": base64.b64encode(f"proc-{idx}".encode("ascii")).decode("ascii"),
                            "lamportTS": 500 + idx,
                            "deviceID": f"proc-dev-{idx}",
                        },
                        {
                            "namespace": "settings",
                            "key": f"proc-{idx}",
                            "ciphertext": "AA==",
                            "lamportTS": 1,
                            "deviceID": f"proc-dev-{idx}",
                        },
                    ],
                )
                proc_conflicts.append(len(conflicts))
            except Exception as exc:  # pragma: no cover
                proc_errors.append((idx, exc))

        db_threads = [threading.Thread(target=db_worker, args=(i, inst)) for i, inst in enumerate(instances)]
        for t in db_threads:
            t.start()
        for t in db_threads:
            t.join(timeout=20)
        self.assertEqual(proc_errors, [], f"cross-connection sync_push errors: {proc_errors}")

        db = sqlite3.connect(str(self.db_path))
        try:
            total, distinct_total, max_total = db.execute(
                "SELECT COUNT(*), COUNT(DISTINCT server_seq), MAX(server_seq) FROM sync_records WHERE user_id = ?",
                (user_id,),
            ).fetchone()
            proc_hot = db.execute(
                "SELECT ciphertext_b64, lamport_ts, device_id FROM sync_records "
                "WHERE user_id = ? AND namespace = 'settings' AND record_key = 'proc-hot'",
                (user_id,),
            ).fetchone()
        finally:
            db.close()
        self.assertEqual(total, count + 1 + len(instances), "unique proc keys + proc-hot must be stored")
        self.assertEqual(distinct_total, total, "cross-connection pushes must not duplicate server_seq")
        proc_hot_accepted = len(instances) - sum(proc_conflicts)
        self.assertEqual(
            max_total,
            max_seq + len(instances) + proc_hot_accepted,
            "each accepted cross-connection write must allocate exactly one new server_seq",
        )
        self.assertEqual(proc_hot[1], 503)
        self.assertEqual(proc_hot[2], "proc-dev-3")
        self.assertEqual(proc_hot[0], base64.b64encode(b"proc-3").decode("ascii"))

    def test_sync_push_rejects_invalid_entries_without_partial_apply(self):
        _reg, bearer = self._register_user_with_consent("sync-invalid")
        valid_entry = {
            "namespace": "settings",
            "key": "must-not-persist",
            "ciphertext": "AA==",
            "lamportTS": 3,
            "deviceID": "dev-valid",
        }
        invalid_entries = [
            {"namespace": "settings", "key": "", "ciphertext": "AA==", "lamportTS": 1},
            {"namespace": "", "key": "k", "ciphertext": "AA==", "lamportTS": 1},
            {"namespace": "settings", "key": "k", "ciphertext": 123, "lamportTS": 1},
            {"namespace": "settings", "key": "k", "ciphertext": "AA==", "lamportTS": -1},
            {"namespace": "settings", "key": "k", "ciphertext": "AA==", "lamportTS": "5"},
            {"namespace": "settings", "key": "k", "ciphertext": "AA==", "lamportTS": 1.5},
            {"namespace": "settings", "key": "k", "ciphertext": "AA==", "lamportTS": 1, "schemaVersion": 0},
            {"namespace": "n" * 65, "key": "k", "ciphertext": "AA==", "lamportTS": 1},
            {"namespace": "settings", "key": "k" * 257, "ciphertext": "AA==", "lamportTS": 1},
            "not-an-object",
        ]
        for bad in invalid_entries:
            code, body = self.request_json(
                "POST", "/api/v1/sync/push", {"changes": [valid_entry, bad]}, headers=bearer
            )
            self.assertEqual(code, 400, f"invalid sync entry must be 400: {bad} -> {code} {body}")
            self.assertEqual(body.get("error", {}).get("code"), "BAD_REQUEST", f"{bad}: {body}")
            rejected = body.get("error", {}).get("rejected")
            self.assertIsInstance(rejected, list, f"error must include rejected list: {body}")
            self.assertIn(1, [item.get("index") for item in rejected])
            self.assertNotIn("accepted", body, "invalid batch must not report accepted count")

        c_pull, page = self.request_json(
            "GET", "/api/v1/sync/pull?namespace=settings&since=0&limit=200", headers=bearer
        )
        self.assertEqual(c_pull, 200)
        self.assertEqual(page.get("changes"), [], "invalid batch must not partially apply valid entries")

        c_type, type_body = self.request_json(
            "POST", "/api/v1/sync/push", {"changes": {"not": "a-list"}}, headers=bearer
        )
        self.assertEqual(c_type, 400)
        self.assertEqual(type_body.get("error", {}).get("code"), "BAD_REQUEST")

        # Legacy fixture "AA==" and legacy LXE1 ciphertexts remain accepted (no LXE prefix requirement).
        for key, ct in (("legacy-aa", "AA=="), ("legacy-lxe1", "LXE1" + base64.b64encode(b"legacy").decode("ascii"))):
            code, body = self.request_json(
                "POST",
                "/api/v1/sync/push",
                {
                    "changes": [
                        {
                            "namespace": "settings",
                            "key": key,
                            "ciphertext": ct,
                            "lamportTS": 4,
                            "deviceID": "dev-valid",
                            "schemaVersion": 1,
                        }
                    ]
                },
                headers=bearer,
            )
            self.assertEqual(code, 200, f"legacy ciphertext {key} rejected: {code} {body}")
            self.assertEqual(body.get("accepted"), 1)
            self.assertEqual(body.get("conflicts"), [])

    def test_analytics_routes_enforce_db_backed_rate_limits(self):
        _reg, bearer = self._register_user_with_consent("rate-analytics", consent=True)
        cases = [
            ("/api/v1/analytics/typing-events", {"events": []}, 120),
            ("/api/v1/analytics/api-usage", {"logs": []}, 120),
            ("/api/v1/analytics/lexicon-habits", {"words": [], "domainScores": {}}, 30),
        ]
        for route, payload, limit in cases:
            for idx in range(limit):
                code, body = self.request_json("POST", route, payload, headers=bearer)
                self.assertEqual(
                    code, 200, f"{route} call {idx + 1}/{limit} should pass before limit: {code} {body}"
                )
            code, headers, body = self._raw_request(
                "POST", route, json.dumps(payload).encode("utf-8"), headers=bearer
            )
            self.assertEqual(code, 429, f"{route} call {limit + 1} must be 429 RATE_LIMITED: {code} {body}")
            self.assertEqual(body.get("error", {}).get("code"), "RATE_LIMITED")
            retry_after = headers.get("Retry-After") or headers.get("retry-after")
            self.assertIsNotNone(retry_after, f"{route} 429 must include Retry-After header")
            self.assertGreaterEqual(int(retry_after), 1)
            self.assertLessEqual(int(retry_after), 3600)

        if self.server is not None:
            db = sqlite3.connect(str(self.db_path))
            try:
                rows = dict(
                    db.execute(
                        "SELECT bucket, count FROM rate_limit_windows WHERE bucket LIKE 'analytics:%'"
                    ).fetchall()
                )
            finally:
                db.close()
            self.assertEqual(len(rows), 3, f"expected three analytics buckets, got {rows}")
            self.assertEqual(sorted(rows.values()), [30, 120, 120])

    def test_b2b_client_rate_limit_is_persisted_and_enforced(self):
        if self.server is not None:
            os.environ["LINGXI_ADMIN_TOKEN"] = "b2b-rate-admin-token"
            admin_headers = {"X-Admin-Token": "b2b-rate-admin-token"}
        else:
            ext_admin = os.environ.get("LINGXI_TEST_ADMIN_TOKEN", "").strip()
            if not ext_admin:
                self.skipTest("LINGXI_TEST_ADMIN_TOKEN required for remote B2B rate limit test")
            admin_headers = {"X-Admin-Token": ext_admin}

        code, created = self.request_json(
            "POST",
            "/api/v1/b2b/clients",
            {"org": f"RateOrg-{self._run_id}", "scopes": "profile:read,aggregate:read", "rateLimit": 2},
            headers=admin_headers,
        )
        self.assertEqual(code, 201, f"create b2b client failed: {code} {created}")
        self.assertEqual(created.get("rateLimit"), 2, f"rateLimit must be echoed: {created}")
        service_key = created["serviceKey"]
        client_id = created.get("clientID") or created.get("id")

        code_hi, hi = self.request_json(
            "POST", "/api/v1/b2b/clients", {"org": "HighLimit", "rateLimit": 5000}, headers=admin_headers
        )
        self.assertEqual(code_hi, 201, f"create high-rate client failed: {code_hi} {hi}")
        self.assertEqual(hi.get("rateLimit"), 1000, "rateLimit must be clamped to 1000")
        code_lo, lo = self.request_json(
            "POST", "/api/v1/b2b/clients", {"org": "LowLimit", "rateLimit": 0}, headers=admin_headers
        )
        self.assertEqual(code_lo, 201, f"create low-rate client failed: {code_lo} {lo}")
        self.assertEqual(lo.get("rateLimit"), 1, "rateLimit must be clamped to at least 1")

        if self.server is not None:
            db = sqlite3.connect(str(self.db_path))
            try:
                stored = db.execute("SELECT rate_limit FROM api_clients WHERE id = ?", (client_id,)).fetchone()
                hi_stored = db.execute(
                    "SELECT rate_limit FROM api_clients WHERE id = ?", (hi.get("clientID") or hi.get("id"),)
                ).fetchone()
                lo_stored = db.execute(
                    "SELECT rate_limit FROM api_clients WHERE id = ?", (lo.get("clientID") or lo.get("id"),)
                ).fetchone()
            finally:
                db.close()
            self.assertEqual(stored[0], 2)
            self.assertEqual(hi_stored[0], 1000)
            self.assertEqual(lo_stored[0], 1)

        for idx in range(2):
            c_agg, agg = self.request_json(
                "GET", "/api/v1/b2b/aggregate-profiles", headers={"X-Service-Key": service_key}
            )
            self.assertEqual(c_agg, 200, f"aggregate call {idx + 1} failed: {c_agg} {agg}")
            self.assertTrue(agg.get("auditLogged"))

        code_lim, lim_headers, lim_body = self._raw_request(
            "GET", "/api/v1/b2b/aggregate-profiles", headers={"X-Service-Key": service_key}
        )
        self.assertEqual(code_lim, 429, f"third aggregate call must be 429: {code_lim} {lim_body}")
        self.assertEqual(lim_body.get("error", {}).get("code"), "RATE_LIMITED")
        retry_after = lim_headers.get("Retry-After") or lim_headers.get("retry-after")
        self.assertIsNotNone(retry_after, "B2B 429 must include Retry-After header")
        self.assertGreaterEqual(int(retry_after), 1)
        self.assertLessEqual(int(retry_after), 60)

        if self.server is not None:
            db = sqlite3.connect(str(self.db_path))
            try:
                counts = db.execute(
                    "SELECT call_count, billable_units FROM api_clients WHERE id = ?", (client_id,)
                ).fetchone()
                audit_rows = db.execute(
                    "SELECT status_code FROM b2b_audit_logs WHERE client_id = ? ORDER BY id", (client_id,)
                ).fetchall()
            finally:
                db.close()
            self.assertEqual(counts[0], 2, "call_count must not count the 429")
            self.assertEqual(counts[1], 2, "billable_units must not be charged on 429")
            statuses = [row[0] for row in audit_rows]
            self.assertEqual(statuses, [200, 200, 429], f"expected 2x200 + 1x429 audit rows, got {statuses}")

    def test_lexicon_habits_payload_caps_reject_oversize_payloads(self):
        _reg, bearer = self._register_user_with_consent("lexcaps", consent=True)
        rejected_cases = [
            ({"words": ["w"] * 201}, "BATCH_TOO_LARGE"),
            ({"words": ["a" * 65]}, "BAD_REQUEST"),
            ({"words": "not-an-array"}, "BAD_REQUEST"),
            ({"words": [123]}, "BAD_REQUEST"),
            ({"words": [], "domainScores": {f"领域{i}": i + 1 for i in range(51)}}, "BATCH_TOO_LARGE"),
            ({"words": [], "domainScores": ["not", "an-object"]}, "BAD_REQUEST"),
        ]
        for payload, expected_code in rejected_cases:
            code, body = self.request_json(
                "POST", "/api/v1/analytics/lexicon-habits", payload, headers=bearer
            )
            self.assertEqual(code, 400, f"oversize lexicon payload must be 400: {payload} -> {code} {body}")
            self.assertEqual(body.get("error", {}).get("code"), expected_code, f"{payload}: {body}")

        accepted_cases = [
            {"words": ["a" * 64]},
            {"words": ["词"] * 200},
            {"words": [], "domainScores": {f"领域{i}": i + 1 for i in range(50)}},
        ]
        for payload in accepted_cases:
            code, body = self.request_json(
                "POST", "/api/v1/analytics/lexicon-habits", payload, headers=bearer
            )
            self.assertEqual(code, 200, f"boundary lexicon payload should pass: {code} {body}")

    def test_migration_0004_adds_rate_limit_windows_and_user_seq_index(self):
        migration_dir = ROOT / "CloudflareWorker" / "migrations"
        migration_path = migration_dir / "0004_sync_and_rate_limits.sql"
        self.assertTrue(migration_path.exists(), "CloudflareWorker/migrations/0004_sync_and_rate_limits.sql must exist")
        conn = sqlite3.connect(":memory:")
        try:
            for path in sorted(migration_dir.glob("*.sql")) + sorted((ROOT / "CloudflareWorker" / "migrations_post_deploy").glob("*.sql")):
                conn.executescript(path.read_text(encoding="utf-8"))
            # 0004 must be idempotent-ish (safe to re-run).
            conn.executescript(migration_path.read_text(encoding="utf-8"))
            applied = conn.execute("SELECT version, name FROM schema_migrations").fetchall()
            tables = {row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
            rl_cols = [row[1] for row in conn.execute("PRAGMA table_info(rate_limit_windows)").fetchall()]
            rl_pk = [row[1] for row in conn.execute("PRAGMA table_info(rate_limit_windows)").fetchall() if row[5]]
            sync_indexes = {row[1] for row in conn.execute("PRAGMA index_list(sync_records)").fetchall()}
            rl_indexes = {row[1] for row in conn.execute("PRAGMA index_list(rate_limit_windows)").fetchall()}
            seq_index_cols = [row[2] for row in conn.execute("PRAGMA index_info(idx_sync_records_user_seq)").fetchall()]
            rl_start_cols = [row[2] for row in conn.execute("PRAGMA index_info(idx_rate_limit_windows_start)").fetchall()]
        finally:
            conn.close()
        self.assertIn((4, "0004_sync_and_rate_limits"), applied)
        self.assertIn("rate_limit_windows", tables)
        self.assertEqual(rl_cols, ["bucket", "window_start", "count"])
        self.assertEqual(rl_pk, ["bucket", "window_start"])
        self.assertIn("idx_sync_records_user_seq", sync_indexes)
        self.assertEqual(seq_index_cols, ["user_id", "server_seq"])
        self.assertIn("idx_rate_limit_windows_start", rl_indexes)
        self.assertEqual(rl_start_cols, ["window_start"])

        # Server/schema.sql fresh schema mirrors migration 0004.
        fresh = sqlite3.connect(":memory:")
        try:
            fresh.executescript((SERVER_DIR / "schema.sql").read_text(encoding="utf-8"))
            fresh_tables = {row[0] for row in fresh.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
            fresh_sync_idx = {row[1] for row in fresh.execute("PRAGMA index_list(sync_records)").fetchall()}
            fresh_rl_idx = {row[1] for row in fresh.execute("PRAGMA index_list(rate_limit_windows)").fetchall()}
            fresh_applied = fresh.execute("SELECT version, name FROM schema_migrations").fetchall()
        finally:
            fresh.close()
        self.assertIn("rate_limit_windows", fresh_tables)
        self.assertIn("idx_sync_records_user_seq", fresh_sync_idx)
        self.assertIn("idx_rate_limit_windows_start", fresh_rl_idx)
        self.assertIn((4, "0004_sync_and_rate_limits"), fresh_applied)

        if self.server is not None:
            db = sqlite3.connect(str(self.db_path))
            try:
                local_tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
                local_sync_idx = {row[1] for row in db.execute("PRAGMA index_list(sync_records)").fetchall()}
                local_applied = db.execute("SELECT version, name FROM schema_migrations").fetchall()
            finally:
                db.close()
            self.assertIn("rate_limit_windows", local_tables)
            self.assertIn("idx_sync_records_user_seq", local_sync_idx)
            self.assertIn((4, "0004_sync_and_rate_limits"), local_applied)

        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        server_src = (SERVER_DIR / "lingxi_server.py").read_text(encoding="utf-8")
        for label, src in (("worker.js", worker_src), ("lingxi_server.py", server_src)):
            self.assertIn("rate_limit_windows", src, f"{label} missing DB-backed rate limit table usage")
            self.assertIn("ON CONFLICT(user_id,namespace,record_key) DO UPDATE", src.replace(" ON CONFLICT(user_id, namespace, record_key) DO UPDATE", " ON CONFLICT(user_id,namespace,record_key) DO UPDATE"))
        self.assertIn("BEGIN IMMEDIATE", server_src)
        self.assertIn("excluded.lamport_ts > sync_records.lamport_ts", worker_src)
        self.assertIn("consumeRateLimit", worker_src)
        self.assertIn("consume_rate_limit", server_src)

    def test_worker_b2b_missing_service_key_returns_401(self):
        # 契约对齐：缺少 X-Service-Key / 无效 Service Key 必须是 401（不是 403/500），Python 与 Worker 一致。
        if self.server is not None:
            code, body = self.request_json("GET", "/api/v1/b2b/aggregate-profiles")
            self.assertEqual(code, 401, f"missing X-Service-Key must return 401, got {code}: {body}")
            self.assertEqual(body.get("error", {}).get("code"), "UNAUTHORIZED")
            code_bad, body_bad = self.request_json(
                "GET", "/api/v1/b2b/aggregate-profiles", headers={"X-Service-Key": "lxb_live_invalid"}
            )
            self.assertEqual(code_bad, 401, f"invalid X-Service-Key must return 401, got {code_bad}: {body_bad}")

    # ------------------------------------------------------------ P1-5 / P1-9 / P1-10 / P1-11

    def _raw_post(self, path: str, body_obj: Any, headers: Optional[Dict[str, str]] = None):
        raw = json.dumps(body_obj).encode("utf-8")
        req_headers = {"Content-Type": "application/json", "CF-Connecting-IP": self._client_ip}
        if headers:
            req_headers.update(headers)
        req = urllib.request.Request(self.base_url + path, data=raw, headers=req_headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, resp.read().decode("utf-8")
        except urllib.error.HTTPError as err:
            return err.code, err.read().decode("utf-8")

    def _local_db(self) -> sqlite3.Connection:
        db = sqlite3.connect(str(self.db_path))
        db.row_factory = sqlite3.Row
        return db

    def test_idempotency_replay_conflict_and_side_effect_dedup(self):
        reg, bearer = self._register_user_with_consent("idem", consent=True)
        user_id = reg["userID"]
        key_typing = "idem-typing-" + uuid.uuid4().hex[:16]

        # First call records the response and inserts exactly one event.
        payload = {"events": [{"eventID": "evt-" + uuid.uuid4().hex[:12], "durationSeconds": 30, "committedChars": 90, "committedWords": 30, "startedAt": int(time.time())}]}
        c1, t1 = self._raw_post("/api/v1/analytics/typing-events", payload, {**bearer, "Idempotency-Key": key_typing})
        self.assertEqual(c1, 200, t1)
        b1 = json.loads(t1)
        # Same key + identical raw body -> identical response, no duplicate row.
        c2, t2 = self._raw_post("/api/v1/analytics/typing-events", payload, {**bearer, "Idempotency-Key": key_typing})
        self.assertEqual(c2, 200, t2)
        self.assertEqual(t1, t2, "replayed idempotent response must be byte-identical")
        self.assertEqual(b1.get("ingested"), 1)
        if self.server is not None:
            db = self._local_db()
            try:
                ev_count = db.execute("SELECT COUNT(*) FROM typing_habit_events WHERE user_id = ?", (user_id,)).fetchone()[0]
                idem = db.execute(
                    "SELECT endpoint, request_hash, status FROM idempotency_keys WHERE user_id = ? AND idem_key = ?",
                    (user_id, key_typing),
                ).fetchone()
            finally:
                db.close()
            self.assertEqual(ev_count, 1, "idempotent replay must not double-insert typing events")
            self.assertEqual(idem["endpoint"], "/api/v1/analytics/typing-events")
            self.assertEqual(idem["request_hash"], hashlib.sha256(json.dumps(payload).encode("utf-8")).hexdigest())
            self.assertEqual(idem["status"], 200)

        # Same key + different body -> 409 IDEMPOTENCY_CONFLICT; side effects NOT re-executed.
        changed = {"events": [{"eventID": "evt-" + uuid.uuid4().hex[:12], "durationSeconds": 30, "committedChars": 91, "committedWords": 30}]}
        c_conf, t_conf = self._raw_post("/api/v1/analytics/typing-events", changed, {**bearer, "Idempotency-Key": key_typing})
        self.assertEqual(c_conf, 409, t_conf)
        self.assertEqual(json.loads(t_conf).get("error", {}).get("code"), "IDEMPOTENCY_CONFLICT")
        # Same key reused on a different endpoint -> 409 as well.
        c_conf2, t_conf2 = self._raw_post("/api/v1/analytics/api-usage", {"feature": "polish"}, {**bearer, "Idempotency-Key": key_typing})
        self.assertEqual(c_conf2, 409, t_conf2)
        self.assertEqual(json.loads(t_conf2).get("error", {}).get("code"), "IDEMPOTENCY_CONFLICT")
        if self.server is not None:
            db = self._local_db()
            try:
                ev_count = db.execute("SELECT COUNT(*) FROM typing_habit_events WHERE user_id = ?", (user_id,)).fetchone()[0]
            finally:
                db.close()
            self.assertEqual(ev_count, 1, "conflicting idempotency replays must not execute side effects")

        # api-usage replay
        key_usage = "idem-usage-" + uuid.uuid4().hex[:16]
        usage_payload = {"logs": [{"feature": "polish", "provider": "gemini", "inputChars": 20, "outputChars": 30}]}
        cu1, tu1 = self._raw_post("/api/v1/analytics/api-usage", usage_payload, {**bearer, "Idempotency-Key": key_usage})
        self.assertEqual(cu1, 200, tu1)
        cu2, tu2 = self._raw_post("/api/v1/analytics/api-usage", usage_payload, {**bearer, "Idempotency-Key": key_usage})
        self.assertEqual(cu2, 200, tu2)
        self.assertEqual(tu1, tu2)
        # consent replay
        key_consent = "idem-consent-" + uuid.uuid4().hex[:16]
        consent_payload = {"scope": "typing_analytics", "granted": True, "policyVersion": "2026.11-v1"}
        cc1, tc1 = self._raw_post("/api/v1/compliance/consent", consent_payload, {**bearer, "Idempotency-Key": key_consent})
        self.assertEqual(cc1, 200, tc1)
        cc2, tc2 = self._raw_post("/api/v1/compliance/consent", consent_payload, {**bearer, "Idempotency-Key": key_consent})
        self.assertEqual(cc2, 200, tc2)
        self.assertEqual(tc1, tc2)
        # api-key rotate replay returns the same rotated key without rotating again
        key_rotate = "idem-rotate-" + uuid.uuid4().hex[:16]
        cr1, tr1 = self._raw_post("/api/v1/auth/api-key/rotate", {}, {**bearer, "Idempotency-Key": key_rotate})
        self.assertEqual(cr1, 200, tr1)
        cr2, tr2 = self._raw_post("/api/v1/auth/api-key/rotate", {}, {**bearer, "Idempotency-Key": key_rotate})
        self.assertEqual(cr2, 200, tr2)
        self.assertEqual(tr1, tr2, "api-key rotate replay must return identical key without re-rotating")
        self.assertEqual(json.loads(tr1)["apiKey"], json.loads(tr2)["apiKey"])

        # Invalid key format -> 400 BAD_REQUEST
        c_bad, t_bad = self._raw_post("/api/v1/compliance/consent", consent_payload, {**bearer, "Idempotency-Key": "short"})
        self.assertEqual(c_bad, 400, t_bad)
        self.assertEqual(json.loads(t_bad).get("error", {}).get("code"), "BAD_REQUEST")
        # Old clients without the header behave as before (two real inserts).
        c_plain, _ = self._raw_post("/api/v1/analytics/typing-events", {"events": [{"durationSeconds": 5, "committedChars": 5}]}, bearer)
        self.assertEqual(c_plain, 200)

        if self.server is not None:
            db = self._local_db()
            try:
                usage_count = db.execute("SELECT COUNT(*) FROM ai_api_usage_logs WHERE user_id = ?", (user_id,)).fetchone()[0]
                consent_count = db.execute(
                    "SELECT COUNT(*) FROM consent_records WHERE user_id = ? AND id = ?",
                    (user_id, json.loads(tc1)["id"]),
                ).fetchone()[0]
            finally:
                db.close()
            self.assertEqual(usage_count, 1, "api-usage replay must not double-insert")
            self.assertEqual(consent_count, 1, "consent replay must not double-insert")

    def test_typing_event_and_api_usage_event_id_dedupe(self):
        _reg, bearer = self._register_user_with_consent("evtid", consent=True)
        event_id = "evt-" + uuid.uuid4().hex
        first = {"events": [{"eventID": event_id, "durationSeconds": 20, "committedChars": 60, "committedWords": 20}]}
        c1, b1 = self.request_json("POST", "/api/v1/analytics/typing-events", first, headers=bearer)
        self.assertEqual(c1, 200, b1)
        # Retry with the same eventID (different idempotency request, no Idempotency-Key) is ignored.
        second = {"events": [{"eventID": event_id, "durationSeconds": 20, "committedChars": 60, "committedWords": 20}]}
        c2, b2 = self.request_json("POST", "/api/v1/analytics/typing-events", second, headers=bearer)
        self.assertEqual(c2, 200, b2)
        self.assertEqual(b1["profile"].get("totalChars"), 60, "duplicate eventID must not be double counted")
        # api-usage eventID dedupe
        usage_id = "use-" + uuid.uuid4().hex
        for _ in range(2):
            cu, bu = self.request_json(
                "POST",
                "/api/v1/analytics/api-usage",
                {"logs": [{"eventID": usage_id, "feature": "polish", "provider": "gemini", "inputChars": 10, "outputChars": 20}]},
                headers=bearer,
            )
            self.assertEqual(cu, 200, bu)
        self.assertEqual(bu["profile"]["aiFeatureBreakdown"]["polish"]["calls"], 1)
        # Invalid eventID -> 400 BAD_REQUEST
        c_bad, b_bad = self.request_json(
            "POST", "/api/v1/analytics/typing-events", {"events": [{"eventID": "bad event id!"}]}, headers=bearer
        )
        self.assertEqual(c_bad, 400, b_bad)
        self.assertEqual(b_bad.get("error", {}).get("code"), "BAD_REQUEST")
        if self.server is not None:
            db = self._local_db()
            try:
                n = db.execute("SELECT COUNT(*) FROM typing_habit_events WHERE event_id = ?", (event_id,)).fetchone()[0]
                nu = db.execute("SELECT COUNT(*) FROM ai_api_usage_logs WHERE event_id = ?", (usage_id,)).fetchone()[0]
            finally:
                db.close()
            self.assertEqual(n, 1)
            self.assertEqual(nu, 1)

    def test_export_includes_devices_ai_usage_and_no_secret_hashes(self):
        reg, bearer = self._register_user_with_consent("export", consent=True)
        self.request_json(
            "POST",
            "/api/v1/analytics/typing-events",
            {"events": [{"durationSeconds": 10, "committedChars": 30, "committedWords": 10}]},
            headers=bearer,
        )
        self.request_json(
            "POST",
            "/api/v1/analytics/api-usage",
            {"feature": "polish", "provider": "gemini", "inputChars": 10, "outputChars": 20},
            headers=bearer,
        )
        self.request_json(
            "POST",
            "/api/v1/sync/push",
            {"changes": [{"namespace": "settings", "key": "main", "ciphertext": "AA==", "lamportTS": 1, "deviceID": "dev-x"}]},
            headers=bearer,
        )
        code, export = self.request_json("GET", "/api/v1/compliance/export", headers=bearer)
        self.assertEqual(code, 200, export)
        self.assertEqual(export.get("format"), "LINGXI-GDPR-PORTABLE-EXPORT")
        for key in ("account", "user", "devices", "syncVaultCiphertext", "consentAuditTrail", "aiUsageLogs", "typingHabitAggregate", "typingProfile"):
            self.assertIn(key, export, f"export missing {key}")
        self.assertIsInstance(export["devices"], list)
        self.assertGreaterEqual(len(export["syncVaultCiphertext"]), 1)
        rec = export["syncVaultCiphertext"][0]
        for field in ("namespace", "key", "record_key", "ciphertext", "lamportTS", "deviceID", "tombstone", "schemaVersion", "updatedAt"):
            self.assertIn(field, rec, f"syncRecords entry missing {field}")
        self.assertIsInstance(export["aiUsageLogs"], list)
        self.assertGreaterEqual(len(export["aiUsageLogs"]), 1)
        serialized = json.dumps(export, ensure_ascii=False)
        for secret_field in ("api_key_hash", "password_hash", "refresh_token_hash", "apiKey"):
            self.assertNotIn(f'"{secret_field}"', serialized, f"export must not include {secret_field}")

    def test_delete_account_cascade_is_complete_and_double_delete_401(self):
        reg, bearer = self._register_user_with_consent("delacct", consent=True)
        user_id = reg["userID"]
        # Create rows across tables that must be cascade-deleted.
        self.request_json("POST", "/api/v1/analytics/typing-events", {"events": []}, headers=bearer)
        self.request_json(
            "POST",
            "/api/v1/analytics/typing-events",
            {"events": [{"eventID": "del-" + uuid.uuid4().hex, "durationSeconds": 10, "committedChars": 30}]},
            headers=bearer,
        )
        self.request_json(
            "POST", "/api/v1/auth/api-key/rotate", {}, headers={**bearer, "Idempotency-Key": "idem-del-" + uuid.uuid4().hex[:16]}
        )
        if self.server is not None:
            db = self._local_db()
            try:
                db.execute(
                    "INSERT OR IGNORE INTO auth_codes (code_hash,user_id,state,code_challenge,device_id,mode,expires_at,used,created_at) VALUES (?,?,?,?,?,?,?,0,?)",
                    ("codehash-" + uuid.uuid4().hex, user_id, "s", "cc", "dev", "login", int(time.time()) + 100, int(time.time())),
                )
                db.execute(
                    "INSERT OR IGNORE INTO rate_limit_windows (bucket,window_start,count) VALUES (?,?,1)",
                    (f"analytics:typing-events:{user_id}", 1),
                )
                db.commit()
            finally:
                db.close()

        c_del, b_del = self.request_json("DELETE", "/api/v1/compliance/account", headers=bearer)
        self.assertEqual(c_del, 200, b_del)
        self.assertTrue(b_del.get("deleted") or b_del.get("ok"))
        c_again, _ = self.request_json("DELETE", "/api/v1/compliance/account", headers=bearer)
        self.assertEqual(c_again, 401, "double delete must return 401 (user gone)")
        c_me, _ = self.request_json("GET", "/api/v1/me", headers=bearer)
        self.assertEqual(c_me, 401)
        if self.server is not None:
            db = self._local_db()
            try:
                for table in ("users", "auth_sessions", "auth_codes", "passkey_credentials", "sync_records", "sync_state", "typing_habit_events", "ai_api_usage_logs", "user_typing_profiles", "consent_records", "devices", "idempotency_keys"):
                    col = "id" if table == "users" else "user_id"
                    n = db.execute(f"SELECT COUNT(*) FROM {table} WHERE {col} = ?", (user_id,)).fetchone()[0]
                    self.assertEqual(n, 0, f"delete cascade left {n} rows in {table}")
                n_rl = db.execute("SELECT COUNT(*) FROM rate_limit_windows WHERE bucket LIKE ?", (f"%:{user_id}",)).fetchone()[0]
            finally:
                db.close()
            self.assertEqual(n_rl, 0, "delete cascade must remove user's analytics rate-limit buckets")
        else:
            wsrc = WORKER_PATH.read_text(encoding="utf-8")
            self.assertIn("env.DB.batch", wsrc, "Worker account deletion must use atomic DB.batch")
            self.assertIn("idempotency_keys", wsrc)

    def test_analytics_client_timestamps_are_clamped_to_past_window(self):
        _reg, bearer = self._register_user_with_consent("clamp", consent=True)
        now = int(time.time())
        future = now + 10 * 86400
        ancient = now - 30 * 86400
        code, body = self.request_json(
            "POST",
            "/api/v1/analytics/typing-events",
            {
                "events": [
                    {"startedAt": future, "durationSeconds": 10, "committedChars": 30, "eventID": "clamp-future-" + uuid.uuid4().hex[:8]},
                    {"startedAt": ancient, "durationSeconds": 10, "committedChars": 15, "eventID": "clamp-old-" + uuid.uuid4().hex[:8]},
                ]
            },
            headers=bearer,
        )
        self.assertEqual(code, 200, body)
        self.request_json(
            "POST",
            "/api/v1/analytics/api-usage",
            {"feature": "polish", "createdAt": future, "eventID": "clamp-use-" + uuid.uuid4().hex[:8]},
            headers=bearer,
        )
        if self.server is not None:
            db = self._local_db()
            try:
                rows = db.execute(
                    "SELECT started_at, created_at FROM typing_habit_events WHERE user_id = ? ORDER BY started_at DESC",
                    (_reg["userID"],),
                ).fetchall()
                usage_row = db.execute(
                    "SELECT created_at FROM ai_api_usage_logs WHERE user_id = ? ORDER BY id DESC LIMIT 1",
                    (_reg["userID"],),
                ).fetchone()
            finally:
                db.close()
            self.assertGreaterEqual(len(rows), 2)
            after = int(time.time())
            self.assertLessEqual(rows[0]["started_at"], after, "future startedAt must be clamped to server now")
            self.assertGreaterEqual(rows[1]["started_at"], now - 7 * 86400 - 5, "old startedAt must be clamped to now-7d")
            self.assertLessEqual(rows[1]["started_at"], now - 7 * 86400 + 5)
            for row in rows:
                self.assertLessEqual(row["created_at"], after, "created_at must be server now")
                self.assertGreaterEqual(row["created_at"], now - 5)
            self.assertLessEqual(usage_row["created_at"], after, "future createdAt must be clamped to server now")

    def test_l3_partial_headers_and_missing_signing_key_rejected(self):
        if self.server is None:
            self.skipTest("L3 test exercises the Python reference server")
        _reg, bearer = self._register_user_with_consent("l3", consent=True)
        # Partial L3 headers -> 401 INVALID_SIGNATURE_OR_REPLAY
        c_partial, b_partial = self.request_json(
            "POST",
            "/api/v1/analytics/lexicon-habits",
            {"words": []},
            headers={**bearer, "X-Lingxi-Timestamp": str(int(time.time()))},
        )
        self.assertEqual(c_partial, 401, b_partial)
        self.assertEqual(b_partial.get("error", {}).get("code"), "INVALID_SIGNATURE_OR_REPLAY")
        # All three headers but no X-API-Key and no LINGXI_L3_SIGNING_SECRET -> must NOT fall back to jwt_secret -> 401
        ts = str(int(time.time()))
        nonce = "nonce-" + uuid.uuid4().hex
        c_nokey, b_nokey = self.request_json(
            "POST",
            "/api/v1/analytics/lexicon-habits",
            {"words": []},
            headers={**bearer, "X-Lingxi-Timestamp": ts, "X-Lingxi-Nonce": nonce, "X-Lingxi-Signature": "00" * 32},
        )
        self.assertEqual(c_nokey, 401, b_nokey)
        self.assertEqual(b_nokey.get("error", {}).get("code"), "INVALID_SIGNATURE_OR_REPLAY")
        # Old jwt_secret as HMAC key must also be rejected
        body = json.dumps({"words": []}).encode("utf-8")
        db = self.server.RequestHandlerClass.db
        sig_jwt = __import__("hmac").new(db.jwt_secret.encode("utf-8"), body + f"|{ts}|{nonce}".encode("utf-8"), hashlib.sha256).hexdigest()
        c_jwt, b_jwt = self.request_json(
            "POST",
            "/api/v1/analytics/lexicon-habits",
            {"words": []},
            headers={**bearer, "X-Lingxi-Timestamp": ts, "X-Lingxi-Nonce": nonce + "b", "X-Lingxi-Signature": sig_jwt},
        )
        self.assertEqual(c_jwt, 401, b_jwt)

    def test_backup_drill_reports_checksum_schema_and_counts(self):
        self._require_local_server()
        with tempfile.TemporaryDirectory() as snap_dir:
            snap_path = Path(snap_dir) / "lingxi_snapshot_test.sqlite3"
            report = lingxi_server.run_backup_and_restore_drill(self.db_path, snapshot_out=snap_path)
            self.assertTrue(snap_path.exists())
            snap_sha = hashlib.sha256(snap_path.read_bytes()).hexdigest()
        self.assertEqual(report["status"], "verified")
        self.assertEqual(report["integrityCheck"], "ok")
        self.assertEqual(report["foreignKeyCheck"], "ok")
        self.assertTrue(report["schemaMatch"])
        self.assertTrue(report["countsMatch"])
        self.assertRegex(report["snapshotSha256"], r"^[0-9a-f]{64}$")
        self.assertEqual(report["snapshotSha256"], snap_sha)
        self.assertIsInstance(report["tables"], list)
        self.assertGreaterEqual(report["restoredTables"], 16)

    def test_migration_0006_idempotency_and_event_ids(self):
        migration_dir = ROOT / "CloudflareWorker" / "migrations"
        migration_path = migration_dir / "0006_idempotency_and_event_ids.sql"
        self.assertTrue(migration_path.exists(), "CloudflareWorker/migrations/0006_idempotency_and_event_ids.sql must exist")
        conn = sqlite3.connect(":memory:")
        try:
            for path in sorted(migration_dir.glob("*.sql")) + sorted((ROOT / "CloudflareWorker" / "migrations_post_deploy").glob("*.sql")):
                conn.executescript(path.read_text(encoding="utf-8"))
            # Re-running 0006 must be safe (idempotent-ish; ALTER errors ignored like other migrations).
            try:
                conn.executescript(migration_path.read_text(encoding="utf-8"))
            except sqlite3.OperationalError:
                pass
            applied = conn.execute("SELECT version, name FROM schema_migrations").fetchall()
            idem_cols = [row[1] for row in conn.execute("PRAGMA table_info(idempotency_keys)").fetchall()]
            idem_pk = [row[1] for row in conn.execute("PRAGMA table_info(idempotency_keys)").fetchall() if row[5]]
            ev_cols = {row[1] for row in conn.execute("PRAGMA table_info(typing_habit_events)").fetchall()}
            usage_cols = {row[1] for row in conn.execute("PRAGMA table_info(ai_api_usage_logs)").fetchall()}
            ev_indexes = {row[1] for row in conn.execute("PRAGMA index_list(typing_habit_events)").fetchall()}
            usage_indexes = {row[1] for row in conn.execute("PRAGMA index_list(ai_api_usage_logs)").fetchall()}
            conn.execute("INSERT INTO typing_habit_events (user_id,device_id,started_at,duration_seconds,committed_chars,committed_words,created_at,event_id) VALUES ('u','d',1,1,1,1,1,'e1')")
            conn.execute("INSERT OR IGNORE INTO typing_habit_events (user_id,device_id,started_at,duration_seconds,committed_chars,committed_words,created_at,event_id) VALUES ('u','d',1,1,1,1,1,'e1')")
            conn.execute("INSERT OR IGNORE INTO typing_habit_events (user_id,device_id,started_at,duration_seconds,committed_chars,committed_words,created_at,event_id) VALUES ('u','d',1,1,1,1,1,NULL)")
            conn.execute("INSERT OR IGNORE INTO typing_habit_events (user_id,device_id,started_at,duration_seconds,committed_chars,committed_words,created_at,event_id) VALUES ('u','d',1,1,1,1,1,NULL)")
            dedup_count = conn.execute("SELECT COUNT(*) FROM typing_habit_events").fetchone()[0]
        finally:
            conn.close()
        self.assertIn((6, "0006_idempotency_and_event_ids"), applied)
        self.assertEqual(
            idem_cols,
            ["user_id", "idem_key", "endpoint", "request_hash", "status", "body", "created_at"],
        )
        self.assertEqual(idem_pk, ["user_id", "idem_key"])
        self.assertIn("event_id", ev_cols)
        self.assertIn("event_id", usage_cols)
        self.assertIn("idx_typing_events_user_event", ev_indexes)
        self.assertIn("idx_ai_usage_user_event", usage_indexes)
        self.assertEqual(dedup_count, 3, "unique (user_id,event_id) dedupes non-null ids; NULL ids are unaffected")

        fresh = sqlite3.connect(":memory:")
        try:
            fresh.executescript((SERVER_DIR / "schema.sql").read_text(encoding="utf-8"))
            fresh_applied = fresh.execute("SELECT version, name FROM schema_migrations").fetchall()
            fresh_tables = {row[0] for row in fresh.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
        finally:
            fresh.close()
        self.assertIn("idempotency_keys", fresh_tables)
        self.assertIn((6, "0006_idempotency_and_event_ids"), fresh_applied)
        # Python _init_schema must also create migration 0006 structures on a fresh DB.
        self._require_local_server()
        db = self._local_db()
        try:
            local_applied = [tuple(r) for r in db.execute("SELECT version, name FROM schema_migrations").fetchall()]
            local_tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
        finally:
            db.close()
        self.assertIn("idempotency_keys", local_tables)
        self.assertIn((6, "0006_idempotency_and_event_ids"), local_applied)
        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        server_src = (SERVER_DIR / "lingxi_server.py").read_text(encoding="utf-8")
        for label, src in (("worker.js", worker_src), ("lingxi_server.py", server_src)):
            self.assertIn("idempotency_keys", src, f"{label} missing idempotency_keys usage")
            self.assertIn("IDEMPOTENCY_CONFLICT", src, f"{label} missing IDEMPOTENCY_CONFLICT")
            self.assertIn("Idempotency-Key", src, f"{label} missing Idempotency-Key header handling")
            self.assertIn("event_id", src, f"{label} missing event_id dedupe column usage")
        for label, src in (("worker.js", worker_src), ("lingxi_server.py", server_src)):
            self.assertIn("Idempotency-Key", src, f"{label} CORS/header list must include Idempotency-Key")

    def test_demo_seed_uses_random_password_not_fixed_literal(self):
        worker_src = WORKER_PATH.read_text(encoding="utf-8")
        server_src = (SERVER_DIR / "lingxi_server.py").read_text(encoding="utf-8")
        for label, src in (("worker.js", worker_src), ("lingxi_server.py", server_src)):
            for literal in ("lingxi2026", "lingxi-demo-2026"):
                self.assertNotIn(literal, src, f"{label} must not contain fixed seed-demo password {literal}")
            self.assertIn("demoPassword", src, f"{label} must return the generated demo password once")
        if self.server is not None:
            os.environ["LINGXI_ADMIN_TOKEN"] = "seed-admin-token"
            admin = {"X-Admin-Token": "seed-admin-token"}
            c1, r1 = self.request_json("POST", "/api/v1/dashboard/seed-demo", {}, headers=admin)
            self.assertEqual(c1, 200, r1)
            p1 = r1.get("demoPassword", "")
            self.assertTrue(p1 and len(p1) >= 16, f"seed-demo must return random demoPassword: {r1}")
            c2, r2 = self.request_json("POST", "/api/v1/dashboard/seed-demo", {}, headers=admin)
            self.assertEqual(c2, 200, r2)
            self.assertNotEqual(r1.get("demoPassword"), r2.get("demoPassword"), "each seed call must generate a fresh password")
            c_login, login_res = self.request_json(
                "POST", "/api/v1/auth/login", {"account": "architect@lingxi.im", "password": r2["demoPassword"]}
            )
            self.assertEqual(c_login, 200, login_res)
            c_old, _ = self.request_json(
                "POST", "/api/v1/auth/login", {"account": "architect@lingxi.im", "password": "lingxi-demo-2026"}
            )
            self.assertEqual(c_old, 401, "old fixed demo password must no longer work")

    def test_b2b_aggregate_does_not_delete_audit_rows(self):
        if self.server is not None:
            os.environ["LINGXI_ADMIN_TOKEN"] = "audit-admin-token"
            admin = {"X-Admin-Token": "audit-admin-token"}
            c_cli, cli = self.request_json("POST", "/api/v1/b2b/clients", {"org": "AuditOrg", "rateLimit": 50}, headers=admin)
            self.assertEqual(c_cli, 201, cli)
            client_id = cli.get("clientID") or cli.get("id")
            db = self._local_db()
            try:
                old_ts = int(time.time()) - 400 * 86400
                db.execute(
                    "INSERT INTO b2b_audit_logs (client_id,org,endpoint,target_user_id,scope_used,ip,status_code,created_at) VALUES (?,?,?,?,?,?,?,?)",
                    (client_id, "AuditOrg", "/api/v1/b2b/aggregate-profiles", "aggregate", "aggregate:read", "127.0.0.1", 200, old_ts),
                )
                db.commit()
            finally:
                db.close()
            c_agg, agg = self.request_json("GET", "/api/v1/b2b/aggregate-profiles", headers={"X-Service-Key": cli["serviceKey"]})
            self.assertEqual(c_agg, 200, agg)
            db = self._local_db()
            try:
                old_rows = db.execute(
                    "SELECT COUNT(*) FROM b2b_audit_logs WHERE client_id = ? AND created_at = ?", (client_id, old_ts)
                ).fetchone()[0]
            finally:
                db.close()
            self.assertEqual(old_rows, 1, "aggregate read path must not delete historical audit rows")
            # Explicit cleanup entrypoint prunes rows older than 180 days.
            purged = self.server.RequestHandlerClass.db.purge_expired_b2b_audit_logs()
            self.assertGreaterEqual(purged, 1)
            db = self._local_db()
            try:
                remaining = db.execute(
                    "SELECT COUNT(*) FROM b2b_audit_logs WHERE client_id = ? AND created_at = ?", (client_id, old_ts)
                ).fetchone()[0]
            finally:
                db.close()
            self.assertEqual(remaining, 0)
        else:
            wsrc = WORKER_PATH.read_text(encoding="utf-8")
            agg_pos = wsrc.find('path === "/api/v1/b2b/aggregate-profiles"')
            agg_block = wsrc[agg_pos:agg_pos + 3500]
            self.assertNotIn("DELETE FROM b2b_audit_logs", agg_block, "Worker aggregate must not delete audit rows")
            self.assertIn("purgeExpiredB2bAuditLogs", wsrc)


if __name__ == "__main__":
    unittest.main()
