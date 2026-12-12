#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""本地端到端契约测试：模拟 5.1.4 App 对本地 Worker（wrangler dev --local）的行为。

覆盖关键场景（预发/生产上线前的验收）：
  1. /api/v1/health 返回 200，且不泄露任何计数，携带 build commit。
  2. 注册 / 登录 成功，拿到 accessToken（新密钥签发）与 refreshToken（服务端不透明记录）。
  3. sync/push → sync/pull 数据往返正常。
  4. 用**旧/泄露密钥**（默认公开兜底 "lingxi-cf-signing-key"）伪造的 access token 请求 → 期望 401，
     证明轮换 JWT_SECRET 后旧的/伪造的 token 全部失效。
  5. 用库里的 refreshToken 换新 token（模拟 App 的 401→refresh）→ 用新 token 重试原请求 → 200，
     证明轮换后用户**无需重新登录**。
  6. /api/v1/dashboard/overview 无凭证 → 401/403/503（fail-closed，不能 200）；带错令牌 → 401。
  7. overview（若配置了 ADMIN_TOKEN）返回最小化：不含明文 email、完整 userID、consentLogs 明细。

用法：
    # 先起本地服务（见 DEPLOY_CHECKLIST）：
    #   cd CloudflareWorker && npx wrangler dev --local --port 8787 \
    #     --var JWT_SECRET:<256bit随机值> --var ADMIN_TOKEN:<管理令牌> --var GIT_SHA:testsha
    python Tools/e2e_backend_local.py --base-url http://127.0.0.1:8787

    # 可选：覆盖旧密钥与管理令牌
    python Tools/e2e_backend_local.py --base-url http://127.0.0.1:8787 --old-key "lingxi-cf-signing-key"
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import sys
import time
import urllib.error
import urllib.request

SENSITIVE_HEALTH_KEYS = {
    "users", "optedInUsers", "syncRecords", "activeDevices",
    "habitEvents", "aiApiLogs", "b2bClients", "b2bBillableUnits",
}


def b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def request_json(method: str, url: str, payload=None, headers=None, timeout: float = 20.0):
    req_headers = {"Content-Type": "application/json", "User-Agent": "lingxi-e2e/1.0"}
    if headers:
        req_headers.update(headers)
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(url, data=data, headers=req_headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8", errors="replace"))
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8", errors="replace")
        try:
            return err.code, json.loads(raw)
        except Exception:
            return err.code, {"_raw": raw[:200]}


def forge_access_token(user_id: str, secret: str) -> str:
    """用给定密钥仿造后端 lxt.<payload>.<hmac> 格式的 access token。"""
    payload = {"sub": user_id, "dev": "ios-default", "iat": int(time.time()), "exp": int(time.time()) + 86400}
    body = b64u(json.dumps(payload, separators=(",", ":")).encode("utf-8"))
    sig = b64u(hmac.new(secret.encode("utf-8"), body.encode("utf-8"), hashlib.sha256).digest())
    return f"lxt.{body}.{sig}"


class Checker:
    def __init__(self) -> None:
        self.failures: list[str] = []
        self.count = 0

    def check(self, label: str, ok: bool, detail: str = "") -> None:
        self.count += 1
        if ok:
            print(f"  PASS  {label}")
        else:
            print(f"  FAIL  {label}  {detail}")
            self.failures.append(label)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", default="http://127.0.0.1:8787")
    parser.add_argument("--old-key", default="lingxi-cf-signing-key", help="旧/泄露密钥，用于伪造 token")
    parser.add_argument("--admin-token", default="", help="本地 ADMIN_TOKEN（可选，验证最小化）")
    args = parser.parse_args()
    base = args.base_url.rstrip("/")
    c = Checker()

    print(f"== e2e against {base} ==")

    # 1. health
    code, health = request_json("GET", base + "/api/v1/health")
    c.check("health 200", code == 200, f"got {code}")
    c.check("health 无计数泄露", not (SENSITIVE_HEALTH_KEYS & set(health.keys())), str(list(health.keys())))
    c.check("health 带 commit", "commit" in health, str(health))

    # 2. register / login
    email = f"e2e-{int(time.time() * 1000)}@lingxi.local"
    code, reg = request_json("POST", base + "/api/v1/auth/register",
                             {"email": email, "username": "e2e_user", "password": "password123", "deviceID": "e2e-device"})
    c.check("register 201", code == 201, f"got {code} {reg}")
    user_id = reg.get("userID")
    access_token = reg.get("accessToken")
    refresh_token = reg.get("refreshToken")
    c.check("register 返回 accessToken/refreshToken", bool(access_token and refresh_token), str(reg)[:120])

    code, login = request_json("POST", base + "/api/v1/auth/login",
                               {"account": email, "password": "password123", "deviceID": "e2e-device"})
    c.check("login 200", code == 200, f"got {code} {login}")

    auth = {"Authorization": f"Bearer {access_token}"}

    # 3. sync push / pull
    code, push = request_json("POST", base + "/api/v1/sync/push",
                              {"changes": [{"namespace": "settings", "key": "e2e_k", "ciphertext": "AA==",
                                             "lamportTS": 1, "deviceID": "e2e-device", "schemaVersion": 1}]},
                              headers=auth)
    c.check("sync/push 200", code == 200, f"got {code} {push}")
    code, pull = request_json("GET", base + "/api/v1/sync/pull?namespace=settings&since=0&limit=100", headers=auth)
    c.check("sync/pull 200", code == 200, f"got {code} {pull}")

    # 4. 旧/泄露密钥伪造的 token 必须被拒
    forged = forge_access_token(user_id or "someone", args.old_key)
    code, body = request_json("GET", base + "/api/v1/sync/pull?namespace=settings&since=0",
                              headers={"Authorization": f"Bearer {forged}"})
    c.check("旧密钥伪造 token 被拒(401)", code == 401, f"got {code} {body}")

    # 5. refresh → 新 token 重试成功（用户无需重登）
    code, refreshed = request_json("POST", base + "/api/v1/auth/refresh", {"refreshToken": refresh_token})
    c.check("refresh 200", code == 200, f"got {code} {refreshed}")
    new_token = refreshed.get("accessToken")
    c.check("refresh 返回新 accessToken", bool(new_token), str(refreshed)[:120])
    if new_token:
        code, retry = request_json("GET", base + "/api/v1/sync/pull?namespace=settings&since=0&limit=100",
                                   headers={"Authorization": f"Bearer {new_token}"})
        c.check("新 token 重试 sync/pull 200", code == 200, f"got {code} {retry}")

    # 6. overview fail-closed
    code, body = request_json("GET", base + "/api/v1/dashboard/overview")
    c.check("overview 无凭证 fail-closed(非200)", code in (401, 403, 503), f"got {code} {body}")
    if args.admin_token:
        code, body = request_json("GET", base + "/api/v1/dashboard/overview",
                                  headers={"X-Admin-Token": "definitely-wrong"})
        c.check("overview 错令牌 401", code == 401, f"got {code} {body}")
        code, ov = request_json("GET", base + "/api/v1/dashboard/overview",
                                headers={"X-Admin-Token": args.admin_token})
        c.check("overview 正确令牌 200", code == 200, f"got {code} {str(ov)[:120]}")
        if code == 200:
            blob = json.dumps(ov, ensure_ascii=False)
            c.check("overview 不含 consentLogs 明细", "consentLogs" not in ov, str(list(ov.keys())))
            c.check("overview 含 consentSummary", "consentSummary" in ov, str(list(ov.keys())))
            # 最小化：profiles 的 email 应被掩码，userID 应被截断
            leaked = [p for p in (ov.get("profiles") or []) if "@" in (p.get("email") or "") and "***" not in (p.get("email") or "")]
            c.check("overview profiles email 已掩码", not leaked, str(leaked)[:120])

    print()
    if c.failures:
        print(f"FAIL: {len(c.failures)}/{c.count} checks failed")
        for f in c.failures:
            print(f"  - {f}")
        return 1
    print(f"PASS: {c.count}/{c.count} checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
