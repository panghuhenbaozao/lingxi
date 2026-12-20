#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
灵犀输入法 (Lingxi IME) 云端全栈后端服务 v4.0
(Auth + E2EE LWW 云同步 + 跨屏剪贴板 SSE 秒传 + 实时打字习惯画像 + B 端企业 API + GDPR/个保法合规 + 可视化 Web 控制台)

完整落地产品架构说明书 1~8 部分：
- 第一/三部分：版本向量 + 寄存器级 LWW ((lamport_ts, device_id) 全序决胜) + sync_state 每设备水位
- 第二部分：6 位匹配码免登录跨设备剪贴板秒传 (REST + SSE 实时推流) + M4 词库社区 TSV 仓库 + Web 控制台看板
- 第四部分：五层纵深安全 (L1 敏感剪贴板过滤 / L2 E2EE 盐与密钥轮换 / L3 HMAC-SHA256 5分钟防重放签名 / L4 三维限流 + 跨租户 403 隔离 + B端 180天审计)
- 第五/六部分：users, devices, sync_records, sync_state, consent_records, typing_habit_events, user_typing_profiles, api_clients, b2b_audit_logs, clipboard_relays_v2 (LXRL2 密文) + GDPR 数据导出与级联注销
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import socket
import sqlite3
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple


class ConsentRequiredError(Exception):
    """Raised when a user has not explicitly opted into typing analytics."""


class UnauthorizedServiceKeyError(Exception):
    """Raised when a B2B X-Service-Key is missing or invalid (401, parity with Worker)."""


class PayloadTooLargeError(ValueError):
    """Raised when the HTTP request body exceeds the configured byte cap."""


class InvalidJSONBodyError(ValueError):
    """Raised when a JSON request body cannot be decoded or parsed."""


class InvalidAppleTokenError(PermissionError):
    """Raised when Sign in with Apple identityToken fails verification."""


class AppleClientIDNotConfiguredError(PermissionError):
    """Raised when LINGXI_APPLE_CLIENT_ID is missing so Apple aud validation cannot run."""


class StepUpRequiredError(PermissionError):
    """Raised when a sensitive action (password change) fails current-password verification."""


class InvalidChallengeError(PermissionError):
    """Raised when a one-time hardware sign-in challenge is invalid, expired or replayed."""


class AuthCodeInvalidError(PermissionError):
    """Raised when a one-time passkey authorization code exchange fails."""


class InvalidWebAuthnAssertionError(PermissionError):
    """Raised when WebAuthn assertion checks fail."""


class ExpiredChallengeError(ValueError):
    """Raised when a WebAuthn challenge is missing, expired, wrong mode or already consumed."""


class ChallengeMismatchError(PermissionError):
    """Raised when WebAuthn clientData challenge does not match the stored challenge."""


class WeakPasswordError(ValueError):
    """Raised when a new password fails the minimum length policy."""


class ConflictError(Exception):
    """Raised on resource conflict such as duplicate credential registration."""


class AmbiguousAccountError(Exception):
    """Raised when a non-unique username matches multiple accounts during login."""


class BatchTooLargeError(ValueError):
    """Raised when a batch array exceeds the endpoint maximum."""


class BadRequestError(ValueError):
    """Raised when a request payload fails validation and maps to 400 BAD_REQUEST."""

    def __init__(self, message: str, extra_fields: Optional[Dict[str, Any]] = None) -> None:
        super().__init__(message)
        self.extra_fields = extra_fields or {}


class RateLimitedError(Exception):
    """Raised when a DB-backed rate limit is exceeded; maps to 429 RATE_LIMITED + Retry-After."""

    def __init__(self, message: str, retry_after: int = 60) -> None:
        super().__init__(message)
        self.retry_after = max(1, int(retry_after))


SERVER_DIR = Path(__file__).resolve().parent
SCHEMA_PATH = SERVER_DIR / "schema.sql"
DASHBOARD_HTML_PATH = SERVER_DIR / "dashboard.html"
DEFAULT_DB_PATH = SERVER_DIR / "lingxi_cloud.sqlite3"

SERVER_VERSION = "5.3.0"
PBKDF2_ITERATIONS = 100_000
ACCESS_TOKEN_TTL_SECONDS = 3600 * 24
REFRESH_TOKEN_TTL_SECONDS = 3600 * 24 * 30
AUTH_CODE_TTL_SECONDS = 120
DEVICE_CHALLENGE_TTL_SECONDS = 120
DEVICE_TIMESTAMP_WINDOW_SECONDS = 300
PASSKEY_STATE_RE = re.compile(r"^[A-Za-z0-9_-]{32,64}$")
PASSKEY_CODE_CHALLENGE_RE = re.compile(r"^[A-Za-z0-9_-]{43}$")
AUTH_DEVICE_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
AUTH_CODE_RE = re.compile(r"^[A-Za-z0-9_-]{43}$")
CODE_VERIFIER_RE = re.compile(r"^[A-Za-z0-9._~-]{43,128}$")
HARDWARE_ID_RE = re.compile(r"^[0-9a-f]{32}$")
REPLAY_WINDOW_SECONDS = 300  # L3: 5 分钟防重放时间窗
MAX_REQUEST_BODY_BYTES = 4 * 1024 * 1024
MAX_AUTH_BODY_BYTES = 256 * 1024
MAX_SYNC_PUSH_CHANGES = 200
MAX_SYNC_NAMESPACE_CHARS = 64
MAX_SYNC_KEY_CHARS = 256
MAX_SYNC_DEVICE_ID_CHARS = 128
MAX_SYNC_CIPHERTEXT_CHARS = 2 * 1024 * 1024
MAX_SYNC_LAMPORT_TS = (1 << 53) - 1
MAX_SYNC_SCHEMA_VERSION = 2147483647
MAX_TYPING_EVENTS_BATCH = 100
MAX_API_USAGE_BATCH = 100
MAX_LEXICON_HABITS_WORDS = 200
MAX_LEXICON_HABITS_WORD_CHARS = 64
MAX_LEXICON_HABITS_DOMAIN_KEYS = 50
ANALYTICS_RATE_WINDOW_SECONDS = 3600
B2B_RATE_WINDOW_SECONDS = 60
RATE_LIMIT_MAX_WINDOW_SECONDS = 3600
# P1-5: idempotency keys for authenticated mutating POST routes.
IDEMPOTENCY_KEY_RE = re.compile(r"^[A-Za-z0-9_-]{16,64}$")
IDEMPOTENCY_TTL_SECONDS = 24 * 3600
IDEMPOTENT_POST_PATHS = frozenset(
    {
        "/api/v1/analytics/typing-events",
        "/api/v1/analytics/api-usage",
        "/api/v1/analytics/lexicon-habits",
        "/api/v1/compliance/consent",
        "/api/v1/auth/api-key/rotate",
        "/api/v1/auth/password/change",
    }
)
EVENT_ID_RE = re.compile(r"^[A-Za-z0-9._:-]{1,64}$")
ANALYTICS_CLIENT_TS_WINDOW_SECONDS = 7 * 86400
B2B_AUDIT_RETENTION_SECONDS = 180 * 86400
REQUEST_ID_PATTERN = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
_RSA_SHA256_DIGESTINFO_PREFIX = bytes.fromhex("3031300d060960864801650304020105000420")
_APPLE_JWKS_LOCK = threading.Lock()
_APPLE_JWKS_CACHE: Tuple[float, List[Dict[str, Any]]] = (0.0, [])


def detect_lan_ip() -> str:
    """自动探测当前主机的局域网 IPv4 地址（仅通过 UDP 路由表探测，不发送外网流量）。"""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        ip = sock.getsockname()[0]
        if ip and not ip.startswith("127."):
            return ip
    except OSError:
        pass
    finally:
        sock.close()
    try:
        hostname_ip = socket.gethostbyname(socket.gethostname())
        if hostname_ip and not hostname_ip.startswith("127."):
            return hostname_ip
    except OSError:
        pass
    return "127.0.0.1"


# =============================================================================
# M4 开源词库社区内置 TSV 词包仓库（兼容 WowType custom.tsv / user.tsv 格式）
# =============================================================================
COMMUNITY_LEXICON_PACKS: List[Dict[str, Any]] = [
    {
        "id": "tech_dev",
        "name": "科技与程序员高频词包",
        "category": "科技研发",
        "author": "Lingxi Open Community",
        "version": "1.4.0",
        "description": "涵盖大模型、云原生、微服务、iOS/Swift、Python 研发高频术语与快捷短语",
        "tsv": (
            "# 编码\t词条\n"
            "llm\t大语言模型\n"
            "rag\t检索增强生成\n"
            "e2ee\t端到端加密\n"
            "lww\t最后写入胜出\n"
            "k8s\tKubernetes集群\n"
            "cicd\t持续集成与持续交付\n"
            "api\t应用程序接口\n"
            "jwt\tJSON访问令牌\n"
        ),
    },
    {
        "id": "biz_office",
        "name": "现代商务与职场高效沟通包",
        "category": "商务职场",
        "author": "Lingxi Open Community",
        "version": "1.2.0",
        "description": "高频职场邮件、排期对齐、会议纪要与高情商商务礼貌用语",
        "tsv": (
            "# 编码\t词条\n"
            "sd\t收到，我马上处理并同步进展。\n"
            "hy\t正在会议中，稍后第一时间回复您。\n"
            "pq\t烦请确认一下本周的开发排期与交付节点。\n"
            "fp\t项目阶段性复盘与指标对齐\n"
            "ht\t合同法务审批流程\n"
        ),
    },
    {
        "id": "acg_hotwords",
        "name": "流行热词与冲浪新词包",
        "category": "日常社交",
        "author": "WowType & Rime Ice Sync",
        "version": "2.1.0",
        "description": "同步雾凇拼音与社交平台年度高频流行词、情绪表达短语",
        "tsv": (
            "# 编码\t词条\n"
            "hsh\t黑神话\n"
            "yyds\t永远的神\n"
            "my\t摸鱼划水\n"
            "qxz\t情绪价值\n"
            "zbr\t嘴替本替\n"
        ),
    },
    {
        "id": "medical_bio",
        "name": "医学与生命科学专业术语包",
        "category": "学术专业",
        "author": "Lingxi BioMed Group",
        "version": "1.1.0",
        "description": "临床医学、基因组学、蛋白质结构与药理学高频专业词汇",
        "tsv": (
            "# 编码\t词条\n"
            "pcr\t聚合酶链式反应\n"
            "mrna\t信使核糖核酸\n"
            "ct\t计算机断层扫描\n"
            "lcms\t液相色谱质谱联用\n"
        ),
    },
]


def _b64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _b64url_decode(text: str) -> bytes:
    pad = "=" * ((4 - len(text) % 4) % 4)
    return base64.urlsafe_b64decode((text + pad).encode("ascii"))


def _sha256_hex(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def clamp_rate_limit(value: Any, fallback: int = 120) -> int:
    """Clamp a B2B per-minute rate limit into 1..1000, falling back for missing/invalid input (Worker parity)."""
    if value is None or value == "" or isinstance(value, bool):
        return fallback
    try:
        num = float(value)
    except (TypeError, ValueError):
        return fallback
    if num != num or num in (float("inf"), float("-inf")):
        return fallback
    return min(1000, max(1, int(num)))


def _is_js_integer(value: Any) -> bool:
    """True when JSON value would satisfy JS Number.isInteger (accepts int and integral float, rejects bool/NaN)."""
    if isinstance(value, bool):
        return False
    if isinstance(value, int):
        return True
    if isinstance(value, float):
        return value == value and value not in (float("inf"), float("-inf")) and value.is_integer()
    return False


def normalize_sync_change(item: Any, default_device_id: str) -> Tuple[Optional[Dict[str, Any]], List[Dict[str, str]]]:
    """Validate one sync push change exactly like the Cloudflare Worker (P1-1).

    Returns (normalized_change, rejected_fields). Does not enforce an LXE prefix so legacy LXE1 records
    and existing fixtures such as "AA==" remain acceptable; ciphertext must be a string.
    """
    rejected: List[Dict[str, str]] = []

    def reject(field: str, reason: str) -> None:
        rejected.append({"field": field, "reason": reason})

    if not isinstance(item, dict):
        reject("change", "must be an object")
        return None, rejected
    raw_ns = item.get("namespace")
    ns = raw_ns.strip() if isinstance(raw_ns, str) else ""
    if not ns:
        reject("namespace", "must be a non-empty string")
    elif len(ns) > MAX_SYNC_NAMESPACE_CHARS:
        reject("namespace", f"must be at most {MAX_SYNC_NAMESPACE_CHARS} characters")

    raw_key = item.get("key")
    key = raw_key.strip() if isinstance(raw_key, str) else ""
    if not key:
        reject("key", "must be a non-empty string")
    elif len(key) > MAX_SYNC_KEY_CHARS:
        reject("key", f"must be at most {MAX_SYNC_KEY_CHARS} characters")

    ct = item.get("ciphertext")
    if not isinstance(ct, str):
        reject("ciphertext", "must be a string")
    elif len(ct) > MAX_SYNC_CIPHERTEXT_CHARS:
        reject("ciphertext", f"must be at most {MAX_SYNC_CIPHERTEXT_CHARS} characters")

    raw_lt = item.get("lamportTS")
    if not _is_js_integer(raw_lt) or raw_lt < 0 or raw_lt > MAX_SYNC_LAMPORT_TS:
        reject("lamportTS", "must be a non-negative integer")

    raw_sv = item.get("schemaVersion", 1)
    if raw_sv is None:
        raw_sv = 1
    if not _is_js_integer(raw_sv) or raw_sv < 1 or raw_sv > MAX_SYNC_SCHEMA_VERSION:
        reject("schemaVersion", "must be a positive integer")

    raw_dev = item.get("deviceID")
    if raw_dev is None or raw_dev == "":
        dev = default_device_id
    elif not isinstance(raw_dev, str):
        reject("deviceID", "must be a string")
        dev = default_device_id
    else:
        dev = raw_dev.strip() or default_device_id
        if len(dev) > MAX_SYNC_DEVICE_ID_CHARS:
            reject("deviceID", f"must be at most {MAX_SYNC_DEVICE_ID_CHARS} characters")

    raw_nonce = item.get("nonce")
    nonce = raw_nonce[:256] if isinstance(raw_nonce, str) else ""

    if rejected:
        return None, rejected
    return {
        "namespace": ns,
        "key": key,
        "ciphertext": ct,
        "nonce": nonce,
        "lamport_ts": int(raw_lt),
        "device_id": dev,
        "tombstone": 1 if item.get("tombstone") else 0,
        "schema_version": int(raw_sv),
    }, rejected


def normalize_sync_changes(changes: Any, default_device_id: str) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    """Validate every change in a push batch; invalid entries are reported with their batch index."""
    if not isinstance(changes, list):
        raise BadRequestError("changes 必须为数组")
    if len(changes) > MAX_SYNC_PUSH_CHANGES:
        raise BatchTooLargeError(f"单次同步变更条数不能超过 {MAX_SYNC_PUSH_CHANGES} 条")
    normalized: List[Dict[str, Any]] = []
    invalid: List[Dict[str, Any]] = []
    for index, item in enumerate(changes):
        value, rejected = normalize_sync_change(item, default_device_id)
        if rejected:
            invalid.append({"index": index, "fields": rejected})
        else:
            assert value is not None
            normalized.append(value)
    if invalid:
        raise BadRequestError("同步变更条目无效", {"rejected": invalid})
    return normalized, invalid


def validate_lexicon_habits_payload(payload: Any) -> None:
    """Enforce Worker-parity caps for POST /api/v1/analytics/lexicon-habits (P1-8)."""
    if not isinstance(payload, dict):
        raise BadRequestError("请求体必须为对象")
    raw_scores = payload.get("domainScores")
    if raw_scores is not None:
        if not isinstance(raw_scores, dict):
            raise BadRequestError("domainScores 必须为对象")
        if len(raw_scores) > MAX_LEXICON_HABITS_DOMAIN_KEYS:
            raise BatchTooLargeError(f"domainScores 领域数量不能超过 {MAX_LEXICON_HABITS_DOMAIN_KEYS} 个")
    raw_words = payload.get("words")
    if raw_words is not None:
        if not isinstance(raw_words, list):
            raise BadRequestError("words 必须为数组")
        if len(raw_words) > MAX_LEXICON_HABITS_WORDS:
            raise BatchTooLargeError(f"words 词条数量不能超过 {MAX_LEXICON_HABITS_WORDS} 个")
        for w in raw_words:
            if not isinstance(w, str):
                raise BadRequestError("words 词条必须为字符串")
            if len(w.strip()) > MAX_LEXICON_HABITS_WORD_CHARS:
                raise BadRequestError(f"单个词条长度不能超过 {MAX_LEXICON_HABITS_WORD_CHARS} 个字符")


def clamp_analytics_timestamp(raw: Any, now: int) -> int:
    """Clamp client-provided analytics timestamps to [now - 7d, now]."""
    if raw is None or raw == "" or isinstance(raw, bool):
        return now
    try:
        if isinstance(raw, (int, float)):
            val = int(raw)
        elif isinstance(raw, str):
            val = int(float(raw.strip()))
        else:
            return now
    except (TypeError, ValueError, OverflowError):
        return now
    lower = now - ANALYTICS_CLIENT_TS_WINDOW_SECONDS
    if val < lower:
        return lower
    if val > now:
        return now
    return val


def normalize_event_id(raw: Any) -> Optional[str]:
    """Validate optional client eventID (1..64 chars of [A-Za-z0-9._:-])."""
    if raw is None or raw == "":
        return None
    if not isinstance(raw, str) or not EVENT_ID_RE.fullmatch(raw):
        raise BadRequestError("eventID 必须为 1-64 位字母/数字/._:- 字符串")
    return raw


def _normalize_jwt_token(raw_token: str) -> Optional[str]:
    trimmed = raw_token.strip()
    if not trimmed:
        return None
    if len(trimmed.split(".")) == 3:
        return trimmed
    try:
        padded = trimmed + ("=" * ((4 - len(trimmed) % 4) % 4))
        std_b64 = padded.replace("-", "+").replace("_", "/")
        decoded = base64.b64decode(std_b64.encode("ascii"), validate=True).decode("utf-8").strip()
        if len(decoded.split(".")) == 3:
            return decoded
    except Exception:
        return None
    return None


def _fetch_apple_jwks(force_refresh: bool = False) -> List[Dict[str, Any]]:
    global _APPLE_JWKS_CACHE
    inline_json = os.environ.get("LINGXI_APPLE_JWKS_JSON", "").strip()
    if inline_json:
        try:
            parsed = json.loads(inline_json)
            keys = parsed.get("keys", []) if isinstance(parsed, dict) else []
            return keys if isinstance(keys, list) else []
        except Exception as exc:
            raise InvalidAppleTokenError("Apple JWKS 配置解析失败") from exc
    now = time.time()
    with _APPLE_JWKS_LOCK:
        cached_at, cached_keys = _APPLE_JWKS_CACHE
        if not force_refresh and cached_keys and (now - cached_at) < 3600:
            return cached_keys
    req = urllib.request.Request(
        "https://appleid.apple.com/auth/keys",
        headers={"Accept": "application/json", "User-Agent": f"LingxiCloud/{SERVER_VERSION}"},
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        keys = data.get("keys", []) if isinstance(data, dict) else []
        if not isinstance(keys, list):
            keys = []
    except Exception as exc:
        raise InvalidAppleTokenError("无法获取 Apple 公钥以校验身份令牌") from exc
    with _APPLE_JWKS_LOCK:
        _APPLE_JWKS_CACHE = (now, keys)
    return keys


def verify_rs256_jwk(jwk: Dict[str, Any], signing_input: bytes, sig_bytes: bytes) -> bool:
    """Pure-Python RFC 8017 §8.2.2 RSASSA-PKCS1-v1_5 SHA-256 verification."""
    try:
        n = int.from_bytes(_b64url_decode(str(jwk["n"])), "big")
        e = int.from_bytes(_b64url_decode(str(jwk["e"])), "big")
        k = (n.bit_length() + 7) // 8
        if k < 128 or e < 3 or (e & 1) == 0:
            return False
        if len(sig_bytes) != k:
            return False
        s = int.from_bytes(sig_bytes, "big")
        if s >= n:
            return False
        em = pow(s, e, n).to_bytes(k, "big")
        t = _RSA_SHA256_DIGESTINFO_PREFIX + hashlib.sha256(signing_input).digest()
        ps_len = k - len(t) - 3
        if ps_len < 8:
            return False
        expected = b"\x00\x01" + (b"\xff" * ps_len) + b"\x00" + t
        return hmac.compare_digest(em, expected)
    except Exception:
        return False


def verify_apple_identity_token(identity_token_raw: str, claimed_user: str = "", nonce: str = "") -> Dict[str, Any]:
    allowed_aud_raw = (
        os.environ.get("LINGXI_APPLE_CLIENT_ID", "").strip()
        or os.environ.get("APPLE_CLIENT_ID", "").strip()
    )
    if not allowed_aud_raw:
        raise AppleClientIDNotConfiguredError("服务端未配置 APPLE_CLIENT_ID，已拒绝 Apple 登录")
    nonce_raw = nonce if isinstance(nonce, str) else ""
    if not nonce_raw:
        raise InvalidAppleTokenError("Apple identityToken nonce 校验失败")
    jwt = _normalize_jwt_token(identity_token_raw)
    if not jwt:
        raise InvalidAppleTokenError("缺少或格式无效的 Apple identityToken")
    parts = jwt.split(".")
    try:
        header = json.loads(_b64url_decode(parts[0]).decode("utf-8"))
        payload = json.loads(_b64url_decode(parts[1]).decode("utf-8"))
        sig_bytes = _b64url_decode(parts[2])
    except Exception as exc:
        raise InvalidAppleTokenError("Apple identityToken 解析失败") from exc
    if not isinstance(header, dict) or header.get("alg") != "RS256":
        raise InvalidAppleTokenError("Apple identityToken 仅支持 RS256 签名算法")
    kid = header.get("kid")
    if not isinstance(kid, str) or not kid.strip():
        raise InvalidAppleTokenError("Apple identityToken 缺少有效 kid")
    if not isinstance(payload, dict) or payload.get("iss") != "https://appleid.apple.com":
        raise InvalidAppleTokenError("Apple identityToken 签发方无效")
    now = int(time.time())
    exp = payload.get("exp")
    if not isinstance(exp, (int, float)) or isinstance(exp, bool) or exp < now - 30:
        raise InvalidAppleTokenError("Apple identityToken 已过期")
    iat = payload.get("iat")
    if iat is not None and (not isinstance(iat, (int, float)) or isinstance(iat, bool) or iat > now + 300):
        raise InvalidAppleTokenError("Apple identityToken 签发时间无效")
    sub = payload.get("sub")
    if not isinstance(sub, str) or not sub.strip():
        raise InvalidAppleTokenError("Apple identityToken 缺少用户主体 sub")
    sub = sub.strip()
    claimed = claimed_user.strip()
    if claimed and not hmac.compare_digest(claimed, sub):
        raise InvalidAppleTokenError("Apple 用户标识与签名令牌主体不匹配")
    allowed_auds = {a.strip() for a in allowed_aud_raw.split(",") if a.strip()}
    aud = str(payload.get("aud") or "").strip()
    if not aud or aud not in allowed_auds:
        raise InvalidAppleTokenError("Apple identityToken 受众 (aud) 不匹配")
    claimed_nonce = payload.get("nonce")
    expected_nonce_hash = hashlib.sha256(nonce_raw.encode("utf-8")).hexdigest()
    if (
        not isinstance(claimed_nonce, str)
        or not claimed_nonce.strip()
        or not hmac.compare_digest(expected_nonce_hash, claimed_nonce.strip().lower())
    ):
        raise InvalidAppleTokenError("Apple identityToken nonce 校验失败")

    keys = _fetch_apple_jwks(force_refresh=False)
    jwk = next((k for k in keys if isinstance(k, dict) and k.get("kid") == kid and k.get("kty") == "RSA"), None)
    if not jwk and not os.environ.get("LINGXI_APPLE_JWKS_JSON", "").strip():
        with _APPLE_JWKS_LOCK:
            cached_at = _APPLE_JWKS_CACHE[0]
        if (time.time() - cached_at) >= 60:
            keys = _fetch_apple_jwks(force_refresh=True)
            jwk = next((k for k in keys if isinstance(k, dict) and k.get("kid") == kid and k.get("kty") == "RSA"), None)
    if not jwk:
        raise InvalidAppleTokenError("未匹配到对应的 Apple 公钥")
    signing_input = f"{parts[0]}.{parts[1]}".encode("ascii")
    if not verify_rs256_jwk(jwk, signing_input, sig_bytes):
        raise InvalidAppleTokenError("Apple identityToken RSA-SHA256 验签失败")
    return payload


def hash_password(password: str, salt_hex: Optional[str] = None) -> str:
    salt = bytes.fromhex(salt_hex) if salt_hex else secrets.token_bytes(16)
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, PBKDF2_ITERATIONS)
    return f"pbkdf2_sha256${PBKDF2_ITERATIONS}${salt.hex()}${dk.hex()}"


def verify_password(password: str, stored_hash: str) -> bool:
    try:
        algo, iters_str, salt_hex, hash_hex = stored_hash.split("$")
        if algo != "pbkdf2_sha256":
            return False
        iters = int(iters_str)
        salt = bytes.fromhex(salt_hex)
        dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iters)
        return hmac.compare_digest(dk.hex(), hash_hex)
    except Exception:
        return False


def extract_otp_code(text: str) -> Optional[str]:
    trimmed = text.strip()
    if not trimmed or len(trimmed) > 300:
        return None
    if 4 <= len(trimmed) <= 8 and trimmed.isdigit():
        return trimmed
    lower = trimmed.lower()
    cues = ["验证码", "校验码", "动态码", "确认码", "取件码", "激活码", "口令", "code", "otp", "pin", "verify"]
    if not any(c in lower for c in cues):
        return None
    m = re.search(r"(?:验证码|校验码|动态码|确认码|取件码|code|otp|pin)[：:\s为是]*([0-9]{4,8})|([0-9]{4,8})", trimmed, re.IGNORECASE)
    if not m:
        return None
    return m.group(1) or m.group(2)


# 跨屏接力 v2 线协议（与 iOS ClipboardRelayCrypto / Cloudflare dashboard.js 字节级一致；Python 参考端只校验格式，不解密）：
#   pairingToken = "LXR2.<6位显示码>.<secretBase64URL>"，secret 为 32 字节随机值（base64url 无填充，43 字符）
#   channelId    = base64url(SHA-256("lingxi-relay-channel.v2|" || secretRawBytes))
#   key          = HKDF-SHA256(ikm=secretRawBytes, salt="lingxi-relay-kdf-salt.v2", info="lingxi-relay-aes256gcm.v2", len=32)
#   ciphertext   = "LXRL2:" || base64(nonce(12) || AES-256-GCM ciphertext || tag(16))
#   AAD          = "LXRL2-AAD|v2|ch=<channelId>|item=<itemId>|sender=<senderDevice>|exp=<expiresAt>"
RELAY_CIPHER_PREFIX = "LXRL2:"
RELAY_CHANNEL_DOMAIN = b"lingxi-relay-channel.v2|"
RELAY_SECRET_RE = re.compile(r"^[A-Za-z0-9_-]{43}$")
RELAY_ITEM_ID_RE = re.compile(r"^[0-9a-f]{32}$")
RELAY_MAX_CIPHERTEXT_BYTES = 12 + 16 + 8192
RELAY_MAX_WIRE_CHARS = 16384
RELAY_MAX_TTL_SECONDS = 900


def relay_channel_id_from_secret(secret: str) -> Optional[str]:
    """从 32 字节 base64url 高熵通道密钥派生 channelId = base64url(SHA256(domain || secret))。"""
    secret = (secret or "").strip()
    if not RELAY_SECRET_RE.match(secret):
        return None
    try:
        secret_bytes = _b64url_decode(secret)
    except Exception:
        return None
    if len(secret_bytes) != 32 or _b64url_encode(secret_bytes) != secret:
        return None
    return _b64url_encode(hashlib.sha256(RELAY_CHANNEL_DOMAIN + secret_bytes).digest())


def is_valid_relay_ciphertext(value: Any) -> bool:
    if not isinstance(value, str) or not value.startswith(RELAY_CIPHER_PREFIX):
        return False
    if len(value) > RELAY_MAX_WIRE_CHARS:
        return False
    b64 = value[len(RELAY_CIPHER_PREFIX):]
    if not b64 or len(b64) % 4 != 0:
        return False
    try:
        raw = base64.b64decode(b64.encode("ascii"), validate=True)
    except Exception:
        return False
    if base64.b64encode(raw).decode("ascii") != b64:
        return False
    return 12 + 16 + 1 <= len(raw) <= RELAY_MAX_CIPHERTEXT_BYTES


def is_valid_relay_sender(value: Any) -> bool:
    if not isinstance(value, str):
        return False
    if not value or len(value) > 64 or "|" in value:
        return False
    return not any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value)


def is_sensitive_clipboard(text: str) -> bool:
    """L1 敏感剪贴板过滤：屏蔽 18 位身份证号、私钥、显式密码串或个人签名配置/回执口令。"""
    trimmed = text.strip()
    if not trimmed:
        return False
    if "LXBRIDGE1:" in trimmed or "LXRECEIPT1:" in trimmed or "LXRECEIPT2:" in trimmed:
        return True
    if "-----BEGIN " in trimmed and "PRIVATE KEY-----" in trimmed:
        return True
    if re.search(r"(?<![0-9])[1-9][0-9]{5}(?:19|20)[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])[0-9]{3}[0-9Xx](?![0-9])", trimmed):
        return True
    if extract_otp_code(trimmed) is None:
        if re.search(r"(?:密码|登录密码|支付密码|password|passwd|pwd)\s*[：:=is为]\s*\S{6,}", trimmed, re.IGNORECASE):
            return True
    return False


# =============================================================================
# Apple \u901a\u884c\u5bc6\u94a5 (WebAuthn/Passkey) \u7eaf Python \u6807\u51c6\u7b97\u6cd5\u5b9e\u73b0\uff1aDER \u89e3\u6790 + NIST P-256 ECDSA \u9a8c\u7b7e
# \u4ec5\u5305\u542b\u53ec\u5f00\u516c\u94a5\u9a8c\u8bc1\u903b\u8f91\uff08\u516c\u5f00\u7684\u6807\u51c6\u5355\u5411\u8fd0\u7b97\uff09\uff0c\u4ece\u4e0d\u63a5\u89e6\u4efb\u4f55\u79c1\u94a5\uff0c\u4e0e Cloudflare Worker \u7aef
# `crypto.subtle.verify({name:"ECDSA",hash:"SHA-256"}, ...)` \u8a9e\u4e49\u5b8c\u5168\u7b49\u4ef7\u3002\u56e0 Python \u539f\u751f\u652f\u6301\u4efb\u610f\u7cbe\u5ea6\u6574\u6570\uff0c\u65e0\u9700\u5f15\u5165\u7b2c\u4e09\u65b9\u52a0\u5bc6\u5305\u3002
# =============================================================================

_P256_P = 0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF
_P256_A = _P256_P - 3
_P256_B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
_P256_N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
_P256_GX = 0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296
_P256_GY = 0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5
_P256_G = (_P256_GX, _P256_GY)


def _der_read_tlv(data: bytes, offset: int) -> Tuple[int, int, int]:
    """\u6700\u5c0f\u53ef\u7528\u7684 DER TLV \u8bfb\u53d6\u5668\uff0c\u8fd4\u56de (tag, content_start, content_end)\u3002"""
    tag = data[offset]
    length_byte = data[offset + 1]
    if length_byte & 0x80 == 0:
        length = length_byte
        content_start = offset + 2
    else:
        num_len_bytes = length_byte & 0x7F
        length = int.from_bytes(data[offset + 2 : offset + 2 + num_len_bytes], "big")
        content_start = offset + 2 + num_len_bytes
    content_end = content_start + length
    return tag, content_start, content_end


def parse_spki_ec_p256_point(spki_der: bytes) -> Tuple[int, int]:
    """\u4ece X.509 SubjectPublicKeyInfo DER \u4e2d\u63d0\u53d6\u672a\u538b\u7f29\u683c\u5f0f\u7684 P-256 \u70b9 (x, y)\u3002"""
    _, outer_start, _ = _der_read_tlv(spki_der, 0)
    _, _, algo_end = _der_read_tlv(spki_der, outer_start)
    bs_tag, bs_start, bs_end = _der_read_tlv(spki_der, algo_end)
    if bs_tag != 0x03:
        raise ValueError("SPKI \u4e2d\u672a\u627e\u5230 BIT STRING \u516c\u94a5\u5b57\u6bb5")
    point = spki_der[bs_start + 1 : bs_end]  # +1 \u8df3\u8fc7\u672a\u4f7f\u7528\u4f4d\u6bb5
    if len(point) != 65 or point[0] != 0x04:
        raise ValueError("\u4ec5\u652f\u6301\u672a\u538b\u7f29\u683c\u5f0f\u7684 P-256 \u516c\u94a5 (0x04 \u5f00\u5934)")
    return int.from_bytes(point[1:33], "big"), int.from_bytes(point[33:65], "big")


def parse_der_ecdsa_signature(der: bytes) -> Tuple[int, int]:
    """\u89e3\u6790 ASN.1 DER \u7f16\u7801\u7684 ECDSA \u7b7e\u540d\u4e3a (r, s) \u6574\u6570\u5bf9\u3002"""
    _, outer_start, _ = _der_read_tlv(der, 0)
    r_tag, r_start, r_end = _der_read_tlv(der, outer_start)
    if r_tag != 0x02:
        raise ValueError("ECDSA \u7b7e\u540d DER \u683c\u5f0f\u5f02\u5e38")
    s_tag, s_start, s_end = _der_read_tlv(der, r_end)
    if s_tag != 0x02:
        raise ValueError("ECDSA \u7b7e\u540d DER \u683c\u5f0f\u5f02\u5e38")
    return int.from_bytes(der[r_start:r_end], "big"), int.from_bytes(der[s_start:s_end], "big")


def _p256_point_add(p1: Optional[Tuple[int, int]], p2: Optional[Tuple[int, int]]) -> Optional[Tuple[int, int]]:
    if p1 is None:
        return p2
    if p2 is None:
        return p1
    x1, y1 = p1
    x2, y2 = p2
    if x1 == x2 and (y1 + y2) % _P256_P == 0:
        return None
    if x1 == x2 and y1 == y2:
        lam = (3 * x1 * x1 + _P256_A) * pow(2 * y1, _P256_P - 2, _P256_P) % _P256_P
    else:
        lam = (y2 - y1) * pow((x2 - x1) % _P256_P, _P256_P - 2, _P256_P) % _P256_P
    x3 = (lam * lam - x1 - x2) % _P256_P
    y3 = (lam * (x1 - x3) - y1) % _P256_P
    return (x3, y3)


def _p256_scalar_mult(k: int, point: Tuple[int, int]) -> Optional[Tuple[int, int]]:
    result: Optional[Tuple[int, int]] = None
    addend: Optional[Tuple[int, int]] = point
    while k:
        if k & 1:
            result = _p256_point_add(result, addend)
        addend = _p256_point_add(addend, addend)
        k >>= 1
    return result


def parse_ec_p256_point_flexible(pub_bytes: bytes) -> Tuple[int, int]:
    """支持未压缩 65 字节原始公钥 (0x04||X||Y，iOS CryptoKit x963Representation) 与 SPKI DER 公钥。"""
    if len(pub_bytes) == 65 and pub_bytes[0] == 0x04:
        return int.from_bytes(pub_bytes[1:33], "big"), int.from_bytes(pub_bytes[33:65], "big")
    return parse_spki_ec_p256_point(pub_bytes)


def parse_ecdsa_signature_flexible(sig_bytes: bytes) -> Tuple[int, int]:
    """支持 64 字节 IEEE P1363 (R||S，iOS CryptoKit rawRepresentation) 与 ASN.1 DER 签名。"""
    if len(sig_bytes) == 64:
        return int.from_bytes(sig_bytes[:32], "big"), int.from_bytes(sig_bytes[32:], "big")
    return parse_der_ecdsa_signature(sig_bytes)


def verify_ecdsa_p256(pub_point: Tuple[int, int], msg_hash: bytes, r: int, s: int) -> bool:
    """\u6807\u51c6 ECDSA \u9a8c\u7b7e\u7b97\u6cd5\uff08FIPS 186-4\uff09\uff1a\u4ec5\u6821\u9a8c\uff0c\u4e0d\u6d89\u53ca\u4efb\u4f55\u79c1\u94a5\u6216\u5bc6\u94a5\u534f\u5546\u3002"""
    n = _P256_N
    if not (1 <= r < n and 1 <= s < n):
        return False
    z = int.from_bytes(msg_hash, "big") % n
    w = pow(s, n - 2, n)
    u1 = (z * w) % n
    u2 = (r * w) % n
    point = _p256_point_add(_p256_scalar_mult(u1, _P256_G), _p256_scalar_mult(u2, pub_point))
    if point is None:
        return False
    return (point[0] % n) == r


class JWTCodec:
    def __init__(self, secret: str) -> None:
        self._secret = secret.encode("utf-8")

    def encode(self, user_id: str, session_id: str, ttl_seconds: int = ACCESS_TOKEN_TTL_SECONDS) -> Tuple[str, int]:
        if not session_id or not str(session_id).strip():
            raise ValueError("JWT 编码必须绑定 session_id (sid)")
        now = int(time.time())
        exp = now + ttl_seconds
        header = _b64url_encode(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode("utf-8"))
        payload = _b64url_encode(
            json.dumps(
                {
                    "iss": "lingxi-cloud",
                    "sub": user_id,
                    "sid": str(session_id),
                    "iat": now,
                    "exp": exp,
                    "jti": secrets.token_hex(8),
                },
                separators=(",", ":"),
            ).encode("utf-8")
        )
        signing_input = f"{header}.{payload}".encode("ascii")
        sig = _b64url_encode(hmac.new(self._secret, signing_input, hashlib.sha256).digest())
        return f"{header}.{payload}.{sig}", exp

    def decode(self, token: str) -> Optional[Dict[str, Any]]:
        try:
            parts = token.split(".")
            if len(parts) != 3:
                return None
            header_b64, payload_b64, sig_b64 = parts
            signing_input = f"{header_b64}.{payload_b64}".encode("ascii")
            expected_sig = _b64url_encode(hmac.new(self._secret, signing_input, hashlib.sha256).digest())
            if not hmac.compare_digest(sig_b64, expected_sig):
                return None
            payload = json.loads(_b64url_decode(payload_b64).decode("utf-8"))
            if int(payload.get("exp", 0)) < int(time.time()):
                return None
            return payload
        except Exception:
            return None


class SlidingWindowRateLimiter:
    """L4 三维滑动时间窗限流器（支持按 IP / user_id / api_client 限流）。"""

    MAX_BUCKETS = 10000
    MAX_SEEN_NONCES = 10000

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._buckets: Dict[str, List[float]] = {}
        self._seen_nonces: Dict[str, float] = {}

    def allow(self, key: str, max_calls: int, window_seconds: int) -> bool:
        now = time.time()
        cutoff = now - window_seconds
        with self._lock:
            if len(self._buckets) >= self.MAX_BUCKETS and key not in self._buckets:
                stale = [k for k, vals in self._buckets.items() if not vals or vals[-1] <= cutoff]
                for k in stale:
                    del self._buckets[k]
                while len(self._buckets) >= self.MAX_BUCKETS:
                    self._buckets.pop(next(iter(self._buckets)))
            history = [t for t in self._buckets.get(key, []) if t > cutoff]
            if len(history) >= max_calls:
                self._buckets[key] = history
                return False
            history.append(now)
            self._buckets[key] = history
            return True

    def is_nonce_fresh(self, nonce: str, ts: int) -> bool:
        """L3: 检查时间戳窗口与 nonce 是否未出现过（不写入，避免未验签预投毒）。"""
        now = time.time()
        if abs(now - ts) > REPLAY_WINDOW_SECONDS:
            return False
        with self._lock:
            exp = self._seen_nonces.get(nonce)
            if exp is not None and exp >= now:
                return False
            return True

    def record_nonce(self, nonce: str) -> bool:
        """L3: 验签通过后登记 nonce，防止 5 分钟窗内重放并限制内存上限。"""
        now = time.time()
        with self._lock:
            expired = [k for k, exp in self._seen_nonces.items() if exp < now]
            for k in expired:
                del self._seen_nonces[k]
            if nonce in self._seen_nonces:
                return False
            while len(self._seen_nonces) >= self.MAX_SEEN_NONCES:
                self._seen_nonces.pop(next(iter(self._seen_nonces)))
            self._seen_nonces[nonce] = now + REPLAY_WINDOW_SECONDS
            return True

    def check_and_record_nonce(self, nonce: str, ts: int) -> bool:
        """L3: 5 分钟时间窗 + Nonce 防重放校验（兼容直接调用方）。"""
        if not self.is_nonce_fresh(nonce, ts):
            return False
        return self.record_nonce(nonce)


class ClipboardRelayHub:
    """跨设备剪贴板实时推流广播中心（按 channel_id 哈希分组唤醒，不接触密钥或明文）。"""

    MAX_CHANNELS = 4096

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._conds: Dict[str, threading.Condition] = {}
        self._latest_seq: Dict[str, int] = {}
        self._last_touch: Dict[str, float] = {}

    def _prune_if_needed_locked(self, active_channel: str) -> None:
        if len(self._conds) < self.MAX_CHANNELS or active_channel in self._conds:
            return
        now = time.time()
        stale = [k for k, ts in self._last_touch.items() if now - ts > 600 and k != active_channel]
        for k in stale:
            self._conds.pop(k, None)
            self._latest_seq.pop(k, None)
            self._last_touch.pop(k, None)
        while len(self._conds) >= self.MAX_CHANNELS:
            oldest = min((k for k in self._last_touch if k != active_channel), key=lambda k: self._last_touch[k], default=None)
            if oldest is None:
                break
            self._conds.pop(oldest, None)
            self._latest_seq.pop(oldest, None)
            self._last_touch.pop(oldest, None)

    def notify(self, channel_id: str, item_id: int) -> None:
        with self._lock:
            self._prune_if_needed_locked(channel_id)
            cond = self._conds.setdefault(channel_id, threading.Condition())
            self._latest_seq[channel_id] = item_id
            self._last_touch[channel_id] = time.time()
        with cond:
            cond.notify_all()

    def wait_for_update(self, channel_id: str, last_seq: int, timeout: float = 15.0) -> int:
        with self._lock:
            self._prune_if_needed_locked(channel_id)
            cond = self._conds.setdefault(channel_id, threading.Condition())
            self._last_touch[channel_id] = time.time()
            cur = self._latest_seq.get(channel_id, 0)
            if cur > last_seq:
                return cur
        with cond:
            cond.wait(timeout=timeout)
        with self._lock:
            self._last_touch[channel_id] = time.time()
            return self._latest_seq.get(channel_id, last_seq)


SCHEME_INDEX_TO_ID = {
    0: "quanpin",
    1: "xiaohe",
    2: "ziranma",
    3: "microsoft",
    4: "sogou",
    5: "abc",
    6: "ziguang",
    7: "pinyinjiajia",
    8: "wubi86",
}

SCHEME_DISPLAY_NAMES = {
    "quanpin": "26键全拼",
    "xiaohe": "小鹤双拼",
    "ziranma": "自然码双拼",
    "microsoft": "微软双拼",
    "sogou": "搜狗双拼",
    "abc": "智能ABC双拼",
    "ziguang": "紫光双拼",
    "pinyinjiajia": "拼音加加双拼",
    "wubi86": "五笔86",
}

LAYOUT_INDEX_TO_ID = {
    0: "qwerty26",
    1: "t9Nine",
}


def render_apple_passkey_html(
    rp_id: str,
    default_device_id: str,
    state: str = "",
    code_challenge: str = "",
    config_ok: bool = True,
    nonce: str = "",
) -> str:
    # 自托管端 Apple 通行密钥登录页面；WebAuthn 要求 rpId 为可识别域名(localhost/真实域名)，裸 IP 访问会被浏览器拒绝
    disabled_attr = "" if config_ok else " disabled"
    script_nonce_attr = f' nonce="{nonce}"' if nonce else ""
    initial_msg = (
        "首次登录请点上方黑色按钮，老用户点蓝色按钮"
        if config_ok
        else "链接参数无效或已过期，请返回灵犀 App 重新发起登录"
    )
    return f"""<!DOCTYPE html><html lang="zh-Hans"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover"><title>\u901a\u8fc7 Apple \u901a\u884c\u5bc6\u94a5\u767b\u5f55\u7075\u7280</title>
<style>
:root{{color-scheme:light dark;--bg:#F2F2F7;--card:#FFFFFF;--ink:#000;--mut:#6E6E73;--blue:#007AFF;--btn:#000;--btnt:#FFF;--bd:#E5E5EA}}
@media(prefers-color-scheme:dark){{:root{{--bg:#000;--card:#1C1C1E;--ink:#FFF;--mut:#98989D;--blue:#0A84FF;--btn:#FFF;--btnt:#000;--bd:#38383A}}}}
*{{box-sizing:border-box}}body{{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px;background:var(--bg);color:var(--ink);font-family:-apple-system,BlinkMacSystemFont,"SF Pro Display","PingFang SC",sans-serif}}
.card{{width:100%;max-width:400px;background:var(--card);border:1px solid var(--bd);border-radius:22px;padding:26px 22px;box-shadow:0 12px 32px rgba(0,0,0,.12)}}
.logo{{font-size:38px;text-align:center;margin-bottom:8px}}h1{{margin:0 0 8px;font-size:22px;text-align:center}}
p{{margin:0 0 18px;font-size:13.5px;color:var(--mut);text-align:center;line-height:1.5}}
.in{{width:100%;padding:12px 14px;border-radius:12px;border:1px solid var(--bd);background:var(--bg);color:var(--ink);font-size:15px;margin-bottom:12px}}
.btn{{width:100%;padding:14px;border:none;border-radius:13px;font-size:16px;font-weight:600;cursor:pointer;margin-bottom:10px;display:flex;align-items:center;justify-content:center;gap:8px}}
.btn:disabled{{opacity:.45;cursor:not-allowed}}
.btn-apple{{background:var(--btn);color:var(--btnt)}}.btn-sub{{background:var(--blue);color:#FFF}}
.msg{{margin-top:8px;font-size:13px;text-align:center;min-height:20px;color:var(--mut)}}.err{{color:#FF453A}}.ok{{color:#30D158}}
</style></head><body><div class="card">
<div class="logo">\uf8ff</div>
<h1>Apple iCloud \u901a\u884c\u5bc6\u94a5\u767b\u5f55</h1>
<p>\u51ed\u8bc1\u901a\u8fc7 iOS \u7cfb\u7edf\u9762\u5bb9 ID \u52a0\u5bc6\u4fdd\u5b58\u4e8e\u60a8\u7684 Apple ID iCloud \u94a5\u5319\u4e32\uff0c\u76f4\u8fde\u7075\u7280\u81ea\u6258\u7ba1\u4e91\u7aef\u8bcd\u5e93\u3002</p>
<input id="nick" class="in" placeholder="\u6635\u79f0\uff08\u9996\u6b21\u521b\u5efa\u65f6\u53ef\u9009\u586b\uff0c\u5982\uff1a\u6211\u7684 iPhone\uff09" maxlength="24"/>
<button class="btn btn-apple" data-action="doRegister"{disabled_attr}>\uf8ff \u9996\u6b21\u4f7f\u7528\uff1a\u7528 Apple ID \u521b\u5efa\u901a\u884c\u5bc6\u94a5\u5e76\u767b\u5f55</button>
<button class="btn btn-sub" data-action="doLogin"{disabled_attr}>\U0001f511 \u5df2\u6709\u901a\u884c\u5bc6\u94a5\uff1a\u5237\u9762\u5bb9 ID \u76f4\u63a5\u767b\u5f55</button>
<div id="st" class="msg{'' if config_ok else ' err'}">{initial_msg}</div>
</div><script{script_nonce_attr}>
const RP_ID = {json.dumps(rp_id).replace("<", "\\u003c")};
const DEV_ID = {json.dumps(default_device_id).replace("<", "\\u003c")};
const STATE = {json.dumps(state).replace("<", "\\u003c")};
const CODE_CHALLENGE = {json.dumps(code_challenge).replace("<", "\\u003c")};
const CONFIG_OK = {'true' if config_ok else 'false'};
const st = (m, cls='') => {{ const e=document.getElementById('st'); e.textContent=m; e.className='msg '+cls; }};
const b64uToBuf = s => Uint8Array.from(atob(s.replace(/-/g,'+').replace(/_/g,'/')+'==='.slice((s.length+3)%4)), c=>c.charCodeAt(0));
const bufToB64u = b => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\\+/g,'-').replace(/\\//g,'_').replace(/=+$/,'');
const authCallbackURL = out => 'lingxi://auth-callback?code=' + encodeURIComponent(out.authCode) + '&state=' + encodeURIComponent(out.state);

async function doRegister() {{
  if (!CONFIG_OK) {{ st('\u94fe\u63a5\u53c2\u6570\u65e0\u6548\u6216\u5df2\u8fc7\u671f\uff0c\u8bf7\u8fd4\u56de\u7075\u7280 App \u91cd\u65b0\u53d1\u8d77\u767b\u5f55', 'err'); return; }}
  try {{
    st('\u6b63\u5728\u62c9\u8d77\u7cfb\u7edf\u9762\u5bb9 ID \u4e0e iCloud \u94a5\u5319\u4e32\u2026');
    const nick = (document.getElementById('nick').value || '').trim() || 'Apple \u7528\u6237';
    const chRes = await fetch('/api/v1/auth/passkey/challenge', {{ method:'POST', headers:{{'Content-Type':'application/json'}}, body:JSON.stringify({{ mode:'register', state:STATE, codeChallenge:CODE_CHALLENGE, deviceID:DEV_ID }}) }});
    const ch = await chRes.json();
    if (!chRes.ok) throw new Error(ch?.error?.message || '\u83b7\u53d6\u6311\u6218\u5931\u8d25');
    const cred = await navigator.credentials.create({{
      publicKey: {{
        rp: {{ name: '\u7075\u7280\u8f93\u5165\u6cd5 (Lingxi Self-Host)', id: RP_ID }},
        user: {{ id: b64uToBuf(ch.userHandle), name: nick + ' (Apple iCloud)', displayName: nick }},
        challenge: b64uToBuf(ch.challenge),
        pubKeyCredParams: [{{ type:'public-key', alg:-7 }}],
        authenticatorSelection: {{ authenticatorAttachment:'platform', residentKey:'required', userVerification:'required' }},
        timeout: 60000, attestation: 'none'
      }}
    }});
    const spki = cred.response.getPublicKey ? cred.response.getPublicKey() : null;
    if (!spki) throw new Error('\u5f53\u524d\u6d4f\u89c8\u5668\u4e0d\u652f\u6301\u5bfc\u51fa\u901a\u884c\u5bc6\u94a5\u516c\u94a5');
    const regRes = await fetch('/api/v1/auth/passkey/register', {{
      method:'POST', headers:{{'Content-Type':'application/json'}},
      body: JSON.stringify({{
        challengeID: ch.challengeID,
        credentialID: cred.id,
        publicKeySPKI: bufToB64u(spki),
        username: nick,
        deviceID: DEV_ID,
        state: STATE,
        clientDataJSON: bufToB64u(cred.response.clientDataJSON),
        authenticatorData: bufToB64u(cred.response.getAuthenticatorData())
      }})
    }});
    const out = await regRes.json();
    if (!regRes.ok) throw new Error(out?.error?.message || '\u6ce8\u518c\u5931\u8d25');
    st('\u2713 \u901a\u884c\u5bc6\u94a5\u5df2\u7ed1\u5b9a\uff0c\u6b63\u5728\u8fd4\u56de\u7075\u7280 App\u2026', 'ok');
    location.href = authCallbackURL(out);
  }} catch (e) {{ st('\u63d0\u793a\uff1a' + (e.message || '\u5df2\u53d6\u6d88\u6216\u5931\u8d25'), 'err'); }}
}}

async function doLogin() {{
  if (!CONFIG_OK) {{ st('\u94fe\u63a5\u53c2\u6570\u65e0\u6548\u6216\u5df2\u8fc7\u671f\uff0c\u8bf7\u8fd4\u56de\u7075\u7280 App \u91cd\u65b0\u53d1\u8d77\u767b\u5f55', 'err'); return; }}
  try {{
    st('\u6b63\u5728\u8c03\u7528\u9762\u5bb9 ID\u2026');
    const chRes = await fetch('/api/v1/auth/passkey/challenge', {{ method:'POST', headers:{{'Content-Type':'application/json'}}, body:JSON.stringify({{ mode:'login', state:STATE, codeChallenge:CODE_CHALLENGE, deviceID:DEV_ID }}) }});
    const ch = await chRes.json();
    if (!chRes.ok) throw new Error(ch?.error?.message || '\u83b7\u53d6\u6311\u6218\u5931\u8d25');
    const cred = await navigator.credentials.get({{
      publicKey: {{ challenge: b64uToBuf(ch.challenge), rpId: RP_ID, userVerification: 'required', timeout: 60000 }}
    }});
    const verRes = await fetch('/api/v1/auth/passkey/verify', {{
      method:'POST', headers:{{'Content-Type':'application/json'}},
      body: JSON.stringify({{
        challengeID: ch.challengeID,
        credentialID: cred.id,
        clientDataJSON: bufToB64u(cred.response.clientDataJSON),
        authenticatorData: bufToB64u(cred.response.authenticatorData),
        signature: bufToB64u(cred.response.signature),
        deviceID: DEV_ID,
        state: STATE
      }})
    }});
    const out = await verRes.json();
    if (!verRes.ok) throw new Error(out?.error?.message || '\u767b\u5f55\u5931\u8d25');
    st('\u2713 \u9762\u5bb9 ID \u9a8c\u8bc1\u901a\u8fc7\uff0c\u6b63\u5728\u8fd4\u56de\u7075\u7280 App\u2026', 'ok');
    location.href = authCallbackURL(out);
  }} catch (e) {{ st('\u63d0\u793a\uff1a' + (e.message || '\u5df2\u53d6\u6d88\u6216\u5931\u8d25'), 'err'); }}
}}
document.querySelector('[data-action="doRegister"]').addEventListener('click', doRegister);
document.querySelector('[data-action="doLogin"]').addEventListener('click', doLogin);
</script></body></html>"""


class LingxiDatabase:
    def __init__(self, db_path: Path, jwt_secret: Optional[str] = None) -> None:
        self.db_path = db_path
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.limiter = SlidingWindowRateLimiter()
        self.relay_hub = ClipboardRelayHub()
        self._lock = threading.RLock()
        self._init_schema()
        self.purge_expired_clipboard_relays()
        self.purge_expired_rate_limit_windows()
        self.purge_expired_idempotency_keys()
        self.purge_expired_b2b_audit_logs()
        secret = self._resolve_or_init_jwt_secret(jwt_secret)
        self.jwt_secret = secret
        self.jwt = JWTCodec(secret)

    def _resolve_or_init_jwt_secret(self, explicit_secret: Optional[str]) -> str:
        if explicit_secret and explicit_secret.strip():
            return explicit_secret.strip()
        env_secret = os.environ.get("LINGXI_JWT_SECRET", "").strip()
        if env_secret:
            return env_secret
        now = int(time.time())
        generated = secrets.token_hex(32)
        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    "INSERT OR IGNORE INTO server_meta (key, value, updated_at) VALUES ('jwt_secret', ?, ?)",
                    (generated, now),
                )
                conn.commit()
                row = conn.execute("SELECT value FROM server_meta WHERE key = 'jwt_secret'").fetchone()
                return str(row["value"]) if row else generated
            finally:
                conn.close()

    def _connect(self) -> sqlite3.Connection:
        # isolation_level stays at sqlite3's legacy default (""): DML implicitly opens a transaction and
        # callers commit explicitly. Atomic multi-statement writers (sync_push / consume_rate_limit) issue
        # an explicit BEGIN IMMEDIATE so cross-process writers serialize and roll back on error.
        conn = sqlite3.connect(str(self.db_path), timeout=15.0, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode = WAL;")
        conn.execute("PRAGMA synchronous = NORMAL;")
        conn.execute("PRAGMA foreign_keys = ON;")
        return conn

    def _has_analytics_consent(self, conn: sqlite3.Connection, user_id: str) -> bool:
        row = conn.execute("SELECT analytics_opt_in FROM users WHERE id = ?", (user_id,)).fetchone()
        return bool(row and int(row["analytics_opt_in"] or 0) == 1)

    def _require_analytics_consent(self, conn: sqlite3.Connection, user_id: str) -> None:
        if not self._has_analytics_consent(conn, user_id):
            raise ConsentRequiredError(
                "未开启打字分析授权（typing_analytics），服务端已拒绝接收；请先在设置中显式授权"
            )

    def has_analytics_consent(self, user_id: str) -> bool:
        conn = self._connect()
        try:
            return self._has_analytics_consent(conn, user_id)
        finally:
            conn.close()

    # -------------------------------------------------------------------------
    # P1-8: DB-backed fixed-window rate limits (shared across threads/processes)
    # -------------------------------------------------------------------------

    def consume_rate_limit(self, bucket: str, limit: int, window_seconds: int, now: Optional[int] = None) -> Tuple[bool, int]:
        """Atomically increment a fixed-window counter; returns (allowed, retry_after_seconds).

        Uses BEGIN IMMEDIATE so concurrent processes/threads serialize on the write lock, mirroring the
        Worker's single conditional UPSERT statement.
        """
        max_calls = min(1000, max(1, int(limit or 0) or 1))
        now_ts = int(time.time()) if now is None else int(now)
        window_start = (now_ts // window_seconds) * window_seconds
        conn = self._connect()
        try:
            conn.execute("BEGIN IMMEDIATE")
            # Opportunistic cleanup of windows older than any supported window (indexed on window_start).
            conn.execute(
                "DELETE FROM rate_limit_windows WHERE window_start < ?",
                (now_ts - 2 * RATE_LIMIT_MAX_WINDOW_SECONDS,),
            )
            cur = conn.execute(
                """
                INSERT INTO rate_limit_windows (bucket, window_start, count)
                VALUES (?, ?, 1)
                ON CONFLICT(bucket, window_start) DO UPDATE SET
                    count = rate_limit_windows.count + 1
                WHERE rate_limit_windows.count < ?
                RETURNING count
                """,
                (bucket, window_start, max_calls),
            )
            row = cur.fetchone()
            conn.commit()
            if row is not None:
                return True, 0
            return False, max(1, window_start + window_seconds - now_ts)
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()

    def purge_expired_rate_limit_windows(self, now: Optional[int] = None) -> int:
        now_ts = int(time.time()) if now is None else int(now)
        conn = self._connect()
        try:
            cur = conn.execute(
                "DELETE FROM rate_limit_windows WHERE window_start < ?",
                (now_ts - 2 * RATE_LIMIT_MAX_WINDOW_SECONDS,),
            )
            conn.commit()
            return int(cur.rowcount or 0)
        finally:
            conn.close()

    # -------------------------------------------------------------------------
    # P1-5: idempotency keys (24h retention, purged on startup + opportunistically)
    # -------------------------------------------------------------------------

    def purge_expired_idempotency_keys(self, now: Optional[int] = None) -> int:
        now_ts = int(time.time()) if now is None else int(now)
        conn = self._connect()
        try:
            cur = conn.execute(
                "DELETE FROM idempotency_keys WHERE created_at < ?",
                (now_ts - IDEMPOTENCY_TTL_SECONDS,),
            )
            conn.commit()
            return int(cur.rowcount or 0)
        finally:
            conn.close()

    def purge_expired_b2b_audit_logs(self, now: Optional[int] = None) -> int:
        """Retention cleanup for b2b_audit_logs (180 days); never called from the aggregate read path."""
        now_ts = int(time.time()) if now is None else int(now)
        conn = self._connect()
        try:
            cur = conn.execute(
                "DELETE FROM b2b_audit_logs WHERE created_at < ?",
                (now_ts - B2B_AUDIT_RETENTION_SECONDS,),
            )
            conn.commit()
            return int(cur.rowcount or 0)
        finally:
            conn.close()

    def get_idempotency_key(self, user_id: str, idem_key: str) -> Optional[Dict[str, Any]]:
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT endpoint, request_hash, status, body FROM idempotency_keys WHERE user_id = ? AND idem_key = ?",
                (user_id, idem_key),
            ).fetchone()
            return dict(row) if row else None
        finally:
            conn.close()

    def store_idempotency_key(
        self,
        user_id: str,
        idem_key: str,
        endpoint: str,
        request_hash: str,
        status: int,
        body: str,
    ) -> None:
        now_ts = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                # Atomic check-and-insert: keep the first stored response for a key (no overwrite).
                conn.execute(
                    """
                    INSERT OR IGNORE INTO idempotency_keys
                        (user_id, idem_key, endpoint, request_hash, status, body, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    (user_id, idem_key, endpoint, request_hash, int(status), body, now_ts),
                )
                conn.commit()
            finally:
                conn.close()

    def _init_schema(self) -> None:
        ddl = SCHEMA_PATH.read_text(encoding="utf-8")
        with self._lock:
            conn = self._connect()
            try:
                # Add migration-0006 columns before schema.sql creates the partial unique indexes
                # that reference them (fresh DBs create the tables with the columns below).
                for pre_sql in (
                    "ALTER TABLE typing_habit_events ADD COLUMN event_id TEXT",
                    "ALTER TABLE ai_api_usage_logs ADD COLUMN event_id TEXT",
                ):
                    try:
                        conn.execute(pre_sql)
                    except sqlite3.OperationalError:
                        pass
                conn.executescript(ddl)
                for alter_sql in [
                    "ALTER TABLE users ADD COLUMN kdf_params TEXT NOT NULL DEFAULT '{}'",
                    "ALTER TABLE users ADD COLUMN plan TEXT NOT NULL DEFAULT 'free'",
                    "ALTER TABLE users ADD COLUMN analytics_opt_in INTEGER NOT NULL DEFAULT 0",
                    "ALTER TABLE users ADD COLUMN opt_in_at INTEGER NOT NULL DEFAULT 0",
                    "ALTER TABLE sync_records ADD COLUMN nonce TEXT NOT NULL DEFAULT ''",
                    "ALTER TABLE typing_habit_events ADD COLUMN confusion_json TEXT NOT NULL DEFAULT '{}'",
                    "ALTER TABLE user_typing_profiles ADD COLUMN confusion_matrix_json TEXT NOT NULL DEFAULT '{}'",
                    "ALTER TABLE user_typing_profiles ADD COLUMN domain_affinity_json TEXT NOT NULL DEFAULT '{}'",
                    "CREATE TABLE IF NOT EXISTS server_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL)",
                    "CREATE INDEX IF NOT EXISTS idx_sync_pull_seq ON sync_records(user_id, namespace, server_seq)",
                    "ALTER TABLE passkey_credentials ADD COLUMN sign_count INTEGER NOT NULL DEFAULT 0",
                    "ALTER TABLE passkey_challenges ADD COLUMN mode TEXT NOT NULL DEFAULT 'login'",
                    "ALTER TABLE passkey_challenges ADD COLUMN state TEXT NOT NULL DEFAULT ''",
                    "ALTER TABLE passkey_challenges ADD COLUMN code_challenge TEXT NOT NULL DEFAULT ''",
                    "ALTER TABLE passkey_challenges ADD COLUMN device_id TEXT NOT NULL DEFAULT ''",
                    "CREATE TABLE IF NOT EXISTS auth_codes (code_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, state TEXT NOT NULL, code_challenge TEXT NOT NULL, device_id TEXT NOT NULL, mode TEXT NOT NULL, expires_at INTEGER NOT NULL, used INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)",
                    "CREATE INDEX IF NOT EXISTS idx_auth_codes_expires ON auth_codes(expires_at)",
                    "CREATE TABLE IF NOT EXISTS device_challenges (id TEXT PRIMARY KEY, hardware_id TEXT NOT NULL, nonce TEXT NOT NULL UNIQUE, expires_at INTEGER NOT NULL, used INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)",
                    "CREATE INDEX IF NOT EXISTS idx_device_challenges_expires ON device_challenges(expires_at)",
                    # P1-1 / P1-8 (migration 0004): per-user server_seq index + DB-backed rate limit windows.
                    "CREATE INDEX IF NOT EXISTS idx_sync_records_user_seq ON sync_records(user_id, server_seq)",
                    "CREATE TABLE IF NOT EXISTS rate_limit_windows (bucket TEXT NOT NULL, window_start INTEGER NOT NULL, count INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (bucket, window_start))",
                    "CREATE INDEX IF NOT EXISTS idx_rate_limit_windows_start ON rate_limit_windows(window_start)",
                    "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now')))",
                    "INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (4, '0004_sync_and_rate_limits')",
                    # P1-5 (migration 0006): idempotency keys + per-user event dedupe ids.
                    "ALTER TABLE typing_habit_events ADD COLUMN event_id TEXT",
                    "ALTER TABLE ai_api_usage_logs ADD COLUMN event_id TEXT",
                    "CREATE UNIQUE INDEX IF NOT EXISTS idx_typing_events_user_event ON typing_habit_events(user_id, event_id) WHERE event_id IS NOT NULL",
                    "CREATE UNIQUE INDEX IF NOT EXISTS idx_ai_usage_user_event ON ai_api_usage_logs(user_id, event_id) WHERE event_id IS NOT NULL",
                    "CREATE TABLE IF NOT EXISTS idempotency_keys (user_id TEXT NOT NULL, idem_key TEXT NOT NULL, endpoint TEXT NOT NULL, request_hash TEXT NOT NULL, status INTEGER NOT NULL, body TEXT NOT NULL, created_at INTEGER NOT NULL, PRIMARY KEY (user_id, idem_key))",
                    "CREATE INDEX IF NOT EXISTS idx_idempotency_keys_created ON idempotency_keys(created_at)",
                    "INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (6, '0006_idempotency_and_event_ids')",
                ]:
                    try:
                        conn.execute(alter_sql)
                    except sqlite3.OperationalError:
                        pass
                now = int(time.time())
                for pack in COMMUNITY_LEXICON_PACKS:
                    conn.execute(
                        """
                        INSERT OR IGNORE INTO community_lexicons
                            (id, name, category, author, version, description, tsv, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            pack["id"],
                            pack["name"],
                            pack.get("category", "社区专题"),
                            pack.get("author", "Lingxi"),
                            pack.get("version", "1.0.0"),
                            pack.get("description", ""),
                            pack["tsv"],
                            now,
                        ),
                    )
                conn.commit()
            finally:
                conn.close()

    def list_community_packs(self) -> List[Dict[str, Any]]:
        conn = self._connect()
        try:
            rows = conn.execute(
                "SELECT id, name, category, author, version, description, tsv, created_at FROM community_lexicons ORDER BY created_at DESC"
            ).fetchall()
            return [
                {
                    "id": r["id"],
                    "name": r["name"],
                    "category": r["category"],
                    "author": r["author"],
                    "version": r["version"],
                    "description": r["description"],
                    "tsv": r["tsv"],
                    "wordCount": max(1, len([ln for ln in r["tsv"].splitlines() if ln.strip() and not ln.strip().startswith("#")])),
                }
                for r in rows
            ]
        finally:
            conn.close()

    def get_community_pack(self, pack_id: str) -> Optional[Dict[str, Any]]:
        conn = self._connect()
        try:
            r = conn.execute(
                "SELECT id, name, category, author, version, description, tsv FROM community_lexicons WHERE id = ?",
                (pack_id,),
            ).fetchone()
            if not r:
                return None
            return {
                "id": r["id"],
                "name": r["name"],
                "category": r["category"],
                "author": r["author"],
                "version": r["version"],
                "description": r["description"],
                "tsv": r["tsv"],
                "wordCount": max(1, len([ln for ln in r["tsv"].splitlines() if ln.strip() and not ln.strip().startswith("#")])),
            }
        finally:
            conn.close()

    def create_community_pack(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        name = str(payload.get("name", "")).strip() or "社区贡献词包"
        category = str(payload.get("category", "")).strip() or "社区专题"
        author = str(payload.get("author", "Web Console Contributor")).strip() or "Community"
        version = str(payload.get("version", "1.0.0")).strip() or "1.0.0"
        description = str(payload.get("description", "开源社区共创 TSV 专题词库包")).strip()
        tsv = str(payload.get("tsv", "")).strip() or "lx\t灵犀输入法"
        pack_id = f"comm_{secrets.token_hex(3)}"
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    """
                    INSERT INTO community_lexicons
                        (id, name, category, author, version, description, tsv, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (pack_id, name, category, author, version, description, tsv, now),
                )
                conn.commit()
            finally:
                conn.close()
        return {
            "id": pack_id,
            "name": name,
            "category": category,
            "author": author,
            "version": version,
            "description": description,
            "tsv": tsv,
            "wordCount": max(1, len([ln for ln in tsv.splitlines() if ln.strip() and not ln.strip().startswith("#")])),
        }

    def delete_community_pack(self, pack_id: str) -> bool:
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute("DELETE FROM community_lexicons WHERE id = ?", (pack_id,))
                conn.commit()
                return cur.rowcount > 0
            finally:
                conn.close()

    def update_username(self, user_id: str, username: str) -> str:
        """\u5bf9\u9f50 Cloudflare Worker \u7aef `PATCH /api/v1/me` \u7684\u6635\u79f0\u66f4\u65b0\u80fd\u529b\u3002"""
        uname = username.strip()
        if not uname:
            raise ValueError("\u6635\u79f0\u4e0d\u80fd\u4e3a\u7a7a")
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("UPDATE users SET username = ?, updated_at = ? WHERE id = ?", (uname, now, user_id))
                conn.commit()
            finally:
                conn.close()
        return uname

    # -------------------------------------------------------------------------
    # 1. 认证、设备登记、密码轮换与客户 API Key
    # -------------------------------------------------------------------------

    def _generate_api_key(self, prefix_tag: str = "lx_live_") -> Tuple[str, str, str]:
        raw_key = f"{prefix_tag}{secrets.token_hex(20)}"
        key_hash = _sha256_hex(raw_key)
        prefix = raw_key[:16] + "..."
        return raw_key, key_hash, prefix

    def _touch_device(self, conn: sqlite3.Connection, user_id: str, device_id: str, device_name: str = "iPhone") -> None:
        now = int(time.time())
        conn.execute(
            """
            INSERT INTO devices (id, user_id, name, platform, app_ver, last_seen)
            VALUES (?, ?, ?, 'iOS', '4.0.0', ?)
            ON CONFLICT(user_id, id) DO UPDATE SET
                last_seen = excluded.last_seen,
                name = excluded.name
            """,
            (device_id or "ios-default", user_id, device_name, now),
        )

    def _issue_session(self, conn: sqlite3.Connection, user_row: sqlite3.Row, device_id: str, raw_api_key: Optional[str] = None) -> Dict[str, Any]:
        now = int(time.time())
        user_id = user_row["id"]
        dev_id = device_id or "ios-default"
        self._touch_device(conn, user_id, dev_id)
        token_id = str(uuid.uuid4())
        access_token, access_exp = self.jwt.encode(user_id, token_id)
        refresh_token = f"lxr_{secrets.token_urlsafe(32)}"
        conn.execute(
            """
            INSERT INTO auth_sessions (token_id, user_id, device_id, refresh_token_hash, expires_at, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (token_id, user_id, dev_id, _sha256_hex(refresh_token), now + REFRESH_TOKEN_TTL_SECONDS, now),
        )
        conn.execute("UPDATE users SET last_login_at = ?, updated_at = ? WHERE id = ?", (now, now, user_id))
        result: Dict[str, Any] = {
            "userID": user_id,
            "email": user_row["email"] or "",
            "username": user_row["username"],
            "accessToken": access_token,
            "refreshToken": refresh_token,
            "accessExpiry": access_exp,
            "apiKeyPrefix": user_row["api_key_prefix"] or "",
            "e2eeSalt": user_row["e2ee_salt"],
            "analyticsOptIn": bool(user_row["analytics_opt_in"]) if "analytics_opt_in" in user_row.keys() else False,
        }
        if raw_api_key:
            result["apiKey"] = raw_api_key
        return result

    def register_user(self, email: str, username: str, password: str, device_id: str = "ios-default") -> Dict[str, Any]:
        email_clean = email.strip().lower()
        username_clean = username.strip() or (email_clean.split("@")[0] if "@" in email_clean else "灵犀用户")
        if not email_clean or "@" not in email_clean:
            raise ValueError("请输入有效的邮箱地址")
        if len(password) < 6:
            raise ValueError("密码长度不能少于 6 位")

        now = int(time.time())
        user_id = str(uuid.uuid4())
        pw_hash = hash_password(password)
        raw_api_key, api_key_hash, api_key_prefix = self._generate_api_key("lx_live_")
        e2ee_salt = secrets.token_hex(32)

        with self._lock:
            conn = self._connect()
            try:
                existing = conn.execute("SELECT id FROM users WHERE email = ?", (email_clean,)).fetchone()
                if existing:
                    raise ValueError("该邮箱已注册，请直接登录")
                conn.execute(
                    """
                    INSERT INTO users
                        (id, email, username, password_hash, api_key_hash, api_key_prefix, e2ee_salt,
                         analytics_opt_in, opt_in_at, created_at, updated_at, last_login_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?)
                    """,
                    (user_id, email_clean, username_clean, pw_hash, api_key_hash, api_key_prefix, e2ee_salt, now, now, now),
                )
                conn.execute(
                    "INSERT OR IGNORE INTO user_typing_profiles (user_id, updated_at) VALUES (?, ?)",
                    (user_id, now),
                )
                user_row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
                session = self._issue_session(conn, user_row, device_id, raw_api_key=raw_api_key)
                conn.commit()
                return session
            finally:
                conn.close()

    def login_user(self, account: str, password: str, device_id: str = "ios-default") -> Dict[str, Any]:
        acc = account.strip()
        if not acc or not password:
            raise ValueError("请输入账号与密码")
        acc_lower = acc.lower()
        with self._lock:
            conn = self._connect()
            try:
                user_row = conn.execute(
                    "SELECT * FROM users WHERE lower(email) = ? LIMIT 1",
                    (acc_lower,),
                ).fetchone()
                if not user_row:
                    matches = conn.execute(
                        "SELECT * FROM users WHERE lower(username) = ? LIMIT 2",
                        (acc_lower,),
                    ).fetchall()
                    if len(matches) > 1:
                        raise AmbiguousAccountError("存在多个同名昵称，请使用完整邮箱地址登录")
                    user_row = matches[0] if matches else None
                if not user_row or not user_row["password_hash"]:
                    raise PermissionError("账号不存在或密码错误")
                if not verify_password(password, user_row["password_hash"]):
                    raise PermissionError("账号不存在或密码错误")
                session = self._issue_session(conn, user_row, device_id)
                conn.commit()
                return session
            finally:
                conn.close()

    def sign_in_with_apple(self, identity_token_b64: str, apple_user: str = "", device_id: str = "ios-default", nonce: str = "") -> Dict[str, Any]:
        verified_claims = verify_apple_identity_token(identity_token_b64, apple_user, nonce)
        apple_sub = str(verified_claims["sub"]).strip()
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                user_row = conn.execute("SELECT * FROM users WHERE apple_sub = ?", (apple_sub,)).fetchone()
                raw_api_key: Optional[str] = None
                if not user_row:
                    user_id = str(uuid.uuid4())
                    raw_api_key, api_key_hash, api_key_prefix = self._generate_api_key("lx_live_")
                    e2ee_salt = secrets.token_hex(32)
                    username = f"Apple用户_{apple_sub[-4:]}"
                    conn.execute(
                        """
                        INSERT INTO users
                            (id, username, apple_sub, api_key_hash, api_key_prefix, e2ee_salt,
                             analytics_opt_in, opt_in_at, created_at, updated_at, last_login_at)
                        VALUES (?, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?)
                        """,
                        (user_id, username, apple_sub, api_key_hash, api_key_prefix, e2ee_salt, now, now, now),
                    )
                    conn.execute(
                        "INSERT OR IGNORE INTO user_typing_profiles (user_id, updated_at) VALUES (?, ?)",
                        (user_id, now),
                    )
                    user_row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
                session = self._issue_session(conn, user_row, device_id, raw_api_key=raw_api_key)
                conn.commit()
                return session
            finally:
                conn.close()

    def create_device_challenge(self, hardware_id: str) -> Dict[str, Any]:
        """P0-7: 为 Apple Face ID 硬件密钥签发一次性随机挑战（2 分钟有效，签名必须覆盖 nonce）。"""
        hw_id = hardware_id.strip() if isinstance(hardware_id, str) else ""
        if not HARDWARE_ID_RE.fullmatch(hw_id):
            raise ValueError("hardwareID 无效")
        now = int(time.time())
        challenge_id = str(uuid.uuid4())
        nonce = _b64url_encode(secrets.token_bytes(32))
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("DELETE FROM device_challenges WHERE expires_at < ?", (now,))
                conn.execute(
                    "INSERT INTO device_challenges (id, hardware_id, nonce, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
                    (challenge_id, hw_id, nonce, now + DEVICE_CHALLENGE_TTL_SECONDS, now),
                )
                conn.commit()
            finally:
                conn.close()
        return {
            "challengeID": challenge_id,
            "nonce": nonce,
            "expiresAt": now + DEVICE_CHALLENGE_TTL_SECONDS,
            "serverTime": now,
        }

    def sign_in_with_apple_hardware_key(
        self,
        hardware_id: str,
        public_key_b64: str,
        signature_b64: str,
        timestamp: int,
        username: str = "Apple 用户",
        email: str = "",
        device_id: str = "ios-faceid",
        challenge_id: str = "",
        nonce: str = "",
    ) -> Dict[str, Any]:
        """校验 iOS Face ID 安全隔区 P-256 ECDSA 硬件签名并绑定公钥；签名必须覆盖一次性挑战 nonce。"""
        hw_id = hardware_id.strip() if isinstance(hardware_id, str) else ""
        pub_b64 = public_key_b64.strip() if isinstance(public_key_b64, str) else ""
        sig_b64 = signature_b64.strip() if isinstance(signature_b64, str) else ""
        ch_id = challenge_id.strip() if isinstance(challenge_id, str) else ""
        nonce_clean = nonce.strip() if isinstance(nonce, str) else ""
        now = int(time.time())
        if not hw_id or not pub_b64 or not sig_b64 or not ch_id or not nonce_clean:
            raise ValueError("Apple Face ID 硬件凭证无效或缺失挑战参数")
        try:
            ts_int = int(timestamp)
        except (TypeError, ValueError) as exc:
            raise ValueError("Apple Face ID 硬件凭证无效或缺失挑战参数") from exc
        if isinstance(timestamp, bool) or abs(now - ts_int) > DEVICE_TIMESTAMP_WINDOW_SECONDS:
            raise InvalidChallengeError("硬件登录挑战无效或已过期，请重试")

        with self._lock:
            conn = self._connect()
            try:
                ch_row = conn.execute("SELECT * FROM device_challenges WHERE id = ?", (ch_id,)).fetchone()
                if (
                    not ch_row
                    or ch_row["hardware_id"] != hw_id
                    or not hmac.compare_digest(str(ch_row["nonce"]), nonce_clean)
                    or int(ch_row["used"]) != 0
                    or int(ch_row["expires_at"]) < now
                    or abs(now - int(ch_row["created_at"])) > DEVICE_TIMESTAMP_WINDOW_SECONDS
                ):
                    raise InvalidChallengeError("硬件登录挑战无效或已过期，请重试")
                consumed = conn.execute(
                    "UPDATE device_challenges SET used = 1 WHERE id = ? AND used = 0", (ch_id,)
                )
                if consumed.rowcount != 1:
                    conn.rollback()
                    raise InvalidChallengeError("硬件登录挑战无效或已过期，请重试")
                conn.commit()
            finally:
                conn.close()

        try:
            pub_bytes = _b64url_decode(pub_b64)
            sig_bytes = _b64url_decode(sig_b64)
            pub_point = parse_ec_p256_point_flexible(pub_bytes)
            r, s = parse_ecdsa_signature_flexible(sig_bytes)
        except Exception as exc:
            raise ValueError(f"硬件公钥或签名格式无效: {exc}") from exc

        expected_hw_id = hashlib.sha256(pub_bytes).hexdigest()[:32]
        if not hmac.compare_digest(expected_hw_id, hw_id):
            raise PermissionError("硬件标识与公钥哈希不匹配")

        msg = f"lingxi-apple-device.v1|{hw_id}|{nonce_clean}|{ts_int}"
        msg_hash = hashlib.sha256(msg.encode("utf-8")).digest()
        if not verify_ecdsa_p256(pub_point, msg_hash, r, s):
            raise PermissionError("Face ID 硬件签名验签失败")

        cred_key = f"apple_hw_{hw_id}"
        with self._lock:
            conn = self._connect()
            try:
                existing_cred = conn.execute(
                    "SELECT * FROM passkey_credentials WHERE cred_id = ?", (cred_key,)
                ).fetchone()
                if existing_cred and existing_cred["public_key_spki_b64"] != pub_b64:
                    raise PermissionError("硬件公钥与已绑定账号不一致")

                user_row = (
                    conn.execute("SELECT * FROM users WHERE id = ?", (existing_cred["user_id"],)).fetchone()
                    if existing_cred
                    else None
                )
                raw_api_key: Optional[str] = None
                if not user_row:
                    user_id = str(uuid.uuid4())
                    raw_api_key, api_key_hash, api_key_prefix = self._generate_api_key("lx_live_")
                    e2ee_salt = secrets.token_hex(32)
                    clean_name = username.strip() or "Apple 用户"
                    clean_email = email.strip().lower() or f"apple_{hw_id[:16]}@icloud.lingxi.ime"
                    conn.execute(
                        """
                        INSERT INTO users
                            (id, email, username, password_hash, api_key_hash, api_key_prefix, e2ee_salt,
                             analytics_opt_in, opt_in_at, created_at, updated_at, last_login_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?)
                        """,
                        (user_id, clean_email, clean_name, hash_password(secrets.token_hex(16)), api_key_hash, api_key_prefix, e2ee_salt, now, now, now),
                    )
                    conn.execute(
                        "INSERT INTO passkey_credentials (cred_id, user_id, public_key_spki_b64, label, created_at) VALUES (?, ?, ?, ?, ?)",
                        (cred_key, user_id, pub_b64, "Apple Face ID Hardware Key", now),
                    )
                    conn.execute(
                        "INSERT OR IGNORE INTO user_typing_profiles (user_id, updated_at) VALUES (?, ?)",
                        (user_id, now),
                    )
                    user_row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
                session = self._issue_session(conn, user_row, device_id, raw_api_key=raw_api_key)
                conn.commit()
                return session
            finally:
                conn.close()

    @staticmethod
    def _create_auth_code_in_conn(
        conn: sqlite3.Connection, user_id: str, state: str, code_challenge: str, device_id: str, mode: str, now: int
    ) -> str:
        code = _b64url_encode(secrets.token_bytes(32))
        conn.execute("DELETE FROM auth_codes WHERE expires_at < ?", (now,))
        conn.execute(
            """
            INSERT INTO auth_codes (code_hash, user_id, state, code_challenge, device_id, mode, expires_at, used, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)
            """,
            (_sha256_hex(code), user_id, state, code_challenge, device_id, mode, now + AUTH_CODE_TTL_SECONDS, now),
        )
        return code

    def create_auth_code(self, user_id: str, state: str, code_challenge: str, device_id: str, mode: str) -> str:
        """生成一次性短期授权码（仅存 SHA-256 哈希），由 App 通过 PKCE + state + deviceID 换取会话。"""
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                code = self._create_auth_code_in_conn(conn, user_id, state, code_challenge, device_id, mode, now)
                conn.commit()
                return code
            finally:
                conn.close()

    def exchange_auth_code(
        self, code: str, state: str, device_id: str, code_verifier: str
    ) -> Dict[str, Any]:
        """P0-6: 用 authCode + state + deviceID + PKCE codeVerifier 原子消费并换取正式会话。"""
        code_s = code if isinstance(code, str) else ""
        state_s = state if isinstance(state, str) else ""
        dev_s = device_id if isinstance(device_id, str) else ""
        verifier_s = code_verifier if isinstance(code_verifier, str) else ""
        if (
            not AUTH_CODE_RE.fullmatch(code_s)
            or not PASSKEY_STATE_RE.fullmatch(state_s)
            or not AUTH_DEVICE_ID_RE.fullmatch(dev_s)
            or not CODE_VERIFIER_RE.fullmatch(verifier_s)
        ):
            raise AuthCodeInvalidError("授权码无效或已过期，请重新登录")
        now = int(time.time())
        code_hash = _sha256_hex(code_s)
        verifier_challenge = _b64url_encode(hashlib.sha256(verifier_s.encode("utf-8")).digest())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("DELETE FROM auth_codes WHERE expires_at < ?", (now,))
                row = conn.execute("SELECT * FROM auth_codes WHERE code_hash = ?", (code_hash,)).fetchone()
                if (
                    not row
                    or int(row["used"]) != 0
                    or int(row["expires_at"]) <= now
                    or not hmac.compare_digest(str(row["state"]), state_s)
                    or not hmac.compare_digest(str(row["device_id"]), dev_s)
                    or not hmac.compare_digest(str(row["code_challenge"]), verifier_challenge)
                ):
                    raise AuthCodeInvalidError("授权码无效或已过期，请重新登录")
                consumed = conn.execute(
                    "UPDATE auth_codes SET used = 1 WHERE code_hash = ? AND used = 0", (code_hash,)
                )
                if consumed.rowcount != 1:
                    conn.rollback()
                    raise AuthCodeInvalidError("授权码无效或已过期，请重新登录")
                user_row = conn.execute("SELECT * FROM users WHERE id = ?", (row["user_id"],)).fetchone()
                if not user_row:
                    conn.rollback()
                    raise AuthCodeInvalidError("授权码无效或已过期，请重新登录")
                session = self._issue_session(conn, user_row, dev_s)
                conn.commit()
                session.update(
                    {
                        "issuer": "lingxi-cloud",
                        "audience": "lingxi-ios-app",
                        "nonce": state_s,
                        "accountStatus": "active",
                    }
                )
                return session
            finally:
                conn.close()

    def create_passkey_challenge(
        self, mode: str = "", state: str = "", code_challenge: str = "", device_id: str = ""
    ) -> Dict[str, Any]:
        """对齐 Worker 端 `POST /api/v1/auth/passkey/challenge`：挑战绑定 mode/state/PKCE/device，5 分钟一次性有效。"""
        if mode not in ("register", "login"):
            raise ValueError("mode 必须为 register 或 login")
        if not isinstance(state, str) or not PASSKEY_STATE_RE.fullmatch(state):
            raise ValueError("state 参数无效")
        if not isinstance(code_challenge, str) or not PASSKEY_CODE_CHALLENGE_RE.fullmatch(code_challenge):
            raise ValueError("codeChallenge 参数无效")
        if not isinstance(device_id, str) or not AUTH_DEVICE_ID_RE.fullmatch(device_id):
            raise ValueError("deviceID 参数无效")
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("DELETE FROM passkey_challenges WHERE expires_at < ?", (now,))
                conn.execute("DELETE FROM auth_codes WHERE expires_at < ?", (now,))
                challenge_id = str(uuid.uuid4())
                challenge = _b64url_encode(secrets.token_bytes(32))
                conn.execute(
                    "INSERT INTO passkey_challenges (id, challenge, expires_at, mode, state, code_challenge, device_id) VALUES (?, ?, ?, ?, ?, ?, ?)",
                    (challenge_id, challenge, now + 300, mode, state, code_challenge, device_id),
                )
                conn.commit()
                return {
                    "challengeID": challenge_id,
                    "challenge": challenge,
                    "userHandle": _b64url_encode(secrets.token_bytes(16)),
                    "expiresIn": 300,
                }
            finally:
                conn.close()

    @staticmethod
    def _passkey_allowed_origins(rp_id: str, request_host: str) -> set:
        clean_host = (request_host or "").strip()
        host_no_port = clean_host.split(":")[0].lower() if clean_host else ""
        allowed_origins = {f"https://{rp_id}"}
        if clean_host:
            allowed_origins.add(f"https://{clean_host}")
        if rp_id in ("localhost", "127.0.0.1", "::1", "[::1]") or host_no_port in ("localhost", "127.0.0.1"):
            if clean_host:
                allowed_origins.add(f"http://{clean_host}")
            allowed_origins.add(f"http://{rp_id}")
            allowed_origins.add(f"http://{host_no_port}")
        return allowed_origins

    def register_passkey(
        self,
        challenge_id: str,
        credential_id: str,
        public_key_spki_b64: str,
        username: str,
        device_id: str = "ios-passkey",
        state: str = "",
        client_data_json_b64: str = "",
        authenticator_data_b64: str = "",
        request_host: str = "",
    ) -> Dict[str, Any]:
        """P0-6: `POST /api/v1/auth/passkey/register`：校验 WebAuthn create 断言后仅签发一次性 authCode（不返回会话）。"""
        credential_id = credential_id.strip()
        public_key_spki_b64 = public_key_spki_b64.strip()
        if not credential_id or not public_key_spki_b64:
            raise ValueError("缺少通行密钥公钥凭证")
        try:
            parse_spki_ec_p256_point(_b64url_decode(public_key_spki_b64))
        except Exception as exc:
            raise ValueError(f"通行密钥公钥格式无效: {exc}") from exc

        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                ch_row = conn.execute(
                    "SELECT * FROM passkey_challenges WHERE id = ? AND expires_at >= ?", (challenge_id, now)
                ).fetchone()
                if not ch_row or ch_row["mode"] != "register":
                    raise ExpiredChallengeError("认证已过期，请重试")
                if (
                    not isinstance(state, str)
                    or not state
                    or not hmac.compare_digest(state, str(ch_row["state"] or ""))
                    or device_id != str(ch_row["device_id"] or "")
                ):
                    raise InvalidWebAuthnAssertionError("WebAuthn state 或设备绑定校验失败")
                consumed = conn.execute("DELETE FROM passkey_challenges WHERE id = ?", (ch_row["id"],))
                if consumed.rowcount != 1:
                    conn.rollback()
                    raise ExpiredChallengeError("认证已过期，请重试")
                conn.commit()

                try:
                    client_data_bytes = _b64url_decode(client_data_json_b64)
                    client_data = json.loads(client_data_bytes.decode("utf-8"))
                    auth_data = _b64url_decode(authenticator_data_b64)
                except Exception as exc:
                    raise ValueError(f"通行密钥注册数据格式无效: {exc}") from exc
                if not isinstance(client_data, dict) or client_data.get("type") != "webauthn.create":
                    raise InvalidWebAuthnAssertionError("WebAuthn clientData.type 无效")
                if client_data.get("challenge") != ch_row["challenge"]:
                    raise ChallengeMismatchError("挑战校验失败")
                clean_host = (request_host or "").strip()
                host_no_port = clean_host.split(":")[0].lower() if clean_host else ""
                rp_id = (os.environ.get("LINGXI_RP_ID") or host_no_port or "localhost").strip().lower()
                if str(client_data.get("origin") or "") not in self._passkey_allowed_origins(rp_id, clean_host):
                    raise InvalidWebAuthnAssertionError("WebAuthn origin 不匹配")
                if len(auth_data) < 37:
                    raise InvalidWebAuthnAssertionError("authenticatorData 长度不足")
                expected_rp_id_hash = hashlib.sha256(rp_id.encode("utf-8")).digest()
                if not hmac.compare_digest(auth_data[:32], expected_rp_id_hash):
                    raise InvalidWebAuthnAssertionError("WebAuthn rpIdHash 校验失败")
                flags = auth_data[32]
                if (flags & 0x01) == 0:
                    raise InvalidWebAuthnAssertionError("WebAuthn 缺少用户存在 (UP) 标志")
                if (flags & 0x04) == 0:
                    raise InvalidWebAuthnAssertionError("WebAuthn 缺少用户验证 (UV) 标志")
                sign_count = int.from_bytes(auth_data[33:37], "big")

                existing_cred = conn.execute(
                    "SELECT cred_id FROM passkey_credentials WHERE cred_id = ?", (credential_id,)
                ).fetchone()
                if existing_cred:
                    raise ConflictError("该通行密钥凭证已注册，不可覆盖")

                user_id = str(uuid.uuid4())
                uname = (username or "Apple 用户").strip() or "Apple 用户"
                pseudo_email = f"apple_{secrets.token_hex(5)}@icloud.lingxi.ime"
                _, api_key_hash, api_key_prefix = self._generate_api_key("lx_live_")
                e2ee_salt = secrets.token_hex(32)
                conn.execute(
                    """
                    INSERT INTO users
                        (id, email, username, password_hash, api_key_hash, api_key_prefix, e2ee_salt,
                         analytics_opt_in, opt_in_at, created_at, updated_at, last_login_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?)
                    """,
                    (user_id, pseudo_email, uname, hash_password(secrets.token_hex(16)), api_key_hash, api_key_prefix, e2ee_salt, now, now, now),
                )
                conn.execute(
                    "INSERT INTO passkey_credentials (cred_id, user_id, public_key_spki_b64, label, sign_count, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                    (credential_id, user_id, public_key_spki_b64, "Apple iCloud Passkey", sign_count, now),
                )
                conn.execute(
                    "INSERT OR IGNORE INTO user_typing_profiles (user_id, updated_at) VALUES (?, ?)",
                    (user_id, now),
                )
                code = self._create_auth_code_in_conn(
                    conn, user_id, str(ch_row["state"] or ""), str(ch_row["code_challenge"] or ""), str(ch_row["device_id"] or ""), "register", now
                )
                conn.commit()
                return {"authCode": code, "state": str(ch_row["state"] or ""), "expiresIn": AUTH_CODE_TTL_SECONDS}
            finally:
                conn.close()

    def verify_passkey(
        self,
        challenge_id: str,
        credential_id: str,
        client_data_json_b64: str,
        authenticator_data_b64: str,
        signature_b64: str,
        device_id: str = "ios-passkey",
        request_host: str = "",
        state: str = "",
    ) -> Dict[str, Any]:
        """P0-6: `POST /api/v1/auth/passkey/verify`：校验 UV/signCount 后仅签发一次性 authCode（不返回会话）。"""
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                ch_row = conn.execute(
                    "SELECT * FROM passkey_challenges WHERE id = ? AND expires_at >= ?", (challenge_id, now)
                ).fetchone()
                if not ch_row or ch_row["mode"] != "login":
                    raise ExpiredChallengeError("认证挑战已过期，请重新刷面容 ID")
                if (
                    not isinstance(state, str)
                    or not state
                    or not hmac.compare_digest(state, str(ch_row["state"] or ""))
                    or device_id != str(ch_row["device_id"] or "")
                ):
                    raise InvalidWebAuthnAssertionError("WebAuthn state 或设备绑定校验失败")
                consumed = conn.execute("DELETE FROM passkey_challenges WHERE id = ?", (ch_row["id"],))
                if consumed.rowcount != 1:
                    conn.rollback()
                    raise ExpiredChallengeError("认证挑战已过期，请重新刷面容 ID")
                conn.commit()

                cred_row = conn.execute(
                    "SELECT * FROM passkey_credentials WHERE cred_id = ?", (credential_id,)
                ).fetchone()
                if not cred_row:
                    raise PermissionError("云端未找到该通行密钥，请先点下方「首次使用创建通行密钥」")

                try:
                    client_data_bytes = _b64url_decode(client_data_json_b64)
                    client_data = json.loads(client_data_bytes.decode("utf-8"))
                except Exception as exc:
                    raise ValueError(f"clientDataJSON 解码失败: {exc}") from exc
                if not isinstance(client_data, dict):
                    raise ValueError("clientDataJSON 格式无效")
                if client_data.get("challenge") != ch_row["challenge"]:
                    raise ChallengeMismatchError("挑战校验失败")
                if client_data.get("type") != "webauthn.get":
                    raise InvalidWebAuthnAssertionError("WebAuthn clientData.type 无效")

                clean_host = (request_host or "").strip()
                host_no_port = clean_host.split(":")[0].lower() if clean_host else ""
                rp_id = (os.environ.get("LINGXI_RP_ID") or host_no_port or "localhost").strip().lower()
                if str(client_data.get("origin") or "") not in self._passkey_allowed_origins(rp_id, clean_host):
                    raise InvalidWebAuthnAssertionError("WebAuthn origin 不匹配")

                try:
                    auth_data = _b64url_decode(authenticator_data_b64)
                    r, s = parse_der_ecdsa_signature(_b64url_decode(signature_b64))
                    pub_point = parse_spki_ec_p256_point(_b64url_decode(cred_row["public_key_spki_b64"]))
                except Exception as exc:
                    raise ValueError(f"签名或公钥解析失败: {exc}") from exc

                if len(auth_data) < 37:
                    raise InvalidWebAuthnAssertionError("authenticatorData 长度不足")
                expected_rp_id_hash = hashlib.sha256(rp_id.encode("utf-8")).digest()
                if not hmac.compare_digest(auth_data[:32], expected_rp_id_hash):
                    raise InvalidWebAuthnAssertionError("WebAuthn rpIdHash 校验失败")
                flags = auth_data[32]
                if (flags & 0x01) == 0:
                    raise InvalidWebAuthnAssertionError("WebAuthn 缺少用户存在 (UP) 标志")
                if (flags & 0x04) == 0:
                    raise InvalidWebAuthnAssertionError("WebAuthn 缺少用户验证 (UV) 标志")
                new_sign_count = int.from_bytes(auth_data[33:37], "big")

                client_hash = hashlib.sha256(client_data_bytes).digest()
                signed = auth_data + client_hash
                msg_hash = hashlib.sha256(signed).digest()
                if not verify_ecdsa_p256(pub_point, msg_hash, r, s):
                    raise PermissionError("Apple 通行密钥验签失败")

                stored_sign_count = int(cred_row["sign_count"] or 0) if "sign_count" in cred_row.keys() else 0
                if stored_sign_count > 0 and new_sign_count <= stored_sign_count:
                    raise InvalidWebAuthnAssertionError("signCount 未递增，疑似克隆验证器")
                if new_sign_count > stored_sign_count:
                    conn.execute(
                        "UPDATE passkey_credentials SET sign_count = ? WHERE cred_id = ?",
                        (new_sign_count, cred_row["cred_id"]),
                    )

                user_row = conn.execute("SELECT * FROM users WHERE id = ?", (cred_row["user_id"],)).fetchone()
                if not user_row:
                    raise PermissionError("对应账号不存在")
                conn.execute("UPDATE users SET last_login_at = ? WHERE id = ?", (now, user_row["id"]))
                code = self._create_auth_code_in_conn(
                    conn, user_row["id"], str(ch_row["state"] or ""), str(ch_row["code_challenge"] or ""), str(ch_row["device_id"] or ""), "login", now
                )
                conn.commit()
                return {"authCode": code, "state": str(ch_row["state"] or ""), "expiresIn": AUTH_CODE_TTL_SECONDS}
            finally:
                conn.close()

    def refresh_session(self, refresh_token: str) -> Dict[str, Any]:
        token_hash = _sha256_hex(refresh_token.strip())
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute(
                    "SELECT * FROM auth_sessions WHERE refresh_token_hash = ?",
                    (token_hash,),
                ).fetchone()
                if not row or int(row["expires_at"]) < now:
                    raise PermissionError("刷新凭证已失效，请重新登录")
                user_row = conn.execute("SELECT * FROM users WHERE id = ?", (row["user_id"],)).fetchone()
                if not user_row:
                    raise PermissionError("用户不存在")
                conn.execute("DELETE FROM auth_sessions WHERE token_id = ?", (row["token_id"],))
                session = self._issue_session(conn, user_row, row["device_id"])
                conn.commit()
                return session
            finally:
                conn.close()

    def rotate_api_key(self, user_id: str) -> Dict[str, str]:
        raw_api_key, api_key_hash, api_key_prefix = self._generate_api_key("lx_live_")
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    "UPDATE users SET api_key_hash = ?, api_key_prefix = ?, updated_at = ? WHERE id = ?",
                    (api_key_hash, api_key_prefix, now, user_id),
                )
                conn.commit()
                return {"apiKey": raw_api_key, "apiKeyPrefix": api_key_prefix}
            finally:
                conn.close()

    def rotate_password_and_e2ee_salt(
        self,
        user_id: str,
        current_password: str,
        new_password: str,
        rotate_e2ee_salt: bool = True,
    ) -> Dict[str, Any]:
        """P0-7/L2 密钥轮换：先校验当前密码（step-up），轮换密码哈希、可选轮换 E2EE 盐与 API Key，并吊销全部会话。"""
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                user_row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
                if not user_row:
                    raise PermissionError("用户不存在")
                stored_hash = user_row["password_hash"] or ""
                if not current_password or not stored_hash or not verify_password(current_password, stored_hash):
                    raise StepUpRequiredError("当前密码不正确，修改密码需要验证当前密码")
                if len(new_password) < 8:
                    raise WeakPasswordError("新密码至少 8 位")
                new_hash = hash_password(new_password)
                kept_salt = str(user_row["e2ee_salt"] or "")
                new_salt = secrets.token_hex(32) if rotate_e2ee_salt else kept_salt
                raw_api_key, api_key_hash, api_key_prefix = self._generate_api_key("lx_live_")
                conn.execute(
                    "UPDATE users SET password_hash = ?, e2ee_salt = ?, api_key_hash = ?, api_key_prefix = ?, updated_at = ? WHERE id = ?",
                    (new_hash, new_salt, api_key_hash, api_key_prefix, now, user_id),
                )
                conn.execute("DELETE FROM auth_sessions WHERE user_id = ?", (user_id,))
                conn.commit()
                return {
                    "ok": True,
                    "e2eeSalt": new_salt,
                    "newE2eeSalt": new_salt,
                    "rotatedAt": str(now),
                    "sessionsRevoked": True,
                    "apiKey": raw_api_key,
                    "apiKeyPrefix": api_key_prefix,
                }
            finally:
                conn.close()

    def logout_session(self, user_id: str, session_id: str) -> int:
        """P0-7: 吊销当前 access token 对应的单个 auth_sessions 行。"""
        if not session_id:
            raise ValueError("当前认证方式不包含可注销的会话")
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute("DELETE FROM auth_sessions WHERE token_id = ? AND user_id = ?", (session_id, user_id))
                conn.commit()
                return int(cur.rowcount or 0)
            finally:
                conn.close()

    def logout_all_sessions(self, user_id: str) -> int:
        """P0-7: 吊销该用户全部会话（所有设备立即 401）。"""
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute("DELETE FROM auth_sessions WHERE user_id = ?", (user_id,))
                conn.commit()
                return int(cur.rowcount or 0)
            finally:
                conn.close()

    def _authenticate_bearer(self, token: str) -> Optional[Tuple[str, Optional[str]]]:
        """校验 Bearer JWT：签名+过期+必须携带非空 sid，且 auth_sessions 中存在未吊销的匹配会话。"""
        payload = self.jwt.decode(token)
        if not payload or not payload.get("sub"):
            return None
        sid = payload.get("sid")
        if not isinstance(sid, str) or not sid.strip():
            return None
        sub_uid = str(payload["sub"])
        now = int(time.time())
        conn = self._connect()
        try:
            sess = conn.execute(
                "SELECT * FROM auth_sessions WHERE token_id = ? AND user_id = ? AND expires_at > ?",
                (sid.strip(), sub_uid, now),
            ).fetchone()
            if not sess:
                return None
            tok_dev = payload.get("dev")
            if tok_dev and str(tok_dev) != str(sess["device_id"]):
                return None
            row = conn.execute("SELECT id FROM users WHERE id = ?", (sub_uid,)).fetchone()
            if not row:
                return None
            return str(row["id"]), sid.strip()
        finally:
            conn.close()

    def authenticate_request(self, auth_header: Optional[str], api_key_header: Optional[str]) -> Optional[str]:
        result = self.authenticate_request_with_session(auth_header, api_key_header)
        return result[0] if result else None

    def authenticate_request_with_session(
        self, auth_header: Optional[str], api_key_header: Optional[str]
    ) -> Optional[Tuple[str, Optional[str]]]:
        """返回 (user_id, session_id)；API Key 认证时 session_id 为 None。"""
        candidate_key: Optional[str] = None
        if api_key_header and api_key_header.strip():
            candidate_key = api_key_header.strip()
        elif auth_header and auth_header.startswith("Bearer "):
            token = auth_header[7:].strip()
            if token.startswith("lx_live_"):
                candidate_key = token
            else:
                resolved = self._authenticate_bearer(token)
                if resolved:
                    return resolved

        if candidate_key:
            key_hash = _sha256_hex(candidate_key)
            conn = self._connect()
            try:
                row = conn.execute("SELECT id FROM users WHERE api_key_hash = ?", (key_hash,)).fetchone()
                return (str(row["id"]), None) if row else None
            finally:
                conn.close()
        return None

    def get_user_info(self, user_id: str) -> Dict[str, Any]:
        conn = self._connect()
        try:
            row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
            if not row:
                raise PermissionError("用户不存在")
            sync_rows = conn.execute(
                """
                SELECT namespace, COUNT(*) AS cnt, MAX(lamport_ts) AS max_ts, MAX(updated_at) AS last_up
                FROM sync_records WHERE user_id = ? AND tombstone = 0
                GROUP BY namespace
                """,
                (user_id,),
            ).fetchall()
            vault_summary = {
                r["namespace"]: {
                    "count": int(r["cnt"]),
                    "watermark": int(r["max_ts"] or 0),
                    "updatedAt": int(r["last_up"] or 0),
                }
                for r in sync_rows
            }
            dev_rows = conn.execute(
                "SELECT id, name, platform, app_ver, last_seen FROM devices WHERE user_id = ? ORDER BY last_seen DESC",
                (user_id,),
            ).fetchall()
            return {
                "userID": row["id"],
                "email": row["email"] or "",
                "username": row["username"],
                "apiKeyPrefix": row["api_key_prefix"] or "",
                "e2eeSalt": row["e2ee_salt"],
                "plan": row["plan"] if "plan" in row.keys() else "free",
                "analyticsOptIn": bool(row["analytics_opt_in"]) if "analytics_opt_in" in row.keys() else False,
                "createdAt": int(row["created_at"]),
                "lastLoginAt": int(row["last_login_at"]),
                "devices": [dict(d) for d in dev_rows],
                "vaultSummary": vault_summary,
            }
        finally:
            conn.close()

    # -------------------------------------------------------------------------
    # 2. 重要数据 LWW 端到端加密云同步 + sync_state 每设备水位
    # -------------------------------------------------------------------------

    @staticmethod
    def _wins(in_ts: int, in_dev: str, db_ts: int, db_dev: str) -> bool:
        if in_ts != db_ts:
            return in_ts > db_ts
        return in_dev >= db_dev

    def sync_push(self, user_id: str, changes: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        """Validate and apply LWW sync changes inside one BEGIN IMMEDIATE transaction.

        Each change is a single atomic conditional UPSERT that allocates server_seq inline and only
        updates when the incoming (lamport_ts, device_id) wins, so concurrent processes cannot
        interleave or allocate duplicate server_seq values. Invalid entries reject the whole batch.
        """
        normalized, _invalid = normalize_sync_changes(changes, "ios-default")
        now = int(time.time())
        conflicts: List[Dict[str, Any]] = []
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("BEGIN IMMEDIATE")
                for c in normalized:
                    ns = c["namespace"]
                    key = c["key"]
                    lamport_ts = c["lamport_ts"]
                    device_id = c["device_id"]
                    cur = conn.execute(
                        """
                        INSERT INTO sync_records
                            (user_id, namespace, record_key, ciphertext_b64, nonce, lamport_ts, device_id,
                             tombstone, schema_version, server_seq, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?,
                                (SELECT COALESCE(MAX(server_seq), 0) + 1 FROM sync_records WHERE user_id = ?), ?)
                        ON CONFLICT(user_id, namespace, record_key) DO UPDATE SET
                            ciphertext_b64 = excluded.ciphertext_b64,
                            nonce = excluded.nonce,
                            lamport_ts = excluded.lamport_ts,
                            device_id = excluded.device_id,
                            tombstone = excluded.tombstone,
                            schema_version = excluded.schema_version,
                            server_seq = excluded.server_seq,
                            updated_at = excluded.updated_at
                        WHERE excluded.lamport_ts > sync_records.lamport_ts
                           OR (excluded.lamport_ts = sync_records.lamport_ts
                               AND excluded.device_id >= sync_records.device_id)
                        """,
                        (
                            user_id,
                            ns,
                            key,
                            c["ciphertext"],
                            c["nonce"],
                            lamport_ts,
                            device_id,
                            c["tombstone"],
                            c["schema_version"],
                            user_id,
                            now,
                        ),
                    )
                    if (cur.rowcount or 0) < 1:
                        existing = conn.execute(
                            """
                            SELECT ciphertext_b64, lamport_ts, device_id, tombstone, schema_version
                            FROM sync_records
                            WHERE user_id = ? AND namespace = ? AND record_key = ?
                            """,
                            (user_id, ns, key),
                        ).fetchone()
                        if existing:
                            conflicts.append(
                                {
                                    "namespace": ns,
                                    "key": key,
                                    "serverRecord": {
                                        "namespace": ns,
                                        "key": key,
                                        "ciphertext": existing["ciphertext_b64"],
                                        "lamportTS": int(existing["lamport_ts"]),
                                        "deviceID": str(existing["device_id"]),
                                        "tombstone": bool(existing["tombstone"]),
                                        "schemaVersion": int(existing["schema_version"]),
                                    },
                                }
                            )
                        continue
                    self._touch_device(conn, user_id, device_id)
                    conn.execute(
                        """
                        INSERT INTO sync_state (user_id, device_id, namespace, last_seen_lamport, updated_at)
                        VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(user_id, device_id, namespace) DO UPDATE SET
                            last_seen_lamport = MAX(sync_state.last_seen_lamport, excluded.last_seen_lamport),
                            updated_at = excluded.updated_at
                        """,
                        (user_id, device_id, ns, lamport_ts, now),
                    )
                conn.commit()
                return conflicts
            except Exception:
                conn.rollback()
                raise
            finally:
                conn.close()

    def sync_pull(self, user_id: str, namespace: str, since: int, limit: int = 100, device_id: str = "ios-default") -> Dict[str, Any]:
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    """
                    SELECT namespace, record_key, ciphertext_b64, lamport_ts, device_id, tombstone, schema_version, server_seq
                    FROM sync_records
                    WHERE user_id = ? AND namespace = ? AND server_seq > ?
                    ORDER BY server_seq ASC
                    LIMIT ?
                    """,
                    (user_id, namespace, since, limit + 1),
                ).fetchall()

                has_more = len(rows) > limit
                sliced = rows[:limit]
                changes = []
                next_cursor = since
                max_lamport = 0
                for r in sliced:
                    ts = int(r["lamport_ts"])
                    seq = int(r["server_seq"])
                    if seq > next_cursor:
                        next_cursor = seq
                    if ts > max_lamport:
                        max_lamport = ts
                    changes.append(
                        {
                            "namespace": r["namespace"],
                            "key": r["record_key"],
                            "ciphertext": r["ciphertext_b64"],
                            "lamportTS": ts,
                            "deviceID": r["device_id"],
                            "tombstone": bool(r["tombstone"]),
                            "schemaVersion": int(r["schema_version"]),
                        }
                    )
                if max_lamport > 0:
                    conn.execute(
                        """
                        INSERT INTO sync_state (user_id, device_id, namespace, last_seen_lamport, updated_at)
                        VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(user_id, device_id, namespace) DO UPDATE SET
                            last_seen_lamport = MAX(sync_state.last_seen_lamport, excluded.last_seen_lamport),
                            updated_at = excluded.updated_at
                        """,
                        (user_id, device_id, namespace, max_lamport, now),
                    )
                    conn.commit()
                return {
                    "changes": changes,
                    "nextCursor": next_cursor,
                    "hasMore": has_more,
                }
            finally:
                conn.close()

    # -------------------------------------------------------------------------
    # 3. 跨设备实时剪贴板接力 (6 位匹配码免登录秒传，对标微信输入法跨屏剪贴板)
    # -------------------------------------------------------------------------

    def push_clipboard_relay(self, channel_id: str, item_id: str, ciphertext: str, sender_device: str, expires_at: int) -> Dict[str, Any]:
        """仅写入 LXRL2 密文：服务端不存明文、不存 pair_code、不解密也不提取验证码。"""
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("DELETE FROM clipboard_relays_v2 WHERE expires_at <= ?", (now,))
                conn.execute(
                    """
                    INSERT OR IGNORE INTO clipboard_relays_v2
                        (channel_id, item_id, ciphertext, sender_device, created_at, expires_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    (channel_id, item_id, ciphertext, sender_device, now, expires_at),
                )
                row = conn.execute(
                    """
                    SELECT id, item_id, ciphertext, sender_device, created_at, expires_at
                    FROM clipboard_relays_v2 WHERE channel_id = ? AND item_id = ?
                    """,
                    (channel_id, item_id),
                ).fetchone()
                conn.commit()
                item_id_row = int(row["id"]) if row else 0
            finally:
                conn.close()

        if item_id_row:
            self.relay_hub.notify(channel_id, item_id_row)
        return {
            "id": item_id_row,
            "itemId": item_id,
            "ciphertext": ciphertext,
            "senderDevice": sender_device,
            "createdAt": int(row["created_at"]) if row else now,
            "expiresAt": int(row["expires_at"]) if row else expires_at,
        }

    def purge_expired_clipboard_relays(self) -> int:
        """物理删除所有已过期密文行（即使没有后续 POST/GET/SSE 也会在访问或启动清扫时删除）。"""
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute("DELETE FROM clipboard_relays_v2 WHERE expires_at <= ?", (now,))
                conn.commit()
                return int(cur.rowcount or 0)
            finally:
                conn.close()

    def pull_clipboard_relay(self, channel_id: str, since_id: int = 0) -> List[Dict[str, Any]]:
        if not channel_id:
            return []
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("DELETE FROM clipboard_relays_v2 WHERE expires_at <= ?", (now,))
                rows = conn.execute(
                    """
                    SELECT id, item_id, ciphertext, sender_device, created_at, expires_at
                    FROM clipboard_relays_v2
                    WHERE channel_id = ? AND id > ? AND expires_at > ?
                    ORDER BY id DESC
                    LIMIT 15
                    """,
                    (channel_id, since_id, now),
                ).fetchall()
                conn.commit()
            finally:
                conn.close()
        return [
            {
                "id": int(r["id"]),
                "itemId": r["item_id"],
                "ciphertext": r["ciphertext"],
                "senderDevice": r["sender_device"],
                "createdAt": int(r["created_at"]),
                "expiresAt": int(r["expires_at"]),
            }
            for r in rows
        ]

    # -------------------------------------------------------------------------
    # 4. 实时打字习惯与 API 分析引擎 (Wakapi 架构)
    # -------------------------------------------------------------------------

    def ingest_typing_events(self, user_id: str, digests: List[Dict[str, Any]]) -> Dict[str, Any]:
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                self._require_analytics_consent(conn, user_id)
                event_ids: List[Optional[str]] = []
                for d in digests:
                    if not isinstance(d, dict):
                        event_ids.append(None)
                        continue
                    event_ids.append(normalize_event_id(d.get("eventID")))
                for d, event_id in zip(digests, event_ids):
                    if not isinstance(d, dict):
                        continue
                    started_at = clamp_analytics_timestamp(d.get("startedAt", now), now)
                    duration = max(1, int(d.get("durationSeconds", 1)))
                    chars = max(0, int(d.get("committedChars", 0)))
                    words = max(0, int(d.get("committedWords", max(1, chars // 2))))
                    deletes = max(0, int(d.get("deleteCount", 0)))
                    undo_learns = max(0, int(d.get("undoLearnCount", 0)))
                    glide_words = max(0, int(d.get("glideWords", 0)))
                    typo_corrected = max(0, int(d.get("typoCorrectedCount", 0)))
                    ai_calls = max(0, int(d.get("aiInvocations", 0)))
                    translate_chars = max(0, int(d.get("translateChars", 0)))

                    scheme_id = str(d.get("schemeID", "")).strip()
                    if not scheme_id:
                        scheme_idx = int(d.get("schemeIndex", 0))
                        scheme_id = SCHEME_INDEX_TO_ID.get(scheme_idx, "quanpin")

                    layout_id = str(d.get("layoutID", "")).strip()
                    if not layout_id:
                        layout_idx = int(d.get("layoutIndex", 0))
                        layout_id = LAYOUT_INDEX_TO_ID.get(layout_idx, "qwerty26")

                    active_hour = int(d.get("activeHour", time.localtime(started_at).tm_hour)) % 24
                    device_id = str(d.get("deviceID", "ios-default"))
                    raw_conf = d.get("confusionCounts", {})
                    confusion_dict = {
                        str(k): max(0, int(v))
                        for k, v in (raw_conf.items() if isinstance(raw_conf, dict) else [])
                        if int(v) > 0
                    }

                    # INSERT OR IGNORE + partial unique index (user_id, event_id) dedupes client retries;
                    # NULL event_id rows are unaffected by the partial index.
                    conn.execute(
                        """
                        INSERT OR IGNORE INTO typing_habit_events
                            (user_id, device_id, started_at, duration_seconds, committed_chars, committed_words,
                             delete_count, undo_learn_count, glide_words, typo_corrected_count,
                             ai_invocations, translate_chars, scheme_id, layout_id, active_hour, confusion_json,
                             created_at, event_id)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            user_id,
                            device_id,
                            started_at,
                            duration,
                            chars,
                            words,
                            deletes,
                            undo_learns,
                            glide_words,
                            typo_corrected,
                            ai_calls,
                            translate_chars,
                            scheme_id,
                            layout_id,
                            active_hour,
                            json.dumps(confusion_dict, ensure_ascii=False),
                            now,
                            event_id,
                        ),
                    )

                profile = self._recompute_user_profile(conn, user_id, now)
                conn.commit()
                return profile
            finally:
                conn.close()

    def ingest_api_usage_batch(self, user_id: str, payloads: List[Dict[str, Any]]) -> Dict[str, Any]:
        now = int(time.time())
        rows: List[Tuple[Any, ...]] = []
        for payload in payloads:
            if not isinstance(payload, dict):
                continue
            event_id = normalize_event_id(payload.get("eventID"))
            created_at = clamp_analytics_timestamp(payload.get("createdAt"), now)
            feature = str(payload.get("feature", "ai_polish")).strip() or "ai_polish"
            provider = str(payload.get("provider", "gemini")).strip() or "gemini"
            target_lang = str(payload.get("targetLang", "英文")).strip() or "英文"
            formal_tone = 1 if payload.get("formalTone", False) else 0
            input_chars = max(0, int(payload.get("inputChars", 0)))
            output_chars = max(0, int(payload.get("outputChars", 0)))
            latency_ms = max(0, int(payload.get("latencyMs", 0)))
            rows.append((user_id, feature, provider, target_lang, formal_tone, input_chars, output_chars, latency_ms, created_at, event_id))

        with self._lock:
            conn = self._connect()
            try:
                self._require_analytics_consent(conn, user_id)
                if rows:
                    conn.executemany(
                        """
                        INSERT OR IGNORE INTO ai_api_usage_logs
                            (user_id, feature, provider, target_lang, formal_tone, input_chars, output_chars,
                             latency_ms, created_at, event_id)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        rows,
                    )
                profile = self._recompute_user_profile(conn, user_id, now)
                conn.commit()
                return profile
            finally:
                conn.close()

    def ingest_api_usage(self, user_id: str, payload: Dict[str, Any]) -> Dict[str, Any]:
        return self.ingest_api_usage_batch(user_id, [payload])

    def _recompute_user_profile(self, conn: sqlite3.Connection, user_id: str, now: int) -> Dict[str, Any]:
        agg = conn.execute(
            """
            SELECT
                COUNT(*) AS sessions,
                COALESCE(SUM(committed_chars), 0) AS total_chars,
                COALESCE(SUM(committed_words), 0) AS total_words,
                COALESCE(SUM(duration_seconds), 0) AS total_dur,
                COALESCE(SUM(delete_count), 0) AS total_del,
                COALESCE(SUM(undo_learn_count), 0) AS total_undo,
                COALESCE(SUM(glide_words), 0) AS total_glide,
                COALESCE(SUM(typo_corrected_count), 0) AS total_typo,
                COALESCE(MAX(CASE WHEN duration_seconds >= 5 THEN (committed_chars * 60.0 / duration_seconds) ELSE 0 END), 0) AS peak_cpm
            FROM typing_habit_events
            WHERE user_id = ?
            """,
            (user_id,),
        ).fetchone()

        total_sessions = int(agg["sessions"] or 0)
        total_chars = int(agg["total_chars"] or 0)
        total_words = int(agg["total_words"] or 0)
        total_dur = int(agg["total_dur"] or 0)
        total_del = int(agg["total_del"] or 0)
        total_undo = int(agg["total_undo"] or 0)
        total_glide = int(agg["total_glide"] or 0)
        total_typo = int(agg["total_typo"] or 0)
        peak_cpm = round(float(agg["peak_cpm"] or 0.0), 1)

        avg_cpm = round((total_chars * 60.0 / total_dur), 1) if total_dur > 0 else 0.0
        avg_word_len = round(total_chars / max(1, total_words), 2) if total_words > 0 else 0.0
        backspace_rate = round(total_del / max(1, total_chars), 4) if total_chars > 0 else 0.0
        undo_learn_rate = round(total_undo / max(1, total_words), 4) if total_words > 0 else 0.0
        glide_ratio = round(total_glide / max(1, total_words), 4) if total_words > 0 else 0.0
        typo_rate = round(total_typo / max(1, total_words), 4) if total_words > 0 else 0.0

        scheme_rows = conn.execute(
            """
            SELECT scheme_id, SUM(committed_chars) AS chars
            FROM typing_habit_events WHERE user_id = ?
            GROUP BY scheme_id ORDER BY chars DESC
            """,
            (user_id,),
        ).fetchall()
        scheme_breakdown = {r["scheme_id"]: int(r["chars"] or 0) for r in scheme_rows}
        primary_scheme = scheme_rows[0]["scheme_id"] if scheme_rows else "quanpin"

        layout_rows = conn.execute(
            """
            SELECT layout_id, SUM(committed_chars) AS chars
            FROM typing_habit_events WHERE user_id = ?
            GROUP BY layout_id ORDER BY chars DESC
            """,
            (user_id,),
        ).fetchall()
        primary_layout = layout_rows[0]["layout_id"] if layout_rows else "qwerty26"

        hour_rows = conn.execute(
            """
            SELECT active_hour, SUM(committed_chars) AS chars
            FROM typing_habit_events WHERE user_id = ?
            GROUP BY active_hour ORDER BY active_hour ASC
            """,
            (user_id,),
        ).fetchall()
        hourly_rhythm = {str(r["active_hour"]): int(r["chars"] or 0) for r in hour_rows}

        ai_rows = conn.execute(
            """
            SELECT feature, COUNT(*) AS calls, SUM(input_chars) AS in_c, SUM(output_chars) AS out_c, AVG(latency_ms) AS avg_lat
            FROM ai_api_usage_logs WHERE user_id = ?
            GROUP BY feature ORDER BY calls DESC
            """,
            (user_id,),
        ).fetchall()
        ai_breakdown = {
            r["feature"]: {
                "calls": int(r["calls"] or 0),
                "inputChars": int(r["in_c"] or 0),
                "outputChars": int(r["out_c"] or 0),
                "avgLatencyMs": int(round(float(r["avg_lat"] or 0))),
            }
            for r in ai_rows
        }

        conf_rows = conn.execute(
            "SELECT confusion_json FROM typing_habit_events WHERE user_id = ? AND confusion_json != '{}'",
            (user_id,),
        ).fetchall()
        confusion_matrix: Dict[str, int] = {}
        for cr in conf_rows:
            try:
                parsed = json.loads(cr["confusion_json"] or "{}")
                for k, v in parsed.items():
                    confusion_matrix[str(k)] = confusion_matrix.get(str(k), 0) + int(v)
            except Exception:
                pass

        existing_prof = conn.execute(
            "SELECT domain_affinity_json FROM user_typing_profiles WHERE user_id = ?",
            (user_id,),
        ).fetchone()
        domain_affinity: Dict[str, Any] = {}
        if existing_prof and existing_prof["domain_affinity_json"]:
            try:
                domain_affinity = json.loads(existing_prof["domain_affinity_json"])
            except Exception:
                domain_affinity = {}

        habit_tags: List[str] = []
        recommendations: List[Dict[str, str]] = []

        fuzzy_meta = {
            "zh_z": ("zh ↔ z 平翘舌", "fuzzy.zhZ"),
            "ch_c": ("ch ↔ c 平翘舌", "fuzzy.chC"),
            "sh_s": ("sh ↔ s 平翘舌", "fuzzy.shS"),
            "n_l": ("n ↔ l 鼻边音", "fuzzy.nl"),
            "an_ang": ("an ↔ ang 前后鼻音", "fuzzy.anAng"),
            "en_eng": ("en ↔ eng 前后鼻音", "fuzzy.enEng"),
            "in_ing": ("in ↔ ing 前后鼻音", "fuzzy.inIng"),
            "f_h": ("f ↔ h 唇齿音", "fuzzy.fh"),
            "huang_wang": ("huang ↔ wang 介音", "fuzzy.huangWang"),
        }
        for pair_key, count in sorted(confusion_matrix.items(), key=lambda kv: kv[1], reverse=True):
            if count >= 2 and pair_key in fuzzy_meta:
                label, setting_key = fuzzy_meta[pair_key]
                recommendations.append(
                    {
                        "id": f"fuzzy_{pair_key}",
                        "title": f"建议专属开启『{label}模糊音』",
                        "reason": f"API 实时分析检测到您已累计出现 {count} 次 {label} 混淆输入，开启后可直接首选命中。",
                        "settingKey": setting_key,
                    }
                )

        if domain_affinity.get("primaryDomain") and domain_affinity.get("primaryDomain") != "综合通用":
            habit_tags.append(f"{domain_affinity['primaryDomain']}词库偏好")

        scheme_name = SCHEME_DISPLAY_NAMES.get(primary_scheme, "全拼")
        if primary_scheme == "wubi86":
            habit_tags.append("五笔字根极客")
        elif primary_scheme != "quanpin":
            habit_tags.append(f"{scheme_name}高阶用户")
        else:
            habit_tags.append("全拼流式输入")

        if avg_cpm >= 150 or peak_cpm >= 200:
            habit_tags.append("高速击键达人")
        elif total_chars > 0 and backspace_rate <= 0.05:
            habit_tags.append("零误触精准派")

        if avg_word_len >= 2.1:
            habit_tags.append("长句整输习惯")
            recommendations.append(
                {
                    "id": "keep_bigram_prediction",
                    "title": "已适配『长句连打』习惯",
                    "reason": f"您的平均上屏词长达 {avg_word_len} 字/次，二元语法与上下文消歧可为您显著提升整句首选命中率。",
                    "settingKey": "bigramPredictionEnabled",
                }
            )
        elif total_words >= 5:
            habit_tags.append("短词快选节奏")

        if glide_ratio >= 0.15:
            habit_tags.append("滑行轨迹玩家")
        elif primary_layout == "qwerty26" and total_words >= 10:
            recommendations.append(
                {
                    "id": "try_glide_typing",
                    "title": "建议尝试 26 键滑行输入",
                    "reason": "检测到您习惯 26 键点按输入，单手打字时在字母间连续滑行可提升约 25% 造句速度。",
                    "settingKey": "glideTypingEnabled",
                }
            )

        if backspace_rate >= 0.10 or typo_rate >= 0.08:
            habit_tags.append("快节奏纠错依赖")
            recommendations.append(
                {
                    "id": "enable_dynamic_hitbox_and_fuzzy",
                    "title": "建议开启『动态热区防误触』与『模糊音兜底』",
                    "reason": f"当前退格修改率为 {round(backspace_rate * 100, 1)}%，开启键缝动态吸附与 4 路错拼容错能减少约 35% 返工。",
                    "settingKey": "dynamicKeyHitBoxEnabled",
                }
            )

        if undo_learn_rate >= 0.05:
            recommendations.append(
                {
                    "id": "raise_auto_learn_threshold",
                    "title": "建议将『自造词学习阈值』调至 2 次",
                    "reason": "检测到您频繁使用『退格重选撤学』，将学习阈值设为 2 次可避免偶发误触词进入个人词库。",
                    "settingKey": "autoLearnThreshold",
                }
            )

        night_chars = sum(int(hourly_rhythm.get(str(h), 0)) for h in [22, 23, 0, 1, 2, 3, 4])
        if total_chars > 0 and (night_chars / total_chars) >= 0.35:
            habit_tags.append("深夜高产创作者")
        elif total_chars > 0:
            habit_tags.append("日间高效表达者")

        total_ai_calls = sum(v["calls"] for v in ai_breakdown.values())
        if total_ai_calls > 0:
            habit_tags.append("AI 协同写作者")
            top_ai_feature = next(iter(ai_breakdown.keys()))
            recommendations.append(
                {
                    "id": "ai_workflow_habit",
                    "title": f"高频 AI 技能偏好：{top_ai_feature}",
                    "reason": f"已累计通过 API 分析 {total_ai_calls} 次 AI/翻译交互，云端已记住您的语言与文风习惯。",
                    "settingKey": "translateTargetLang",
                }
            )

        if not recommendations:
            recommendations.append(
                {
                    "id": "optimal_state",
                    "title": "当前输入引擎参数已处于最佳平衡态",
                    "reason": "您的击键准确率与上屏节奏表现优异，继续保持当前配置即可。",
                    "settingKey": "userLearningEnabled",
                }
            )

        conn.execute(
            """
            INSERT INTO user_typing_profiles
                (user_id, total_chars, total_words, total_duration_seconds, total_sessions,
                 avg_cpm, peak_cpm, avg_word_length, backspace_rate, undo_learn_rate,
                 glide_ratio, typo_correction_rate, primary_scheme, primary_layout,
                 scheme_breakdown_json, hourly_rhythm_json, ai_feature_breakdown_json,
                 confusion_matrix_json, domain_affinity_json,
                 habit_tags_json, tuning_recommendations_json, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(user_id) DO UPDATE SET
                total_chars = excluded.total_chars,
                total_words = excluded.total_words,
                total_duration_seconds = excluded.total_duration_seconds,
                total_sessions = excluded.total_sessions,
                avg_cpm = excluded.avg_cpm,
                peak_cpm = excluded.peak_cpm,
                avg_word_length = excluded.avg_word_length,
                backspace_rate = excluded.backspace_rate,
                undo_learn_rate = excluded.undo_learn_rate,
                glide_ratio = excluded.glide_ratio,
                typo_correction_rate = excluded.typo_correction_rate,
                primary_scheme = excluded.primary_scheme,
                primary_layout = excluded.primary_layout,
                scheme_breakdown_json = excluded.scheme_breakdown_json,
                hourly_rhythm_json = excluded.hourly_rhythm_json,
                ai_feature_breakdown_json = excluded.ai_feature_breakdown_json,
                confusion_matrix_json = excluded.confusion_matrix_json,
                domain_affinity_json = excluded.domain_affinity_json,
                habit_tags_json = excluded.habit_tags_json,
                tuning_recommendations_json = excluded.tuning_recommendations_json,
                updated_at = excluded.updated_at
            """,
            (
                user_id,
                total_chars,
                total_words,
                total_dur,
                total_sessions,
                avg_cpm,
                peak_cpm,
                avg_word_len,
                backspace_rate,
                undo_learn_rate,
                glide_ratio,
                typo_rate,
                primary_scheme,
                primary_layout,
                json.dumps(scheme_breakdown, ensure_ascii=False),
                json.dumps(hourly_rhythm, ensure_ascii=False),
                json.dumps(ai_breakdown, ensure_ascii=False),
                json.dumps(confusion_matrix, ensure_ascii=False),
                json.dumps(domain_affinity, ensure_ascii=False),
                json.dumps(habit_tags, ensure_ascii=False),
                json.dumps(recommendations, ensure_ascii=False),
                now,
            ),
        )
        return self.get_typing_habit_profile(user_id, _conn=conn)

    def analyze_lexicon_habits(self, user_id: str, payload: Dict[str, Any]) -> Dict[str, Any]:
        validate_lexicon_habits_payload(payload)
        now = int(time.time())
        preferred_tone = str(payload.get("preferredTone", "自然流畅")).strip()
        raw_scores = payload.get("domainScores")

        if isinstance(raw_scores, dict) and (not payload.get("words")):
            active_domains = {str(k): max(0, int(v)) for k, v in raw_scores.items() if int(v) > 0}
            primary_domain = str(payload.get("primaryDomain") or (max(active_domains.items(), key=lambda kv: kv[1])[0] if active_domains else "综合通用"))
            analyzed_count = max(0, int(payload.get("analyzedWordCount", sum(active_domains.values()))))
            avg_len = round(float(payload.get("avgLexiconWordLength", 0.0)), 2)
        else:
            words = [str(w).strip() for w in payload.get("words", []) if str(w).strip()]
            domain_keywords = {
                "科技与研发": ["代码", "接口", "部署", "服务器", "数据库", "算法", "模型", "前端", "后端", "架构", "测试", "编译", "函数", "并发", "灵犀"],
                "商务与职场": ["收到", "会议", "汇报", "方案", "进度", "合作", "排期", "辛苦", "确认", "合同", "客户", "需求", "复盘", "对齐"],
                "日常与社交": ["哈哈", "吃饭", "开心", "下班", "火锅", "奶茶", "周末", "晚安", "摸鱼", "快递", "朋友", "明天", "休息"],
                "学术与创作": ["研究", "分析", "论文", "文献", "逻辑", "结构", "实验", "论证", "摘要", "引用", "叙事", "章节"],
            }
            domain_scores: Dict[str, int] = {k: 0 for k in domain_keywords}
            for w in words:
                for dom, kws in domain_keywords.items():
                    if any(kw in w for kw in kws):
                        domain_scores[dom] += 1
            active_domains = {k: v for k, v in domain_scores.items() if v > 0}
            primary_domain = max(active_domains.items(), key=lambda kv: kv[1])[0] if active_domains else "综合通用"
            analyzed_count = len(words)
            avg_len = round(sum(len(w) for w in words) / max(1, len(words)), 2) if words else 0.0

        # 零知识防线：服务端绝不持久化用户的明文个人词条
        domain_affinity = {
            "primaryDomain": primary_domain,
            "domainScores": active_domains,
            "analyzedWordCount": analyzed_count,
            "avgLexiconWordLength": avg_len,
            "preferredTone": preferred_tone,
            "topTerms": [],
        }

        with self._lock:
            conn = self._connect()
            try:
                self._require_analytics_consent(conn, user_id)
                conn.execute(
                    """
                    INSERT INTO user_typing_profiles (user_id, domain_affinity_json, updated_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT(user_id) DO UPDATE SET
                        domain_affinity_json = excluded.domain_affinity_json,
                        updated_at = excluded.updated_at
                    """,
                    (user_id, json.dumps(domain_affinity, ensure_ascii=False), now),
                )
                profile = self._recompute_user_profile(conn, user_id, now)
                conn.commit()
                return profile
            finally:
                conn.close()

    def get_typing_habit_profile(self, user_id: str, _conn: Optional[sqlite3.Connection] = None) -> Dict[str, Any]:
        own_conn = _conn is None
        conn = _conn or self._connect()
        try:
            row = conn.execute("SELECT * FROM user_typing_profiles WHERE user_id = ?", (user_id,)).fetchone()
            if not row:
                now = int(time.time())
                conn.execute("INSERT OR IGNORE INTO user_typing_profiles (user_id, updated_at) VALUES (?, ?)", (user_id, now))
                if own_conn:
                    conn.commit()
                row = conn.execute("SELECT * FROM user_typing_profiles WHERE user_id = ?", (user_id,)).fetchone()

            recent_rows = conn.execute(
                """
                SELECT started_at, duration_seconds, committed_chars, committed_words,
                       delete_count, undo_learn_count, glide_words, scheme_id, layout_id, active_hour
                FROM typing_habit_events
                WHERE user_id = ?
                ORDER BY started_at DESC, id DESC
                LIMIT 15
                """,
                (user_id,),
            ).fetchall()

            return {
                "userID": user_id,
                "totalChars": int(row["total_chars"]),
                "totalWords": int(row["total_words"]),
                "totalDurationSeconds": int(row["total_duration_seconds"]),
                "totalSessions": int(row["total_sessions"]),
                "avgCPM": float(row["avg_cpm"]),
                "peakCPM": float(row["peak_cpm"]),
                "avgWordLength": float(row["avg_word_length"]),
                "backspaceRate": float(row["backspace_rate"]),
                "undoLearnRate": float(row["undo_learn_rate"]),
                "glideRatio": float(row["glide_ratio"]),
                "typoCorrectionRate": float(row["typo_correction_rate"]),
                "primaryScheme": row["primary_scheme"],
                "primaryLayout": row["primary_layout"],
                "schemeBreakdown": json.loads(row["scheme_breakdown_json"] or "{}"),
                "hourlyRhythm": json.loads(row["hourly_rhythm_json"] or "{}"),
                "aiFeatureBreakdown": json.loads(row["ai_feature_breakdown_json"] or "{}"),
                "confusionMatrix": json.loads(row["confusion_matrix_json"] or "{}") if "confusion_matrix_json" in row.keys() else {},
                "domainAffinity": json.loads(row["domain_affinity_json"] or "{}") if "domain_affinity_json" in row.keys() else {},
                "habitTags": json.loads(row["habit_tags_json"] or "[]"),
                "tuningRecommendations": json.loads(row["tuning_recommendations_json"] or "[]"),
                "recentSessions": [
                    {
                        "startedAt": int(r["started_at"]),
                        "durationSeconds": int(r["duration_seconds"]),
                        "committedChars": int(r["committed_chars"]),
                        "committedWords": int(r["committed_words"]),
                        "deleteCount": int(r["delete_count"]),
                        "undoLearnCount": int(r["undo_learn_count"]),
                        "glideWords": int(r["glide_words"]),
                        "schemeID": r["scheme_id"],
                        "layoutID": r["layout_id"],
                        "activeHour": int(r["active_hour"]),
                    }
                    for r in recent_rows
                ],
                "updatedAt": int(row["updated_at"]),
            }
        finally:
            if own_conn:
                conn.close()

    def clear_typing_habits(self, user_id: str) -> Dict[str, Any]:
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("DELETE FROM typing_habit_events WHERE user_id = ?", (user_id,))
                conn.execute("DELETE FROM ai_api_usage_logs WHERE user_id = ?", (user_id,))
                conn.execute(
                    "UPDATE user_typing_profiles SET domain_affinity_json = '{}', confusion_matrix_json = '{}' WHERE user_id = ?",
                    (user_id,),
                )
                profile = self._recompute_user_profile(conn, user_id, now)
                conn.commit()
                return profile
            finally:
                conn.close()

    # -------------------------------------------------------------------------
    # 5. 第六部分合规 (GDPR / 个保法)：独立授权流水、全量数据可携带导出、级联硬删除
    # -------------------------------------------------------------------------

    def record_consent(self, user_id: str, scope: str, granted: bool, ip: str = "127.0.0.1", policy_version: str = "2026.11-v1") -> Dict[str, Any]:
        now = int(time.time())
        consent_id = str(uuid.uuid4())
        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    """
                    INSERT INTO consent_records (id, user_id, scope, granted, at, ip, policy_version)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    (consent_id, user_id, scope, 1 if granted else 0, now, ip, policy_version),
                )
                if scope == "typing_analytics":
                    conn.execute(
                        "UPDATE users SET analytics_opt_in = ?, opt_in_at = ?, updated_at = ? WHERE id = ?",
                        (1 if granted else 0, now, now, user_id),
                    )
                conn.commit()
                return {
                    "id": consent_id,
                    "userID": user_id,
                    "scope": scope,
                    "granted": granted,
                    "at": now,
                    "policyVersion": policy_version,
                }
            finally:
                conn.close()

    def export_portable_user_data(self, user_id: str) -> Dict[str, Any]:
        """GDPR / 个保法『导出我的全部数据』：账号元数据 + E2EE 同步密文包 + 授权审计流水 + 打字习惯聚合 JSON + 设备/AI 用量日志。"""
        info = self.get_user_info(user_id)
        profile = self.get_typing_habit_profile(user_id)
        conn = self._connect()
        try:
            sync_rows = conn.execute(
                """
                SELECT namespace, record_key, ciphertext_b64, lamport_ts, device_id, tombstone, schema_version, updated_at
                FROM sync_records WHERE user_id = ?
                ORDER BY namespace ASC, record_key ASC
                """,
                (user_id,),
            ).fetchall()
            consents = conn.execute(
                "SELECT id, scope, granted, at, ip, policy_version FROM consent_records WHERE user_id = ? ORDER BY at DESC",
                (user_id,),
            ).fetchall()
            usage_rows = conn.execute(
                """
                SELECT id, feature, provider, target_lang, formal_tone, input_chars, output_chars, latency_ms, created_at
                FROM ai_api_usage_logs WHERE user_id = ?
                ORDER BY created_at DESC LIMIT 1000
                """,
                (user_id,),
            ).fetchall()
            device_rows = conn.execute(
                "SELECT id, name, platform, app_ver, last_seen FROM devices WHERE user_id = ? ORDER BY last_seen DESC",
                (user_id,),
            ).fetchall()
            sync_records = []
            for r in sync_rows:
                sync_records.append(
                    {
                        "namespace": r["namespace"],
                        "key": r["record_key"],
                        "record_key": r["record_key"],
                        "ciphertext": r["ciphertext_b64"] or "",
                        "ciphertextB64": r["ciphertext_b64"] or "",
                        "lamportTS": int(r["lamport_ts"]),
                        "deviceID": r["device_id"],
                        "tombstone": bool(r["tombstone"]),
                        "schemaVersion": int(r["schema_version"] or 1),
                        "updatedAt": int(r["updated_at"]),
                    }
                )
            consent_trail = [
                {
                    "id": c["id"],
                    "scope": c["scope"],
                    "granted": int(c["granted"]),
                    "at": int(c["at"]),
                    "ip": c["ip"],
                    "policyVersion": c["policy_version"],
                }
                for c in consents
            ]
            device_list = [
                {
                    "id": d["id"],
                    "name": d["name"],
                    "platform": d["platform"],
                    "appVer": d["app_ver"],
                    "lastSeen": int(d["last_seen"]),
                }
                for d in device_rows
            ]
            usage_logs = [
                {
                    "id": int(r["id"]),
                    "feature": r["feature"],
                    "provider": r["provider"],
                    "targetLang": r["target_lang"],
                    "formalTone": int(r["formal_tone"]),
                    "inputChars": int(r["input_chars"]),
                    "outputChars": int(r["output_chars"]),
                    "latencyMs": int(r["latency_ms"]),
                    "createdAt": int(r["created_at"]),
                }
                for r in usage_rows
            ]
            user_public = {"userID": info["userID"], "email": info["email"], "username": info["username"]}
            return {
                "format": "LINGXI-GDPR-PORTABLE-EXPORT",
                "exportedAt": int(time.time()),
                "account": info,
                "user": user_public,
                "devices": device_list,
                "syncVaultCiphertext": sync_records,
                "syncRecordMetadata": sync_records,
                "consentAuditTrail": consent_trail,
                "aiUsageLogs": usage_logs,
                "typingHabitAggregate": profile,
                "typingProfile": profile,
                "habitProfile": profile,
            }
        finally:
            conn.close()

    def delete_account_cascade(self, user_id: str) -> Dict[str, Any]:
        """账号注销 = 单事务显式级联硬删除（含无外键的 auth_codes / idempotency_keys 与限流桶）。"""
        with self._lock:
            conn = self._connect()
            try:
                conn.execute("BEGIN IMMEDIATE")
                for table in (
                    "auth_sessions",
                    "auth_codes",
                    "passkey_credentials",
                    "sync_records",
                    "sync_state",
                    "typing_habit_events",
                    "ai_api_usage_logs",
                    "user_typing_profiles",
                    "consent_records",
                    "devices",
                    "idempotency_keys",
                ):
                    conn.execute(f"DELETE FROM {table} WHERE user_id = ?", (user_id,))
                for bucket in ("analytics:typing-events", "analytics:api-usage", "analytics:lexicon-habits"):
                    conn.execute("DELETE FROM rate_limit_windows WHERE bucket = ?", (f"{bucket}:{user_id}",))
                conn.execute("DELETE FROM users WHERE id = ?", (user_id,))
                conn.commit()
                return {"deleted": True, "userID": user_id, "deletedAt": int(time.time())}
            except Exception:
                conn.rollback()
                raise
            finally:
                conn.close()

    # -------------------------------------------------------------------------
    # 6. B 端企业分析 API (`api_clients` + `b2b_audit_logs` 180 天留痕 + 按调用计费)
    # -------------------------------------------------------------------------

    def create_b2b_client(self, org: str, scopes: str = "profile:read,aggregate:read", rate_limit: int = 120) -> Dict[str, Any]:
        now = int(time.time())
        client_id = str(uuid.uuid4())
        rate_limit = clamp_rate_limit(rate_limit, 120)
        raw_key, key_hash, key_prefix = self._generate_api_key("lxb_live_")
        with self._lock:
            conn = self._connect()
            try:
                conn.execute(
                    """
                    INSERT INTO api_clients (id, org, key_hash, key_prefix, scopes, rate_limit, call_count, billable_units, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, 0, 0, ?)
                    """,
                    (client_id, org.strip() or "Enterprise Partner", key_hash, key_prefix, scopes, rate_limit, now),
                )
                conn.commit()
                return {
                    "clientID": client_id,
                    "org": org,
                    "serviceKey": raw_key,
                    "keyPrefix": key_prefix,
                    "scopes": scopes,
                    "rateLimit": rate_limit,
                }
            finally:
                conn.close()

    def execute_b2b_aggregate_query(
        self,
        service_key: Optional[str] = None,
        client_id: Optional[str] = None,
        required_scope: str = "aggregate:read",
        ip: str = "127.0.0.1",
    ) -> Dict[str, Any]:
        """B 端企业画像聚合查询：仅检索已显式授权 (`analytics_opt_in = 1`) 的用户画像，并写入 180 天不可变审计日志。"""
        now = int(time.time())
        with self._lock:
            conn = self._connect()
            try:
                if service_key:
                    row = conn.execute("SELECT * FROM api_clients WHERE key_hash = ?", (_sha256_hex(service_key.strip()),)).fetchone()
                elif client_id:
                    row = conn.execute("SELECT * FROM api_clients WHERE id = ?", (client_id,)).fetchone()
                else:
                    row = None

                if not row:
                    raise UnauthorizedServiceKeyError("无效或缺失的 B 端企业 Service Key")

                scopes = [s.strip() for s in str(row["scopes"]).split(",")]
                if required_scope not in scopes:
                    conn.execute(
                        """
                        INSERT INTO b2b_audit_logs (client_id, org, endpoint, target_user_id, scope_used, ip, status_code, created_at)
                        VALUES (?, ?, '/api/v1/b2b/aggregate-profiles', 'aggregate', ?, ?, 403, ?)
                        """,
                        (row["id"], row["org"], required_scope, ip, now),
                    )
                    conn.commit()
                    raise PermissionError(f"企业密钥缺少所需 Scope: {required_scope}")

                # P1-8: honor api_clients.rate_limit (calls per 60s). On 429 record audit row without billing.
                client_limit = clamp_rate_limit(row["rate_limit"] if "rate_limit" in row.keys() else 120, 120)
                allowed, retry_after = self.consume_rate_limit(
                    f"b2b:aggregate:{row['id']}", client_limit, B2B_RATE_WINDOW_SECONDS, now
                )
                if not allowed:
                    conn.execute(
                        """
                        INSERT INTO b2b_audit_logs (client_id, org, endpoint, target_user_id, scope_used, ip, status_code, created_at)
                        VALUES (?, ?, '/api/v1/b2b/aggregate-profiles', 'aggregate', ?, ?, 429, ?)
                        """,
                        (row["id"], row["org"], required_scope, ip, now),
                    )
                    conn.commit()
                    raise RateLimitedError("B 端接口调用过于频繁，请稍后再试", retry_after)

                # P1-10: retention pruning moved to startup/cleanup (purge_expired_b2b_audit_logs); the
                # aggregate read path no longer deletes historical audit rows.
                conn.execute(
                    "UPDATE api_clients SET call_count = call_count + 1, billable_units = billable_units + 1 WHERE id = ?",
                    (row["id"],),
                )
                conn.execute(
                    """
                    INSERT INTO b2b_audit_logs (client_id, org, endpoint, target_user_id, scope_used, ip, status_code, created_at)
                    VALUES (?, ?, '/api/v1/b2b/aggregate-profiles', 'opted_in_cohort', ?, ?, 200, ?)
                    """,
                    (row["id"], row["org"], required_scope, ip, now),
                )

                # 仅聚合 analytics_opt_in = 1 的已授权用户
                prof_rows = conn.execute(
                    """
                    SELECT p.* FROM user_typing_profiles p
                    JOIN users u ON u.id = p.user_id
                    WHERE u.analytics_opt_in = 1
                    """
                ).fetchall()
                conn.commit()

                opted_count = len(prof_rows)
                avg_cpm = round(sum(float(r["avg_cpm"]) for r in prof_rows) / max(1, opted_count), 1)
                return {
                    "org": row["org"],
                    "optedInCohortSize": opted_count,
                    "cohortAvgCPM": avg_cpm,
                    "billableUnitsCharged": 1,
                    "auditLogged": True,
                }
            finally:
                conn.close()

    # -------------------------------------------------------------------------
    # 7. Web 控制台全量聚合看板数据 (`/api/v1/dashboard/overview` & `seed-demo`)
    # -------------------------------------------------------------------------

    def dashboard_overview(self) -> Dict[str, Any]:
        conn = self._connect()
        try:
            u_cnt = conn.execute("SELECT COUNT(*) FROM users").fetchone()[0]
            opt_cnt = conn.execute("SELECT COUNT(*) FROM users WHERE analytics_opt_in = 1").fetchone()[0]
            s_cnt = conn.execute("SELECT COUNT(*) FROM sync_records WHERE tombstone = 0").fetchone()[0]
            e_cnt = conn.execute("SELECT COUNT(*) FROM typing_habit_events").fetchone()[0]
            ai_row = conn.execute("SELECT COUNT(*) AS cnt, COALESCE(AVG(latency_ms), 0) AS lat FROM ai_api_usage_logs").fetchone()
            b2b_row = conn.execute("SELECT COUNT(*) AS cnt, COALESCE(SUM(billable_units), 0) AS units FROM api_clients").fetchone()

            prof_rows = conn.execute(
                """
                SELECT p.*, u.username, u.email
                FROM user_typing_profiles p
                LEFT JOIN users u ON u.id = p.user_id
                ORDER BY p.total_chars DESC, p.updated_at DESC
                LIMIT 25
                """
            ).fetchall()

            hourly_agg: Dict[str, int] = {}
            scheme_agg: Dict[str, int] = {}
            ai_agg: Dict[str, Dict[str, int]] = {}
            conf_agg: Dict[str, int] = {}
            domain_agg: Dict[str, int] = {}
            profiles_list: List[Dict[str, Any]] = []

            for r in prof_rows:
                hr = json.loads(r["hourly_rhythm_json"] or "{}")
                for k, v in hr.items():
                    hourly_agg[k] = hourly_agg.get(k, 0) + int(v)

                sc = json.loads(r["scheme_breakdown_json"] or "{}")
                for k, v in sc.items():
                    scheme_agg[k] = scheme_agg.get(k, 0) + int(v)

                ab = json.loads(r["ai_feature_breakdown_json"] or "{}")
                for k, v in ab.items():
                    calls_n = int(v.get("calls", 0))
                    lat_ms = int(v.get("avgLatencyMs", 0))
                    cur = ai_agg.setdefault(k, {"calls": 0, "avgLatencyMs": 0, "_latSum": 0})
                    cur["calls"] += calls_n
                    cur["_latSum"] += lat_ms * calls_n
                    cur["avgLatencyMs"] = int(round(cur["_latSum"] / cur["calls"])) if cur["calls"] > 0 else 0

                cm = json.loads(r["confusion_matrix_json"] or "{}") if "confusion_matrix_json" in r.keys() else {}
                for k, v in cm.items():
                    conf_agg[k] = conf_agg.get(k, 0) + int(v)

                da = json.loads(r["domain_affinity_json"] or "{}") if "domain_affinity_json" in r.keys() else {}
                for k, v in (da.get("domainScores") or {}).items():
                    domain_agg[k] = domain_agg.get(k, 0) + int(v)

                profiles_list.append(
                    {
                        "userID": r["user_id"],
                        "username": r["username"] or "灵犀用户",
                        "email": r["email"] or "",
                        "totalChars": int(r["total_chars"]),
                        "totalWords": int(r["total_words"]),
                        "avgCPM": float(r["avg_cpm"]),
                        "peakCPM": float(r["peak_cpm"]),
                        "avgWordLength": float(r["avg_word_length"]),
                        "backspaceRate": float(r["backspace_rate"]),
                        "undoLearnRate": float(r["undo_learn_rate"]),
                        "glideRatio": float(r["glide_ratio"]),
                        "primaryScheme": r["primary_scheme"],
                        "primaryLayout": r["primary_layout"],
                        "habitTags": json.loads(r["habit_tags_json"] or "[]"),
                        "tuningRecommendations": json.loads(r["tuning_recommendations_json"] or "[]"),
                    }
                )

            b2b_clients = [
                {
                    "id": r["id"],
                    "org": r["org"],
                    "keyPrefix": r["key_prefix"],
                    "scopes": r["scopes"],
                    "callCount": int(r["call_count"]),
                    "billableUnits": int(r["billable_units"]),
                }
                for r in conn.execute("SELECT * FROM api_clients ORDER BY created_at DESC LIMIT 15").fetchall()
            ]
            consent_logs = [
                {
                    "id": r["id"],
                    "userID": r["user_id"],
                    "scope": r["scope"],
                    "granted": bool(r["granted"]),
                    "at": int(r["at"]),
                    "policyVersion": r["policy_version"],
                }
                for r in conn.execute("SELECT * FROM consent_records ORDER BY at DESC LIMIT 15").fetchall()
            ]
            b2b_logs = [
                {
                    "clientID": r["client_id"],
                    "org": r["org"],
                    "endpoint": r["endpoint"],
                    "scopeUsed": r["scope_used"],
                    "statusCode": int(r["status_code"]),
                    "createdAt": int(r["created_at"]),
                }
                for r in conn.execute("SELECT * FROM b2b_audit_logs ORDER BY created_at DESC LIMIT 15").fetchall()
            ]

            for item in ai_agg.values():
                item.pop("_latSum", None)

            return {
                "version": SERVER_VERSION,
                "stats": {
                    "users": int(u_cnt),
                    "optedInUsers": int(opt_cnt),
                    "syncRecords": int(s_cnt),
                    "habitEvents": int(e_cnt),
                    "aiApiLogs": int(ai_row["cnt"] or 0),
                    "avgAiLatencyMs": int(round(float(ai_row["lat"] or 0))),
                    "b2bClients": int(b2b_row["cnt"] or 0),
                    "b2bBillableUnits": int(b2b_row["units"] or 0),
                },
                "aggregate": {
                    "hourlyRhythm": hourly_agg,
                    "schemeBreakdown": scheme_agg,
                    "aiBreakdown": ai_agg,
                    "confusionMatrix": conf_agg,
                    "domainScores": domain_agg,
                },
                "communityPacks": [
                    {
                        "id": p["id"],
                        "name": p["name"],
                        "category": p["category"],
                        "version": p["version"],
                        "wordCount": int(p.get("wordCount", len([ln for ln in str(p.get("tsv", "")).splitlines() if ln.strip() and not ln.startswith("#")]))),
                    }
                    for p in self.list_community_packs()
                ],
                "profiles": profiles_list,
                "b2bClients": b2b_clients,
                "consentLogs": consent_logs,
                "b2bAuditLogs": b2b_logs,
            }
        finally:
            conn.close()

    def seed_demo_data(self) -> Dict[str, Any]:
        """一键生成演示用户、打字习惯、易混音热力图、领域词库与 B 端企业客户审计数据。

        P1-10: uses a random per-call password returned once in the response (never a fixed literal).
        """
        demo_password = f"lx-demo-{secrets.token_urlsafe(18)}"
        try:
            reg = self.register_user("architect@lingxi.im", "灵犀首席架构师", demo_password, "iphone-16-pro")
            uid = reg["userID"]
        except ValueError:
            # Existing demo account: rotate to the new random one-time password.
            conn = self._connect()
            try:
                row = conn.execute("SELECT id FROM users WHERE email = ?", ("architect@lingxi.im",)).fetchone()
                if not row:
                    raise
                uid = str(row["id"])
                conn.execute(
                    "UPDATE users SET password_hash = ?, updated_at = ? WHERE id = ?",
                    (hash_password(demo_password), int(time.time()), uid),
                )
                conn.commit()
            finally:
                conn.close()

        self.record_consent(uid, "typing_analytics", True)
        self.sync_push(
            uid,
            [
                {
                    "namespace": "settings",
                    "key": "main",
                    "ciphertext": base64.b64encode(b"LXE1-encrypted-settings-blob").decode("ascii"),
                    "lamportTS": 21,
                    "deviceID": "iphone-16-pro",
                },
                {
                    "namespace": "lexicon",
                    "key": "main",
                    "ciphertext": base64.b64encode(b"LXE1-encrypted-lexicon-blob").decode("ascii"),
                    "lamportTS": 22,
                    "deviceID": "iphone-16-pro",
                },
            ],
        )

        self.ingest_typing_events(
            uid,
            [
                {
                    "durationSeconds": 65,
                    "committedChars": 210,
                    "committedWords": 74,
                    "deleteCount": 24,
                    "undoLearnCount": 5,
                    "glideWords": 18,
                    "typoCorrectedCount": 9,
                    "schemeID": "xiaohe",
                    "layoutID": "qwerty26",
                    "activeHour": 22,
                    "confusionCounts": {"zh_z": 6, "an_ang": 4, "in_ing": 3, "n_l": 2},
                },
                {
                    "durationSeconds": 50,
                    "committedChars": 165,
                    "committedWords": 58,
                    "deleteCount": 12,
                    "undoLearnCount": 2,
                    "glideWords": 14,
                    "typoCorrectedCount": 4,
                    "schemeID": "xiaohe",
                    "layoutID": "qwerty26",
                    "activeHour": 23,
                    "confusionCounts": {"zh_z": 3, "en_eng": 2},
                },
                {
                    "durationSeconds": 40,
                    "committedChars": 120,
                    "committedWords": 45,
                    "deleteCount": 6,
                    "undoLearnCount": 1,
                    "glideWords": 10,
                    "typoCorrectedCount": 2,
                    "schemeID": "quanpin",
                    "layoutID": "qwerty26",
                    "activeHour": 10,
                    "confusionCounts": {"ch_c": 2},
                },
            ],
        )
        self.analyze_lexicon_habits(
            uid,
            {
                "words": ["微服务架构", "数据库索引", "端到端加密", "算法模型部署", "排期对齐", "会议复盘", "今天吃火锅"],
                "preferredTone": "专业简练",
            },
        )
        self.ingest_api_usage(
            uid,
            {"feature": "live_translate", "provider": "gemini", "targetLang": "英文", "formalTone": True, "inputChars": 88, "outputChars": 164, "latencyMs": 275},
        )
        self.ingest_api_usage(
            uid,
            {"feature": "ai_polish", "provider": "gemini", "targetLang": "中文", "formalTone": True, "inputChars": 120, "outputChars": 135, "latencyMs": 310},
        )
        b2b = self.create_b2b_client("灵犀企业级输入效能 SaaS", "profile:read,aggregate:read")
        self.execute_b2b_aggregate_query(service_key=b2b["serviceKey"])
        return {"seeded": True, "ok": True, "userID": uid, "demoPassword": demo_password}

    def server_stats(self) -> Dict[str, Any]:
        ov = self.dashboard_overview()
        return {
            "status": "ok",
            "service": "lingxi-cloud-backend",
            "version": ov["version"],
            "users": ov["stats"]["users"],
            "optedInUsers": ov["stats"]["optedInUsers"],
            "syncRecords": ov["stats"]["syncRecords"],
            "habitEvents": ov["stats"]["habitEvents"],
            "aiApiLogs": ov["stats"]["aiApiLogs"],
            "b2bClients": ov["stats"]["b2bClients"],
            "timestamp": int(time.time()),
        }


class LingxiHTTPRequestHandler(BaseHTTPRequestHandler):
    db: LingxiDatabase

    def log_message(self, fmt: str, *args: Any) -> None:
        if getattr(self.server, "quiet_logs", False):
            return
        super().log_message(fmt, *args)

    def _client_ip(self) -> str:
        return self.client_address[0] if self.client_address else "127.0.0.1"

    def _cors_origin(self) -> Tuple[Optional[str], bool]:
        raw_cfg = os.environ.get("LINGXI_CORS_ORIGIN", "*").strip()
        if not raw_cfg or raw_cfg == "*":
            return "*", False
        allow = [s.strip() for s in raw_cfg.split(",") if s.strip()]
        req_origin = (self.headers.get("Origin") or "").strip() if hasattr(self, "headers") else ""
        if req_origin and req_origin in allow:
            return req_origin, True
        return None, True

    def _resolve_request_id(self) -> str:
        cached = getattr(self, "_cached_request_id", None)
        if cached:
            return cached
        incoming = (self.headers.get("X-Request-Id") or "").strip() if hasattr(self, "headers") else ""
        rid = incoming if REQUEST_ID_PATTERN.match(incoming) else uuid.uuid4().hex
        self._cached_request_id = rid
        return rid

    def _send_security_headers(self) -> None:
        self.send_header("X-Request-Id", self._resolve_request_id())
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")

    def _send_json(self, status: int, data: Any, extra_headers: Optional[Dict[str, str]] = None) -> None:
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        capture = getattr(self, "_idem_capture", None)
        # Persist BEFORE flushing HTTP response so immediate client retries see the stored record.
        # Only successful (2xx) responses are persisted: 4xx/429 must not poison the key for 24h.
        if capture is not None and 200 <= int(status) < 300 and not capture.get("stored"):
            capture["stored"] = True
            self._idem_capture = None
            try:
                self.db.store_idempotency_key(
                    capture["user_id"],
                    capture["idem_key"],
                    capture["endpoint"],
                    capture["request_hash"],
                    int(status),
                    body.decode("utf-8"),
                )
            except Exception:
                # Best-effort persistence: response must still be returned.
                pass
        self._send_json_bytes(status, body, extra_headers)

    def _send_json_bytes(self, status: int, body: bytes, extra_headers: Optional[Dict[str, str]] = None) -> None:
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        cors_origin, vary_origin = self._cors_origin()
        if cors_origin:
            self.send_header("Access-Control-Allow-Origin", cors_origin)
        if vary_origin:
            self.send_header("Vary", "Origin")
        self.send_header(
            "Access-Control-Allow-Headers",
            "Content-Type, Authorization, X-API-Key, X-Admin-Token, X-Service-Key, X-Lingxi-Timestamp, X-Lingxi-Nonce, X-Lingxi-Signature, X-Relay-Channel-Secret, Idempotency-Key",
        )
        self.send_header("Access-Control-Allow-Methods", "GET, POST, PATCH, DELETE, OPTIONS")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self._send_security_headers()
        self.end_headers()
        self.wfile.write(body)

    def _send_raw_json(self, status: int, body_text: str) -> None:
        """Send a previously stored JSON body byte-for-byte (idempotent replay)."""
        self._send_json_bytes(status, body_text.encode("utf-8"))

    def _send_html(self, html_text: str, script_nonce: Optional[str] = None) -> None:
        body = html_text.encode("utf-8")
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Frame-Options", "DENY")
        script_src = (
            f"'self' 'nonce-{script_nonce}'"
            if script_nonce and re.fullmatch(r"[A-Za-z0-9_-]{16,64}", script_nonce)
            else "'self' 'unsafe-inline'"
        )
        self.send_header(
            "Content-Security-Policy",
            f"default-src 'self'; script-src {script_src}; style-src 'self' 'unsafe-inline'; "
            "img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'",
        )
        self._send_security_headers()
        self.end_headers()
        self.wfile.write(body)

    def _send_error_json(
        self,
        status: int,
        code: str,
        message: str,
        extra_fields: Optional[Dict[str, Any]] = None,
        extra_headers: Optional[Dict[str, str]] = None,
    ) -> None:
        err_obj: Dict[str, Any] = {"code": code, "message": message}
        if extra_fields:
            err_obj.update(extra_fields)
        self._send_json(status, {"error": err_obj}, extra_headers=extra_headers)

    def _handle_internal_error(self) -> None:
        self._send_error_json(
            HTTPStatus.INTERNAL_SERVER_ERROR,
            "INTERNAL_ERROR",
            "服务端内部错误，请稍后重试",
            extra_fields={"requestId": self._resolve_request_id()},
        )

    def _send_payload_too_large(self, message: str) -> None:
        # RFC 7230 §6.6 graceful close: flush 413 response, half-close write side, and drain
        # buffered request bytes so the client reads the JSON body before teardown (avoids TCP RST).
        self.close_connection = True
        self._send_error_json(
            HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
            "PAYLOAD_TOO_LARGE",
            message,
            extra_headers={"Connection": "close"},
        )
        try:
            self.wfile.flush()
        except OSError:
            pass
        conn = getattr(self, "connection", None)
        if conn is not None:
            prev_timeout = conn.gettimeout()
            try:
                conn.shutdown(socket.SHUT_WR)
            except OSError:
                pass
            try:
                conn.settimeout(0.2)
                drained = 0
                while drained < 512 * 1024:
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    drained += len(chunk)
            except OSError:
                pass
            finally:
                try:
                    conn.settimeout(prev_timeout)
                except OSError:
                    pass

    def _read_raw_and_json_body(self, max_bytes: int = MAX_REQUEST_BODY_BYTES) -> Tuple[bytes, Dict[str, Any]]:
        raw_len = (self.headers.get("Content-Length") or "0").strip()
        try:
            length = int(raw_len)
        except ValueError as exc:
            raise InvalidJSONBodyError("无效的 Content-Length 请求头") from exc
        if length < 0:
            raise InvalidJSONBodyError("Content-Length 不能为负数")
        if length > max_bytes:
            raise PayloadTooLargeError("请求体超过大小限制")
        if length == 0:
            return b"", {}
        raw = self.rfile.read(length)
        if len(raw) > max_bytes:
            raise PayloadTooLargeError("请求体超过大小限制")
        if not raw.strip():
            return raw, {}
        try:
            return raw, json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise InvalidJSONBodyError("请求体不是有效的 JSON") from exc

    def _verify_l3_request_signature_if_present(self, raw_body: bytes) -> bool:
        """L3 传输防重放签名校验：HMAC-SHA256(rawBody || "|" || ts || "|" || nonce)，5 分钟窗防重放。

        P1-10: never falls back to db.jwt_secret. The HMAC key must come from X-API-Key (or a
        Bearer lx_live_ token) or env LINGXI_L3_SIGNING_SECRET; partial/missing-key L3 headers are rejected.
        """
        ts_hdr = self.headers.get("X-Lingxi-Timestamp")
        nonce_hdr = self.headers.get("X-Lingxi-Nonce")
        sig_hdr = self.headers.get("X-Lingxi-Signature")
        if not (ts_hdr or nonce_hdr or sig_hdr):
            return True
        if not (ts_hdr and nonce_hdr and sig_hdr):
            return False
        try:
            ts_val = int(ts_hdr.strip())
        except ValueError:
            return False
        signing_secret = (self.headers.get("X-API-Key") or "").strip()
        if not signing_secret:
            auth_hdr = self.headers.get("Authorization") or ""
            if auth_hdr.startswith("Bearer "):
                bearer = auth_hdr[7:].strip()
                if bearer.startswith("lx_live_"):
                    signing_secret = bearer
        if not signing_secret:
            signing_secret = (
                os.environ.get("LINGXI_L3_SIGNING_SECRET", "").strip()
                or os.environ.get("L3_SIGNING_SECRET", "").strip()
            )
        if not signing_secret:
            return False
        if not self.db.limiter.is_nonce_fresh(nonce_hdr, ts_val):
            return False
        msg = raw_body + f"|{ts_val}|{nonce_hdr}".encode("utf-8")
        expected = hmac.new(signing_secret.encode("utf-8"), msg, hashlib.sha256).hexdigest()
        if not hmac.compare_digest(expected, sig_hdr.strip()):
            return False
        return self.db.limiter.record_nonce(nonce_hdr)

    def _is_admin_authorized(self) -> Tuple[bool, bool]:
        """检查环境变量 LINGXI_ADMIN_TOKEN；配置后管理与 B2B 签发接口强制鉴权。"""
        expected = os.environ.get("LINGXI_ADMIN_TOKEN", "").strip()
        if not expected:
            return False, False
        hdr = (self.headers.get("X-Admin-Token") or "").strip()
        auth = self.headers.get("Authorization") or ""
        bearer = auth[7:].strip() if auth.startswith("Bearer ") else ""
        provided = hdr or bearer
        return True, bool(provided and hmac.compare_digest(provided, expected))

    def _relay_channel_secret(self) -> str:
        """仅从请求头读取高熵通道密钥（Authorization: Bearer 或 X-Relay-Channel-Secret），绝不接受 query/body。"""
        hdr = (self.headers.get("X-Relay-Channel-Secret") or "").strip()
        auth = self.headers.get("Authorization") or ""
        bearer = auth[7:].strip() if auth.startswith("Bearer ") else ""
        return hdr or bearer

    def _require_relay_channel(self) -> Optional[str]:
        """校验高熵通道密钥并返回 channel_id；缺失/无效一律 401。"""
        channel_id = relay_channel_id_from_secret(self._relay_channel_secret())
        if not channel_id:
            self._send_error_json(
                HTTPStatus.UNAUTHORIZED,
                "UNAUTHORIZED",
                "缺少或无效的跨屏通道密钥（请通过 X-Relay-Channel-Secret 请求头提供配对令牌中的高熵密钥）",
            )
            return None
        return channel_id

    def _require_admin_if_configured(self) -> bool:
        """管理接口默认 fail-closed：未配置 LINGXI_ADMIN_TOKEN 返回 503（除非显式启用本地开发开关），配置后令牌不匹配返回 401。"""
        configured, authorized = self._is_admin_authorized()
        if not configured:
            if getattr(self.server, "allow_insecure_local_admin", False):
                return True
            self._send_error_json(
                HTTPStatus.SERVICE_UNAVAILABLE,
                "ADMIN_NOT_CONFIGURED",
                "管理接口已启用 fail-closed 保护，请先配置环境变量 LINGXI_ADMIN_TOKEN",
            )
            return False
        if not authorized:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "ADMIN_AUTH_REQUIRED", "管理接口已开启管理员保护，请提供 X-Admin-Token")
            return False
        return True

    def _require_auth_context(self, query_target_user: Optional[str] = None) -> Optional[Tuple[str, Optional[str]]]:
        """解析认证上下文 (user_id, session_id)；Bearer 会话附带 sid，API Key 认证 session_id 为 None。"""
        resolved = self.db.authenticate_request_with_session(
            self.headers.get("Authorization"),
            self.headers.get("X-API-Key"),
        )
        if not resolved:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "UNAUTHORIZED", "未登录或 API Key 无效")
            return None
        user_id, session_id = resolved
        # L4 跨租户隔离：若请求参数试图访问其他 user_id 的数据，严格返回 403 Forbidden
        if query_target_user and query_target_user != user_id:
            self._send_error_json(HTTPStatus.FORBIDDEN, "FORBIDDEN_CROSS_TENANT", "L4 权限拒绝：禁止跨用户访问他人数据")
            return None
        self._auth_session_id = session_id
        return user_id, session_id

    def _require_auth(self, query_target_user: Optional[str] = None) -> Optional[str]:
        resolved = self._require_auth_context(query_target_user)
        return resolved[0] if resolved else None

    def do_OPTIONS(self) -> None:
        self._cached_request_id = None
        self._send_json(HTTPStatus.OK, {"ok": True})

    def do_GET(self) -> None:
        self._cached_request_id = None
        self._idem_capture = None
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        query = urllib.parse.parse_qs(parsed.query)

        try:
            # 1. Web 可视化控制台看板
            if path in ("/", "/dashboard"):
                if DASHBOARD_HTML_PATH.exists():
                    page_nonce = secrets.token_hex(16)
                    html_doc = DASHBOARD_HTML_PATH.read_text(encoding="utf-8").replace("__CSP_NONCE__", page_nonce)
                    self._send_html(html_doc, script_nonce=page_nonce)
                else:
                    self._send_html("<h1>Lingxi Cloud Dashboard</h1>")
                return

            if path == "/auth/apple-passkey":
                dev_id = (query.get("deviceID", [""])[0] or "").strip()
                state = (query.get("state", [""])[0] or "").strip()
                code_challenge = (query.get("code_challenge", [""])[0] or "").strip()
                challenge_method = (query.get("code_challenge_method", ["S256"])[0] or "S256").strip()
                config_ok = (
                    bool(PASSKEY_STATE_RE.fullmatch(state))
                    and bool(PASSKEY_CODE_CHALLENGE_RE.fullmatch(code_challenge))
                    and challenge_method == "S256"
                    and bool(AUTH_DEVICE_ID_RE.fullmatch(dev_id))
                )
                host = (self.headers.get("Host") or "localhost").split(":")[0]
                rp_id = (os.environ.get("LINGXI_RP_ID") or host).strip().lower()
                page_nonce = secrets.token_hex(16)
                self._send_html(
                    render_apple_passkey_html(
                        rp_id,
                        dev_id,
                        state if config_ok else "",
                        code_challenge if config_ok else "",
                        config_ok,
                        page_nonce,
                    ),
                    script_nonce=page_nonce,
                )
                return

            if path == "/api/v1/dashboard/overview":
                if not self._require_admin_if_configured():
                    return
                _, is_admin = self._is_admin_authorized()
                overview = self.db.dashboard_overview()
                if not is_admin:
                    for prof in overview.get("profiles", []):
                        em = str(prof.get("email", "") or "")
                        if "@" in em:
                            local, domain = em.split("@", 1)
                            prof["email"] = (local[:2] + "***@" + domain) if len(local) > 1 else "***@" + domain
                port = self.server.server_address[1]
                lan_ip = detect_lan_ip()
                overview["lanURL"] = f"http://{lan_ip}:{port}"
                overview["dashboardURL"] = f"http://{lan_ip}:{port}/dashboard"
                self._send_json(HTTPStatus.OK, overview)
                return

            if path in ("/api/v1/health", "/v1/health"):
                self._send_json(
                    HTTPStatus.OK,
                    {
                        "ok": True,
                        "status": "ok",
                        "service": "lingxi-cloud-backend",
                        "version": SERVER_VERSION,
                    },
                )
                return

            # 2. M4 词库社区 TSV 词包订阅接口与可持续发展状态接口
            if path in ("/api/v1/community/lexicons", "/api/v1/community/packs"):
                self._send_json(HTTPStatus.OK, {"packs": self.db.list_community_packs()})
                return

            if path == "/api/v1/sustainability/status":
                self._send_json(
                    HTTPStatus.OK,
                    {
                        "version": SERVER_VERSION,
                        "openCoreLicense": "MIT Permanent Open-Core",
                        "e2eeProtocol": "LXE2 / LXE1 (PBKDF2 + ChaCha20-Poly1305 / AES-256-GCM)",
                        "syncTransports": ["local_noop", "lan_p2p", "e2ee_cloud"],
                        "tiers": ["free", "self_hosted", "pro", "enterprise"],
                        "communityPacks": len(self.db.list_community_packs()),
                    },
                )
                return

            if path.startswith("/api/v1/community/lexicons/"):
                pack_id = path.split("/")[-1]
                found = self.db.get_community_pack(pack_id)
                if not found:
                    self._send_error_json(HTTPStatus.NOT_FOUND, "PACK_NOT_FOUND", f"未找到社区词包: {pack_id}")
                    return
                self._send_json(HTTPStatus.OK, found)
                return

            # 3. 跨设备剪贴板接力 v2 (高熵通道密钥鉴权 + 强制 LXRL2 密文 + 访问即物理清理过期密文)
            if path == "/api/v1/relay/clipboard":
                if not self.db.limiter.allow(f"relay_get_ip:{self._client_ip()}", max_calls=60, window_seconds=60):
                    self._send_error_json(HTTPStatus.TOO_MANY_REQUESTS, "RATE_LIMITED", "拉取过于频繁，请稍后再试")
                    return
                channel_id = self._require_relay_channel()
                if not channel_id:
                    return
                if not self.db.limiter.allow(f"relay_get_ch:{channel_id}", max_calls=120, window_seconds=60):
                    self._send_error_json(HTTPStatus.TOO_MANY_REQUESTS, "RATE_LIMITED", "拉取过于频繁，请稍后再试")
                    return
                since_raw = query.get("since_id", ["0"])[0]
                since_id = int(since_raw) if re.fullmatch(r"[0-9]{1,12}", since_raw or "") else 0
                items = self.db.pull_clipboard_relay(channel_id, since_id)
                self._send_json(HTTPStatus.OK, {"items": items})
                return

            if path == "/api/v1/relay/stream":
                if not self.db.limiter.allow(f"relay_sse_ip:{self._client_ip()}", max_calls=30, window_seconds=60):
                    self._send_error_json(HTTPStatus.TOO_MANY_REQUESTS, "RATE_LIMITED", "推流连接过于频繁，请稍后再试")
                    return
                channel_id = self._require_relay_channel()
                if not channel_id:
                    return
                if not self.db.limiter.allow(f"relay_sse_ch:{channel_id}", max_calls=60, window_seconds=60):
                    self._send_error_json(HTTPStatus.TOO_MANY_REQUESTS, "RATE_LIMITED", "推流连接过于频繁，请稍后再试")
                    return
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("Connection", "keep-alive")
                cors_origin, vary_origin = self._cors_origin()
                if cors_origin:
                    self.send_header("Access-Control-Allow-Origin", cors_origin)
                if vary_origin:
                    self.send_header("Vary", "Origin")
                self._send_security_headers()
                self.end_headers()
                try:
                    items = self.db.pull_clipboard_relay(channel_id, 0)
                    last_seq = items[0]["id"] if items else 0
                    init_payload = json.dumps({"items": items}, ensure_ascii=False)
                    self.wfile.write(f"data: {init_payload}\n\n".encode("utf-8"))
                    self.wfile.flush()
                    # 等待新推流事件（最多保持单次长连接 12s，客户端 fetch 流式读取后自动重连）
                    new_seq = self.db.relay_hub.wait_for_update(channel_id, last_seq, timeout=12.0)
                    if new_seq > last_seq:
                        new_items = self.db.pull_clipboard_relay(channel_id, last_seq)
                        push_payload = json.dumps({"items": new_items}, ensure_ascii=False)
                        self.wfile.write(f"data: {push_payload}\n\n".encode("utf-8"))
                        self.wfile.flush()
                except Exception:
                    pass
                return

            # 4. B 端企业画像聚合 API (X-Service-Key: lxb_live_...)
            if path == "/api/v1/b2b/aggregate-profiles":
                srv_key = self.headers.get("X-Service-Key")
                res = self.db.execute_b2b_aggregate_query(service_key=srv_key, ip=self._client_ip())
                self._send_json(HTTPStatus.OK, res)
                return

            # 5. 用户鉴权接口 (含 L4 跨租户 user_id 校验)
            target_uid = query.get("user_id", [None])[0]

            if path in ("/api/v1/auth/me", "/api/v1/me"):
                # /api/v1/me \u662f\u4e0e Cloudflare Worker \u7aef\u5bf9\u9f50\u7684\u8def\u5f84\u522b\u540d\uff0c/api/v1/auth/me \u4ecd\u4fdd\u7559\u4e3a\u5411\u540e\u517c\u5bb9\u8def\u5f84
                user_id = self._require_auth(target_uid)
                if not user_id:
                    return
                self._send_json(HTTPStatus.OK, self.db.get_user_info(user_id))
                return

            if path == "/api/v1/sync/pull":
                user_id = self._require_auth(target_uid)
                if not user_id:
                    return
                namespace = query.get("namespace", ["settings"])[0]
                since = int(query.get("since", ["0"])[0])
                limit = min(500, max(1, int(query.get("limit", ["100"])[0])))
                device_id = query.get("device_id", ["ios-default"])[0]
                self._send_json(HTTPStatus.OK, self.db.sync_pull(user_id, namespace, since, limit, device_id))
                return

            if path == "/api/v1/sync/summary":
                user_id = self._require_auth(target_uid)
                if not user_id:
                    return
                info = self.db.get_user_info(user_id)
                self._send_json(HTTPStatus.OK, {"userID": user_id, "vaultSummary": info["vaultSummary"]})
                return

            if path == "/api/v1/analytics/habits":
                user_id = self._require_auth(target_uid)
                if not user_id:
                    return
                self._send_json(HTTPStatus.OK, self.db.get_typing_habit_profile(user_id))
                return

            if path == "/api/v1/compliance/export":
                user_id = self._require_auth(target_uid)
                if not user_id:
                    return
                self._send_json(HTTPStatus.OK, self.db.export_portable_user_data(user_id))
                return

            self._send_error_json(HTTPStatus.NOT_FOUND, "NOT_FOUND", f"未知接口: {path}")
        except RateLimitedError as exc:
            self._send_error_json(
                HTTPStatus.TOO_MANY_REQUESTS,
                "RATE_LIMITED",
                str(exc),
                extra_headers={"Retry-After": str(exc.retry_after)},
            )
        except UnauthorizedServiceKeyError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "UNAUTHORIZED", str(exc))
        except PermissionError as exc:
            self._send_error_json(HTTPStatus.FORBIDDEN, "FORBIDDEN", str(exc))
        except ValueError as exc:
            self._send_error_json(HTTPStatus.BAD_REQUEST, "INVALID_INPUT", str(exc))
        except Exception:
            self._handle_internal_error()

    def do_POST(self) -> None:
        self._cached_request_id = None
        self._idem_capture = None
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path

        try:
            body_limit = MAX_AUTH_BODY_BYTES if path.startswith("/api/v1/auth/") else MAX_REQUEST_BODY_BYTES
            raw_body, body = self._read_raw_and_json_body(max_bytes=body_limit)

            if not self._verify_l3_request_signature_if_present(raw_body):
                self._send_error_json(HTTPStatus.UNAUTHORIZED, "INVALID_SIGNATURE_OR_REPLAY", "L3 签名校验失败或命中 5 分钟防重放拦截")
                return

            # P1-5: optional Idempotency-Key on authenticated mutating POST routes.
            idem_header = self.headers.get("Idempotency-Key")
            if path in IDEMPOTENT_POST_PATHS and idem_header is not None:
                idem_key = idem_header.strip()
                if not IDEMPOTENCY_KEY_RE.fullmatch(idem_key):
                    self._send_error_json(
                        HTTPStatus.BAD_REQUEST,
                        "BAD_REQUEST",
                        "Idempotency-Key 必须为 16-64 位字母/数字/下划线/连字符",
                    )
                    return
                user_id = self._require_auth()
                if not user_id:
                    return
                request_hash = hashlib.sha256(raw_body).hexdigest()
                self.db.purge_expired_idempotency_keys()
                existing = self.db.get_idempotency_key(user_id, idem_key)
                if existing is not None:
                    if existing["endpoint"] != path or existing["request_hash"] != request_hash:
                        self._send_error_json(
                            HTTPStatus.CONFLICT,
                            "IDEMPOTENCY_CONFLICT",
                            "Idempotency-Key 已用于不同的请求内容或接口",
                        )
                    else:
                        self._send_raw_json(int(existing["status"]), str(existing["body"]))
                    return
                self._idem_capture = {
                    "user_id": user_id,
                    "idem_key": idem_key,
                    "endpoint": path,
                    "request_hash": request_hash,
                    "stored": False,
                }

            if path in (
                "/api/v1/auth/passkey/challenge",
                "/api/v1/auth/passkey/register",
                "/api/v1/auth/passkey/verify",
                "/api/v1/auth/passkey/exchange",
                "/api/v1/auth/apple-device",
                "/api/v1/auth/apple-device/challenge",
                "/api/v1/auth/register",
                "/api/v1/auth/login",
                "/api/v1/auth/apple",
                "/api/v1/auth/refresh",
                "/api/v1/auth/logout",
                "/api/v1/auth/logout-all",
                "/api/v1/auth/password/change",
            ):
                if not self.db.limiter.allow(f"auth_ip:{path}:{self._client_ip()}", max_calls=30, window_seconds=60):
                    self._send_error_json(
                        HTTPStatus.TOO_MANY_REQUESTS,
                        "RATE_LIMITED",
                        "认证请求过于频繁，请 1 分钟后再试",
                        extra_headers={"Retry-After": "60"},
                    )
                    return

            if path == "/api/v1/dashboard/seed-demo":
                if not self._require_admin_if_configured():
                    return
                self._send_json(HTTPStatus.OK, self.db.seed_demo_data())
                return

            if path in ("/api/v1/community/packs", "/api/v1/community/lexicons"):
                if not self._require_admin_if_configured():
                    return
                new_pack = self.db.create_community_pack(body)
                self._send_json(HTTPStatus.CREATED, new_pack)
                return

            if path == "/api/v1/relay/clipboard":
                if not self.db.limiter.allow(f"relay_post_ip:{self._client_ip()}", max_calls=30, window_seconds=60):
                    self._send_error_json(HTTPStatus.TOO_MANY_REQUESTS, "RATE_LIMITED", "跨屏发送过于频繁，请稍后再试")
                    return
                channel_id = self._require_relay_channel()
                if not channel_id:
                    return
                if not self.db.limiter.allow(f"relay_post_ch:{channel_id}", max_calls=60, window_seconds=60):
                    self._send_error_json(HTTPStatus.TOO_MANY_REQUESTS, "RATE_LIMITED", "跨屏发送过于频繁，请稍后再试")
                    return
                item_id = str(body.get("itemId", "")).strip() if isinstance(body.get("itemId"), str) else ""
                ciphertext = body.get("ciphertext") if isinstance(body.get("ciphertext"), str) else ""
                sender_device = str(body.get("senderDevice", "")).strip() if isinstance(body.get("senderDevice"), str) else ""
                if not RELAY_ITEM_ID_RE.fullmatch(item_id):
                    self._send_error_json(HTTPStatus.BAD_REQUEST, "BAD_REQUEST", "itemId 必须为 32 位小写十六进制随机串")
                    return
                if not is_valid_relay_ciphertext(ciphertext):
                    self._send_error_json(HTTPStatus.BAD_REQUEST, "BAD_REQUEST", "跨屏接力已强制端到端加密：仅接受有效的 LXRL2 密文，拒绝明文与旧格式")
                    return
                if not is_valid_relay_sender(sender_device):
                    self._send_error_json(HTTPStatus.BAD_REQUEST, "BAD_REQUEST", "senderDevice 无效")
                    return
                now = int(time.time())
                raw_exp = body.get("expiresAt")
                if isinstance(raw_exp, bool) or not isinstance(raw_exp, int):
                    self._send_error_json(HTTPStatus.BAD_REQUEST, "BAD_REQUEST", "expiresAt 无效（必须在未来且不超过 900 秒）")
                    return
                if raw_exp <= now or raw_exp > now + RELAY_MAX_TTL_SECONDS:
                    self._send_error_json(HTTPStatus.BAD_REQUEST, "BAD_REQUEST", "expiresAt 无效（必须在未来且不超过 900 秒）")
                    return
                res = self.db.push_clipboard_relay(
                    channel_id=channel_id,
                    item_id=item_id,
                    ciphertext=ciphertext,
                    sender_device=sender_device,
                    expires_at=raw_exp,
                )
                self._send_json(HTTPStatus.CREATED, res)
                return

            if path == "/api/v1/b2b/clients":
                if not self._require_admin_if_configured():
                    return
                res = self.db.create_b2b_client(
                    org=str(body.get("org", "Enterprise Partner")),
                    scopes=str(body.get("scopes", "profile:read,aggregate:read")),
                    rate_limit=clamp_rate_limit(body.get("rateLimit"), 120),
                )
                self._send_json(HTTPStatus.CREATED, res)
                return

            if path == "/api/v1/b2b/simulate-query":
                if not self._require_admin_if_configured():
                    return
                res = self.db.execute_b2b_aggregate_query(
                    client_id=str(body.get("clientID", "")),
                    ip=self._client_ip(),
                )
                self._send_json(HTTPStatus.OK, res)
                return

            if path == "/api/v1/auth/passkey/challenge":
                self._send_json(
                    HTTPStatus.OK,
                    self.db.create_passkey_challenge(
                        mode=str(body.get("mode", "")) if isinstance(body.get("mode"), str) else "",
                        state=str(body.get("state", "")) if isinstance(body.get("state"), str) else "",
                        code_challenge=str(body.get("codeChallenge", "")) if isinstance(body.get("codeChallenge"), str) else "",
                        device_id=str(body.get("deviceID", "")) if isinstance(body.get("deviceID"), str) else "",
                    ),
                )
                return

            if path == "/api/v1/auth/passkey/register":
                req_host = self.headers.get("Host") or f"127.0.0.1:{self.server.server_address[1]}"
                result = self.db.register_passkey(
                    challenge_id=str(body.get("challengeID", "")),
                    credential_id=str(body.get("credentialID", "")),
                    public_key_spki_b64=str(body.get("publicKeySPKI", "")),
                    username=str(body.get("username", "")),
                    device_id=str(body.get("deviceID", "ios-passkey")),
                    state=str(body.get("state", "")) if isinstance(body.get("state"), str) else "",
                    client_data_json_b64=str(body.get("clientDataJSON", "")),
                    authenticator_data_b64=str(body.get("authenticatorData", "")),
                    request_host=req_host,
                )
                self._send_json(HTTPStatus.CREATED, result)
                return

            if path == "/api/v1/auth/passkey/verify":
                req_host = self.headers.get("Host") or f"127.0.0.1:{self.server.server_address[1]}"
                result = self.db.verify_passkey(
                    challenge_id=str(body.get("challengeID", "")),
                    credential_id=str(body.get("credentialID", "")),
                    client_data_json_b64=str(body.get("clientDataJSON", "")),
                    authenticator_data_b64=str(body.get("authenticatorData", "")),
                    signature_b64=str(body.get("signature", "")),
                    device_id=str(body.get("deviceID", "ios-passkey")),
                    request_host=req_host,
                    state=str(body.get("state", "")) if isinstance(body.get("state"), str) else "",
                )
                self._send_json(HTTPStatus.OK, result)
                return

            if path == "/api/v1/auth/passkey/exchange":
                session = self.db.exchange_auth_code(
                    code=str(body.get("code", "")) if isinstance(body.get("code"), str) else "",
                    state=str(body.get("state", "")) if isinstance(body.get("state"), str) else "",
                    device_id=str(body.get("deviceID", "")) if isinstance(body.get("deviceID"), str) else "",
                    code_verifier=str(body.get("codeVerifier", "")) if isinstance(body.get("codeVerifier"), str) else "",
                )
                self._send_json(HTTPStatus.OK, session)
                return

            if path == "/api/v1/auth/register":
                session = self.db.register_user(
                    email=str(body.get("email", "")),
                    username=str(body.get("username", "")),
                    password=str(body.get("password", "")),
                    device_id=str(body.get("deviceID", "ios-default")),
                )
                self._send_json(HTTPStatus.CREATED, session)
                return

            if path == "/api/v1/auth/login":
                ip_key = f"login:{self._client_ip()}:{body.get('account', '')}"
                if not self.db.limiter.allow(ip_key, max_calls=15, window_seconds=60):
                    self._send_error_json(HTTPStatus.TOO_MANY_REQUESTS, "RATE_LIMITED", "登录尝试过于频繁，请 1 分钟后再试")
                    return
                session = self.db.login_user(
                    account=str(body.get("account", body.get("email", ""))),
                    password=str(body.get("password", "")),
                    device_id=str(body.get("deviceID", "ios-default")),
                )
                self._send_json(HTTPStatus.OK, session)
                return

            if path == "/api/v1/auth/apple-device/challenge":
                self._send_json(
                    HTTPStatus.OK,
                    self.db.create_device_challenge(
                        body.get("hardwareID", "") if isinstance(body.get("hardwareID"), str) else ""
                    ),
                )
                return

            if path == "/api/v1/auth/apple-device":
                session = self.db.sign_in_with_apple_hardware_key(
                    hardware_id=str(body.get("hardwareID", "")),
                    public_key_b64=str(body.get("publicKeyRawB64", "")),
                    signature_b64=str(body.get("signatureB64", "")),
                    timestamp=body.get("timestamp"),
                    username=str(body.get("username", "Apple 用户")),
                    email=str(body.get("email", "")),
                    device_id=str(body.get("deviceID", "ios-faceid")),
                    challenge_id=str(body.get("challengeID", "")) if isinstance(body.get("challengeID"), str) else "",
                    nonce=str(body.get("nonce", "")) if isinstance(body.get("nonce"), str) else "",
                )
                self._send_json(HTTPStatus.OK, session)
                return

            if path == "/api/v1/auth/apple":
                apple_user = str(body.get("user") or "").strip()
                identity_token = str(body.get("identityToken", "")).strip()
                nonce = body.get("nonce") if isinstance(body.get("nonce"), str) else ""
                session = self.db.sign_in_with_apple(
                    identity_token_b64=identity_token,
                    apple_user=apple_user,
                    device_id=str(body.get("deviceID", "ios-default")),
                    nonce=nonce,
                )
                self._send_json(HTTPStatus.OK, session)
                return

            if path == "/api/v1/auth/refresh":
                session = self.db.refresh_session(str(body.get("refreshToken", "")))
                self._send_json(HTTPStatus.OK, session)
                return

            if path == "/api/v1/auth/logout":
                resolved = self._require_auth_context()
                if not resolved:
                    return
                user_id, session_id = resolved
                if not session_id:
                    self._send_error_json(
                        HTTPStatus.BAD_REQUEST,
                        "BAD_REQUEST",
                        "API Key 认证不包含可注销的会话，请改用账号令牌或 logout-all",
                    )
                    return
                revoked = self.db.logout_session(user_id, session_id)
                self._send_json(HTTPStatus.OK, {"ok": True, "revokedSessions": revoked})
                return

            if path == "/api/v1/auth/logout-all":
                user_id = self._require_auth()
                if not user_id:
                    return
                revoked = self.db.logout_all_sessions(user_id)
                self._send_json(HTTPStatus.OK, {"ok": True, "revokedSessions": revoked})
                return

            if path == "/api/v1/auth/api-key/rotate":
                user_id = self._require_auth()
                if not user_id:
                    return
                self._send_json(HTTPStatus.OK, self.db.rotate_api_key(user_id))
                return

            if path == "/api/v1/auth/password/change":
                user_id = self._require_auth()
                if not user_id:
                    return
                res = self.db.rotate_password_and_e2ee_salt(
                    user_id,
                    current_password=str(body.get("currentPassword", "")) if isinstance(body.get("currentPassword"), str) else "",
                    new_password=str(body.get("newPassword", "")),
                    rotate_e2ee_salt=bool(body.get("rotateE2EESalt")),
                )
                self._send_json(HTTPStatus.OK, res)
                return

            if path == "/api/v1/compliance/consent":
                user_id = self._require_auth()
                if not user_id:
                    return
                res = self.db.record_consent(
                    user_id=user_id,
                    scope=str(body.get("scope", "typing_analytics")),
                    granted=bool(body.get("granted", True)),
                    ip=self._client_ip(),
                    policy_version=str(body.get("policyVersion", "2026.11-v1")),
                )
                self._send_json(HTTPStatus.OK, res)
                return

            if path == "/api/v1/sync/push":
                user_id = self._require_auth()
                if not user_id:
                    return
                changes = body.get("changes", []) if isinstance(body, dict) else []
                if not isinstance(changes, list):
                    raise BadRequestError("changes 必须为数组")
                if len(changes) > MAX_SYNC_PUSH_CHANGES:
                    raise BatchTooLargeError(f"单次同步变更条数不能超过 {MAX_SYNC_PUSH_CHANGES} 条")
                conflicts = self.db.sync_push(user_id, changes)
                self._send_json(
                    HTTPStatus.OK,
                    {"conflicts": conflicts, "accepted": len(changes) - len(conflicts)},
                )
                return

            if path == "/api/v1/analytics/typing-events":
                user_id = self._require_auth()
                if not user_id:
                    return
                if not self.db.has_analytics_consent(user_id):
                    raise ConsentRequiredError(
                        "未开启打字分析授权（typing_analytics），服务端已拒绝接收；请先在设置中显式授权"
                    )
                allowed, retry_after = self.db.consume_rate_limit(
                    f"analytics:typing-events:{user_id}", 120, ANALYTICS_RATE_WINDOW_SECONDS
                )
                if not allowed:
                    raise RateLimitedError("上报频率超限 (120次/时)", retry_after)
                raw_events = body.get("events", body.get("digests", [body] if "committedChars" in body else []))
                if not isinstance(raw_events, list):
                    raise ValueError("digests 必须为数组")
                if len(raw_events) > MAX_TYPING_EVENTS_BATCH:
                    raise BatchTooLargeError(f"单次上报事件不能超过 {MAX_TYPING_EVENTS_BATCH} 条")
                profile = self.db.ingest_typing_events(user_id, raw_events)
                self._send_json(HTTPStatus.OK, {"ingested": len(raw_events), "profile": profile})
                return

            if path == "/api/v1/analytics/api-usage":
                user_id = self._require_auth()
                if not user_id:
                    return
                if not self.db.has_analytics_consent(user_id):
                    raise ConsentRequiredError(
                        "未开启打字分析授权（typing_analytics），服务端已拒绝接收；请先在设置中显式授权"
                    )
                allowed, retry_after = self.db.consume_rate_limit(
                    f"analytics:api-usage:{user_id}", 120, ANALYTICS_RATE_WINDOW_SECONDS
                )
                if not allowed:
                    raise RateLimitedError("上报频率超限 (120次/时)", retry_after)
                raw_logs = body.get("logs")
                if raw_logs is not None:
                    if not isinstance(raw_logs, list):
                        raise ValueError("logs 必须为数组")
                    if len(raw_logs) > MAX_API_USAGE_BATCH:
                        raise BatchTooLargeError(f"单次 API 用量上报不能超过 {MAX_API_USAGE_BATCH} 条")
                    # Validate all eventIDs before writing anything so invalid entries never partially apply.
                    for log_item in raw_logs:
                        if isinstance(log_item, dict):
                            normalize_event_id(log_item.get("eventID"))
                    dict_logs = [item for item in raw_logs if isinstance(item, dict)]
                    if dict_logs:
                        profile = self.db.ingest_api_usage_batch(user_id, dict_logs)
                    else:
                        profile = self.db.get_typing_habit_profile(user_id)
                else:
                    profile = self.db.ingest_api_usage(user_id, body)
                self._send_json(HTTPStatus.OK, {"recorded": True, "profile": profile})
                return

            if path == "/api/v1/analytics/lexicon-habits":
                user_id = self._require_auth()
                if not user_id:
                    return
                if not self.db.has_analytics_consent(user_id):
                    raise ConsentRequiredError(
                        "未开启打字分析授权（typing_analytics），服务端已拒绝接收；请先在设置中显式授权"
                    )
                allowed, retry_after = self.db.consume_rate_limit(
                    f"analytics:lexicon-habits:{user_id}", 30, ANALYTICS_RATE_WINDOW_SECONDS
                )
                if not allowed:
                    raise RateLimitedError("上报频率超限 (30次/时)", retry_after)
                validate_lexicon_habits_payload(body)
                profile = self.db.analyze_lexicon_habits(user_id, body)
                self._send_json(HTTPStatus.OK, {"analyzed": True, "profile": profile})
                return

            self._send_error_json(HTTPStatus.NOT_FOUND, "NOT_FOUND", f"未知接口: {path}")
        except AmbiguousAccountError as exc:
            self._send_error_json(HTTPStatus.CONFLICT, "AMBIGUOUS_ACCOUNT", str(exc))
        except ConflictError as exc:
            self._send_error_json(HTTPStatus.CONFLICT, "CREDENTIAL_EXISTS", str(exc))
        except AppleClientIDNotConfiguredError as exc:
            self._send_error_json(HTTPStatus.SERVICE_UNAVAILABLE, "APPLE_CLIENT_ID_NOT_CONFIGURED", str(exc))
        except InvalidAppleTokenError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "INVALID_APPLE_TOKEN", str(exc))
        except StepUpRequiredError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "STEP_UP_REQUIRED", str(exc))
        except InvalidChallengeError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "INVALID_CHALLENGE", str(exc))
        except AuthCodeInvalidError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "AUTH_CODE_INVALID", str(exc))
        except ChallengeMismatchError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "CHALLENGE_MISMATCH", str(exc))
        except InvalidWebAuthnAssertionError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "INVALID_WEBAUTHN_ASSERTION", str(exc))
        except ExpiredChallengeError as exc:
            self._send_error_json(HTTPStatus.BAD_REQUEST, "EXPIRED_CHALLENGE", str(exc))
        except WeakPasswordError as exc:
            self._send_error_json(HTTPStatus.BAD_REQUEST, "WEAK_PASSWORD", str(exc))
        except PayloadTooLargeError as exc:
            self._send_payload_too_large(str(exc))
        except InvalidJSONBodyError as exc:
            self._send_error_json(HTTPStatus.BAD_REQUEST, "INVALID_JSON", str(exc))
        except BatchTooLargeError as exc:
            self._send_error_json(HTTPStatus.BAD_REQUEST, "BATCH_TOO_LARGE", str(exc))
        except BadRequestError as exc:
            self._send_error_json(HTTPStatus.BAD_REQUEST, "BAD_REQUEST", str(exc), extra_fields=exc.extra_fields)
        except RateLimitedError as exc:
            self._send_error_json(
                HTTPStatus.TOO_MANY_REQUESTS,
                "RATE_LIMITED",
                str(exc),
                extra_headers={"Retry-After": str(exc.retry_after)},
            )
        except ConsentRequiredError as exc:
            self._send_error_json(HTTPStatus.FORBIDDEN, "CONSENT_REQUIRED", str(exc))
        except UnauthorizedServiceKeyError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "UNAUTHORIZED", str(exc))
        except PermissionError as exc:
            self._send_error_json(HTTPStatus.UNAUTHORIZED, "AUTH_FAILED", str(exc))
        except ValueError as exc:
            self._send_error_json(HTTPStatus.BAD_REQUEST, "INVALID_INPUT", str(exc))
        except Exception:
            self._handle_internal_error()

    def do_DELETE(self) -> None:
        self._cached_request_id = None
        self._idem_capture = None
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path

        try:
            if path == "/api/v1/analytics/habits":
                user_id = self._require_auth()
                if not user_id:
                    return
                profile = self.db.clear_typing_habits(user_id)
                self._send_json(HTTPStatus.OK, {"cleared": True, "profile": profile})
                return

            if path == "/api/v1/compliance/account":
                user_id = self._require_auth()
                if not user_id:
                    return
                self._send_json(HTTPStatus.OK, self.db.delete_account_cascade(user_id))
                return

            if path.startswith("/api/v1/community/packs/") or path.startswith("/api/v1/community/lexicons/"):
                # 对齐 Cloudflare Worker 端的社区词包删除接口(仅需管理员权限)
                if not self._require_admin_if_configured():
                    return
                pack_id = urllib.parse.unquote(path.rsplit("/", 1)[-1])
                if not self.db.delete_community_pack(pack_id):
                    self._send_error_json(HTTPStatus.NOT_FOUND, "PACK_NOT_FOUND", f"未找到社区词包: {pack_id}")
                    return
                self._send_json(HTTPStatus.OK, {"ok": True, "deleted": pack_id})
                return

            self._send_error_json(HTTPStatus.NOT_FOUND, "NOT_FOUND", f"未知接口: {path}")
        except Exception:
            self._handle_internal_error()

    def do_PATCH(self) -> None:
        self._cached_request_id = None
        self._idem_capture = None
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path

        try:
            raw_body, body = self._read_raw_and_json_body()

            if path == "/api/v1/me":
                # 对齐 Cloudflare Worker 端 `PATCH /api/v1/me`:更新用户昵称
                user_id = self._require_auth()
                if not user_id:
                    return
                username = str(body.get("username", ""))
                try:
                    updated = self.db.update_username(user_id, username)
                except ValueError as exc:
                    self._send_error_json(HTTPStatus.BAD_REQUEST, "BAD_REQUEST", str(exc))
                    return
                self._send_json(HTTPStatus.OK, {"ok": True, "username": updated})
                return

            self._send_error_json(HTTPStatus.NOT_FOUND, "NOT_FOUND", f"未知接口: {path}")
        except PayloadTooLargeError as exc:
            self._send_payload_too_large(str(exc))
        except InvalidJSONBodyError as exc:
            self._send_error_json(HTTPStatus.BAD_REQUEST, "INVALID_JSON", str(exc))
        except Exception:
            self._handle_internal_error()


def create_server(
    host: str,
    port: int,
    db_path: Path,
    quiet: bool = False,
    allow_insecure_local_admin: bool = False,
) -> ThreadingHTTPServer:
    db = LingxiDatabase(db_path)

    class BoundHandler(LingxiHTTPRequestHandler):
        pass

    BoundHandler.db = db
    httpd = ThreadingHTTPServer((host, port), BoundHandler)
    setattr(httpd, "quiet_logs", quiet)
    setattr(httpd, "allow_insecure_local_admin", bool(allow_insecure_local_admin and host in ("127.0.0.1", "localhost")))
    return httpd


def run_self_test() -> None:
    """端到端自检：启动真实 HTTP 服务，覆盖全部 8 部分架构规范（Auth + LWW Sync + 跨屏剪贴板接力 + M4 社区词库 + L3 防重放 + L4 跨租户 403 + B端 API 审计 + GDPR 导出注销 + Web 控制台）。"""
    with tempfile.TemporaryDirectory() as tmpdir:
        db_file = Path(tmpdir) / "test_lingxi_v4.sqlite3"
        server = create_server("127.0.0.1", 0, db_file, quiet=True)
        port = server.server_address[1]
        base_url = f"http://127.0.0.1:{port}"
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()

        def request_json(method: str, path: str, payload: Optional[Dict[str, Any]] = None, headers: Optional[Dict[str, str]] = None) -> Tuple[int, Dict[str, Any]]:
            req_headers = {"Content-Type": "application/json"}
            if headers:
                req_headers.update(headers)
            data = json.dumps(payload).encode("utf-8") if payload is not None else None
            req = urllib.request.Request(base_url + path, data=data, headers=req_headers, method=method)
            try:
                with urllib.request.urlopen(req, timeout=5) as resp:
                    return resp.status, json.loads(resp.read().decode("utf-8"))
            except urllib.error.HTTPError as err:
                return err.code, json.loads(err.read().decode("utf-8"))

        try:
            # 1. 健康检查（最小化公开字段，不泄漏用户/同步计数）与 Web 控制台看板可访问性
            code, health = request_json("GET", "/api/v1/health")
            assert code == 200 and health["status"] == "ok" and health["version"] == SERVER_VERSION
            assert "users" not in health and "syncRecords" not in health, f"Health must not expose private counts: {health}"
            with urllib.request.urlopen(base_url + "/dashboard", timeout=5) as dash_resp:
                dash_html = dash_resp.read().decode("utf-8")
                assert dash_resp.status == 200 and "跨设备实时剪贴板接力" in dash_html

            # 2. 注册账号并获取 JWT + 专属 API Key
            code, reg = request_json(
                "POST",
                "/api/v1/auth/register",
                {"email": "dev@lingxi.im", "username": "灵犀极客", "password": "secure-password-123", "deviceID": "iphone-16-pro"},
            )
            assert code == 201
            access_token = reg["accessToken"]
            refresh_token = reg["refreshToken"]
            api_key = reg["apiKey"]
            bearer = {"Authorization": f"Bearer {access_token}"}
            api_key_hdr = {"X-API-Key": api_key}

            # 2.5 分析上报默认 fail-closed：未显式授权必须 403 CONSENT_REQUIRED
            code, consent_blocked = request_json(
                "POST",
                "/api/v1/analytics/typing-events",
                {"digests": [{"durationSeconds": 5, "committedChars": 1, "committedWords": 1}]},
                headers=api_key_hdr,
            )
            assert code == 403, f"Analytics without consent must return 403, got {code}: {consent_blocked}"
            assert consent_blocked.get("error", {}).get("code") == "CONSENT_REQUIRED"
            code, consent_res = request_json(
                "POST",
                "/api/v1/compliance/consent",
                {"scope": "typing_analytics", "granted": True, "policyVersion": "2026.11-v1"},
                headers=bearer,
            )
            assert code == 200 and consent_res["granted"] is True

            # 3. L4 跨租户隔离权限测试：尝试读取其他 user_id 必须返回 403 Forbidden
            code, cross_err = request_json("GET", "/api/v1/auth/me?user_id=other-tenant-uuid", headers=bearer)
            assert code == 403, f"Cross-tenant access must return 403, got {code}: {cross_err}"

            # 4. L3 请求签名与防重放拦截验证
            raw_payload = {"digests": [{"durationSeconds": 10, "committedChars": 30, "committedWords": 12}]}
            body_bytes = json.dumps(raw_payload).encode("utf-8")
            ts_now = str(int(time.time()))
            nonce_1 = secrets.token_hex(12)
            sig = hmac.new(api_key.encode("utf-8"), body_bytes + f"|{ts_now}|{nonce_1}".encode("utf-8"), hashlib.sha256).hexdigest()
            sig_headers = {
                "X-API-Key": api_key,
                "X-Lingxi-Timestamp": ts_now,
                "X-Lingxi-Nonce": nonce_1,
                "X-Lingxi-Signature": sig,
            }
            code, signed_ok = request_json("POST", "/api/v1/analytics/typing-events", raw_payload, headers=sig_headers)
            assert code == 200, f"Valid L3 HMAC signature failed: {signed_ok}"
            # 重放相同 Nonce 必须返回 401
            code, replay_blocked = request_json("POST", "/api/v1/analytics/typing-events", raw_payload, headers=sig_headers)
            assert code == 401, f"Replay with duplicate nonce must be rejected with 401, got {code}"

            # 5. 跨设备剪贴板接力 v2：高熵通道密钥鉴权 + 强制 LXRL2 密文（拒绝明文/旧格式/猜码）
            relay_secret = _b64url_encode(secrets.token_bytes(32))
            relay_hdr = {"X-Relay-Channel-Secret": relay_secret}
            relay_item_id = secrets.token_hex(16)
            relay_exp = int(time.time()) + 600
            relay_payload = {
                "itemId": relay_item_id,
                "ciphertext": "LXRL2:" + base64.b64encode(b"\x00" * 12 + secrets.token_bytes(40)).decode("ascii"),
                "senderDevice": "MacBook Pro",
                "expiresAt": relay_exp,
            }
            code, unauth_relay = request_json("POST", "/api/v1/relay/clipboard", relay_payload)
            assert code == 401, f"Relay without channel secret must return 401, got {code}: {unauth_relay}"
            code, plain_relay = request_json(
                "POST",
                "/api/v1/relay/clipboard",
                {"pairCode": "886699", "contentText": "identity 11010519900307281X plaintext"},
                headers=relay_hdr,
            )
            assert code == 400, f"Plaintext / legacy relay payload must be rejected with 400, got {code}: {plain_relay}"
            code, relay_created = request_json("POST", "/api/v1/relay/clipboard", relay_payload, headers=relay_hdr)
            assert code == 201 and relay_created["itemId"] == relay_item_id
            code, relay_pulled = request_json("GET", "/api/v1/relay/clipboard", headers=relay_hdr)
            assert code == 200 and relay_pulled["items"][0]["itemId"] == relay_item_id
            code, relay_guess = request_json("GET", "/api/v1/relay/clipboard?code=886699")
            assert code == 401, f"Legacy query-string pair code must be rejected with 401, got {code}: {relay_guess}"

            # 6. M4 词库社区 TSV 订阅仓库验证
            code, packs_res = request_json("GET", "/api/v1/community/lexicons")
            assert code == 200 and len(packs_res["packs"]) >= 4
            code, tech_pack = request_json("GET", "/api/v1/community/lexicons/tech_dev")
            assert code == 200 and "端到端加密" in tech_pack["tsv"]

            # 7. 重要数据 LWW 同步 + 冲突保护
            code, push1 = request_json(
                "POST",
                "/api/v1/sync/push",
                {
                    "changes": [
                        {
                            "namespace": "settings",
                            "key": "main",
                            "ciphertext": base64.b64encode(b'{"inputScheme":"xiaohe"}').decode("ascii"),
                            "lamportTS": 10,
                            "deviceID": "device-B",
                            "tombstone": False,
                            "schemaVersion": 1,
                        }
                    ]
                },
                headers=bearer,
            )
            assert code == 200 and push1["accepted"] == 1
            code, push_conflict = request_json(
                "POST",
                "/api/v1/sync/push",
                {
                    "changes": [
                        {
                            "namespace": "settings",
                            "key": "main",
                            "ciphertext": base64.b64encode(b'{"inputScheme":"quanpin"}').decode("ascii"),
                            "lamportTS": 5,
                            "deviceID": "device-A",
                            "tombstone": False,
                            "schemaVersion": 1,
                        }
                    ]
                },
                headers=bearer,
            )
            assert code == 200 and len(push_conflict["conflicts"]) == 1

            # 8. 实时打字习惯 + 易混音矩阵 + 词库领域分析
            code, habit_res = request_json(
                "POST",
                "/api/v1/analytics/typing-events",
                {
                    "digests": [
                        {
                            "durationSeconds": 60,
                            "committedChars": 180,
                            "committedWords": 65,
                            "deleteCount": 22,
                            "undoLearnCount": 5,
                            "glideWords": 15,
                            "typoCorrectedCount": 7,
                            "schemeID": "xiaohe",
                            "layoutID": "qwerty26",
                            "activeHour": 23,
                            "confusionCounts": {"zh_z": 4, "an_ang": 2},
                        }
                    ]
                },
                headers=api_key_hdr,
            )
            assert code == 200
            assert habit_res["profile"]["confusionMatrix"]["zh_z"] == 4
            assert any(r["settingKey"] == "fuzzy.zhZ" for r in habit_res["profile"]["tuningRecommendations"])

            code, lex_res = request_json(
                "POST",
                "/api/v1/analytics/lexicon-habits",
                {"words": ["微服务架构", "数据库索引", "后端接口部署", "算法模型编译"], "preferredTone": "专业简练"},
                headers=api_key_hdr,
            )
            assert code == 200 and lex_res["profile"]["domainAffinity"]["primaryDomain"] == "科技与研发"

            # 9. GDPR / 个保法合规：默认 analytics_opt_in = False，先显式授权再测试 B 端聚合队列
            code, consent_res = request_json(
                "POST",
                "/api/v1/compliance/consent",
                {"scope": "typing_analytics", "granted": True, "policyVersion": "2026.11-v1"},
                headers=bearer,
            )
            assert code == 200 and consent_res["granted"] is True

            # 10 & 11. 管理端 fail-closed 门禁（未配置 503 -> 配置后无令牌 401 -> 携带令牌 200/201）+ B 端企业 API 审计
            prev_admin_token = os.environ.get("LINGXI_ADMIN_TOKEN")
            os.environ.pop("LINGXI_ADMIN_TOKEN", None)
            try:
                code_503, err_503 = request_json("GET", "/api/v1/dashboard/overview")
                assert code_503 == 503 and err_503.get("error", {}).get("code") == "ADMIN_NOT_CONFIGURED", (
                    f"Admin overview must fail-closed with 503 when unset, got {code_503}: {err_503}"
                )
                code_b2b_503, _ = request_json("POST", "/api/v1/b2b/clients", {"org": "未配置令牌测试"})
                assert code_b2b_503 == 503, f"B2B client creation must fail-closed with 503 when unset, got {code_b2b_503}"

                os.environ["LINGXI_ADMIN_TOKEN"] = "selftest-admin-secret"
                admin_hdr = {"X-Admin-Token": "selftest-admin-secret"}

                code_unauth, _ = request_json("GET", "/api/v1/dashboard/overview")
                assert code_unauth == 401, f"Admin overview must return 401 when LINGXI_ADMIN_TOKEN is set, got {code_unauth}"
                code_auth, ov = request_json("GET", "/api/v1/dashboard/overview", headers=admin_hdr)
                assert code_auth == 200 and "stats" in ov and ov["version"] == SERVER_VERSION
                code_b2b_block, _ = request_json("POST", "/api/v1/b2b/clients", {"org": "未授权测试"})
                assert code_b2b_block == 401, f"B2B client creation must require admin token when configured, got {code_b2b_block}"

                code, b2b_client = request_json(
                    "POST",
                    "/api/v1/b2b/clients",
                    {"org": "灵犀企业分析伙伴", "scopes": "profile:read,aggregate:read"},
                    headers=admin_hdr,
                )
                assert code == 201 and b2b_client["serviceKey"].startswith("lxb_live_")
                code, b2b_agg = request_json(
                    "GET",
                    "/api/v1/b2b/aggregate-profiles",
                    headers={"X-Service-Key": b2b_client["serviceKey"]},
                )
                assert code == 200 and b2b_agg["auditLogged"] is True and b2b_agg["optedInCohortSize"] >= 1
            finally:
                if prev_admin_token is None:
                    os.environ.pop("LINGXI_ADMIN_TOKEN", None)
                else:
                    os.environ["LINGXI_ADMIN_TOKEN"] = prev_admin_token

            code, exported = request_json("GET", "/api/v1/compliance/export", headers=bearer)
            assert code == 200 and exported["format"] == "LINGXI-GDPR-PORTABLE-EXPORT"
            assert len(exported["consentAuditTrail"]) >= 1
            assert lex_res["profile"]["domainAffinity"].get("topTerms") == [], "Zero-knowledge: topTerms must not persist plaintext words"

            # 未签名 / 缺少挑战参数的硬件登录必须被拒绝（防止串号与认证绕过）
            code_hw_bad, _ = request_json(
                "POST",
                "/api/v1/auth/apple-device",
                {"hardwareID": "hw_test_0123456789abcdef", "username": "伪造用户"},
            )
            assert code_hw_bad == 400, f"Unsigned hardware login must return 400, got {code_hw_bad}"

            # 使用真实 NIST P-256 ECDSA 签名验证硬件密钥登录：必须先取一次性挑战，再签 "lingxi-apple-device.v1|<hw>|<nonce>|<ts>"
            priv_d = 0x1A2B3C4D5E6F77889900AABBCCDDEEFF112233445566778899AABBCCDDEEFF01
            pub_pt = _p256_scalar_mult(priv_d, _P256_G)
            assert pub_pt is not None
            pub_x963 = b"\x04" + pub_pt[0].to_bytes(32, "big") + pub_pt[1].to_bytes(32, "big")
            hw_id = hashlib.sha256(pub_x963).hexdigest()[:32]
            code_ch, hw_challenge = request_json("POST", "/api/v1/auth/apple-device/challenge", {"hardwareID": hw_id})
            assert code_ch == 200 and hw_challenge.get("nonce") and hw_challenge.get("challengeID"), f"Hardware challenge failed: {code_ch} {hw_challenge}"
            hw_ts = int(time.time())
            hw_msg = f"lingxi-apple-device.v1|{hw_id}|{hw_challenge['nonce']}|{hw_ts}"
            z = int.from_bytes(hashlib.sha256(hw_msg.encode("utf-8")).digest(), "big") % _P256_N
            k = 0x0F1E2D3C4B5A69788796A5B4C3D2E1F00123456789ABCDEF0123456789ABCDEF
            k_pt = _p256_scalar_mult(k, _P256_G)
            assert k_pt is not None
            r_val = k_pt[0] % _P256_N
            s_val = (pow(k, _P256_N - 2, _P256_N) * (z + r_val * priv_d)) % _P256_N
            sig_raw = r_val.to_bytes(32, "big") + s_val.to_bytes(32, "big")
            hw_payload = {
                "hardwareID": hw_id,
                "publicKeyRawB64": _b64url_encode(pub_x963),
                "signatureB64": _b64url_encode(sig_raw),
                "timestamp": hw_ts,
                "challengeID": hw_challenge["challengeID"],
                "nonce": hw_challenge["nonce"],
                "username": "Apple 硬件用户",
                "deviceID": "iphone-16-pro",
            }
            code_hw, hw_res = request_json("POST", "/api/v1/auth/apple-device", hw_payload)
            assert code_hw == 200 and hw_res.get("accessToken"), f"Signed hardware login failed: {code_hw} {hw_res}"
            # 同一挑战/签名重放必须被拒
            code_hw_replay, hw_replay = request_json("POST", "/api/v1/auth/apple-device", hw_payload)
            assert code_hw_replay == 401 and hw_replay.get("error", {}).get("code") == "INVALID_CHALLENGE", f"Hardware replay must fail 401 INVALID_CHALLENGE: {code_hw_replay} {hw_replay}"

            # 改密接口必须校验当前密码（step-up）并返回 e2eeSalt/newE2eeSalt 与轮换后的 apiKey
            code_pw_missing, pw_missing = request_json("POST", "/api/v1/auth/password/change", {"newPassword": "newpassword123"}, headers=bearer)
            assert code_pw_missing == 401 and pw_missing.get("error", {}).get("code") == "STEP_UP_REQUIRED", f"Password change without currentPassword must 401 STEP_UP_REQUIRED: {code_pw_missing} {pw_missing}"
            code_pw, pw_res = request_json(
                "POST",
                "/api/v1/auth/password/change",
                {"currentPassword": "secure-password-123", "newPassword": "newpassword123", "rotateE2EESalt": True},
                headers=bearer,
            )
            assert code_pw == 200 and pw_res.get("e2eeSalt") and pw_res.get("newE2eeSalt") == pw_res.get("e2eeSalt")
            assert pw_res.get("apiKey", "").startswith("lx_live_") and pw_res.get("apiKeyPrefix"), f"Password change must rotate API key: {pw_res}"
            assert pw_res.get("sessionsRevoked") is True and pw_res.get("rotatedAt")

            # 12. L5 运维安全：数据库在线热备快照与恢复演练校验（"不演练的备份等于没有"）
            drill_report = run_backup_and_restore_drill(db_file)
            assert drill_report["integrityCheck"] == "ok" and drill_report["restoredTables"] >= 11

            print("OK  Lingxi Cloud Server v4.0 Full-Spec Self-Test: ALL PASSED (8/8 Architecture Sections + Admin Guard + L5 Backup Drill Verified)")
        finally:
            server.shutdown()
            server.server_close()


def _file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _normalize_sqlite_schema(conn: sqlite3.Connection) -> List[Tuple[str, str, str]]:
    rows = conn.execute(
        "SELECT type, name, COALESCE(sql, '') FROM sqlite_master "
        "WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name"
    ).fetchall()
    return [(str(r[0]), str(r[1]), " ".join(str(r[2]).split())) for r in rows]


def _table_row_counts(conn: sqlite3.Connection) -> Dict[str, int]:
    tables = [
        str(r[0])
        for r in conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name"
        ).fetchall()
    ]
    return {tbl: int(conn.execute(f'SELECT COUNT(*) FROM "{tbl}"').fetchone()[0]) for tbl in tables}


def _fk_violations(conn: sqlite3.Connection) -> List[Any]:
    rows = conn.execute("PRAGMA foreign_key_check").fetchall()
    return [tuple(r) for r in rows]


def run_backup_and_restore_drill(db_path: Path, snapshot_out: Optional[Path] = None) -> Dict[str, Any]:
    """L5 安全体系：SQLite 在线热快照 + 独立沙盒恢复演练。

    校验项：
      - 快照文件与恢复副本的 SHA-256 完全一致；
      - PRAGMA integrity_check 与 PRAGMA foreign_key_check 在快照和恢复副本上均通过；
      - sqlite_master 归一化 schema（表/索引/触发器 DDL）在快照与恢复副本间一致；
      - 每张表行数在快照与恢复副本间一致（与实时源库解耦，避免演练期间写入造成误报）。
    """
    with tempfile.TemporaryDirectory() as drill_dir:
        snap_file = snapshot_out or (Path(drill_dir) / f"lingxi_snapshot_{int(time.time())}.sqlite3")
        snap_file = Path(snap_file)
        snap_file.parent.mkdir(parents=True, exist_ok=True)
        restored_file = Path(drill_dir) / "lingxi_restored_verify.sqlite3"

        src_conn = sqlite3.connect(str(db_path))
        snap_conn = sqlite3.connect(str(snap_file))
        try:
            src_conn.backup(snap_conn)
        finally:
            snap_conn.close()
            src_conn.close()

        # Snapshot file is now closed; hash it before restoring.
        snapshot_sha256 = _file_sha256(snap_file)

        snap_read = sqlite3.connect(str(snap_file))
        restore_conn = sqlite3.connect(str(restored_file))
        try:
            snap_read.backup(restore_conn)
        finally:
            snap_read.close()
            restore_conn.close()

        # Restored copy is closed/flushed; hash must equal the snapshot hash.
        restored_sha256 = _file_sha256(restored_file)

        snap_check = sqlite3.connect(str(snap_file))
        rest_check = sqlite3.connect(str(restored_file))
        try:
            snap_integrity_rows = [r[0] for r in snap_check.execute("PRAGMA integrity_check").fetchall()]
            rest_integrity_rows = [r[0] for r in rest_check.execute("PRAGMA integrity_check").fetchall()]
            integrity = "ok" if (snap_integrity_rows == ["ok"] and rest_integrity_rows == ["ok"]) else "; ".join(
                [str(x) for x in (snap_integrity_rows + rest_integrity_rows)]
            )
            snap_fk = _fk_violations(snap_check)
            rest_fk = _fk_violations(rest_check)
            foreign_key_check: Any = "ok" if (not snap_fk and not rest_fk) else [list(x) for x in (snap_fk + rest_fk)]

            snap_schema = _normalize_sqlite_schema(snap_check)
            rest_schema = _normalize_sqlite_schema(rest_check)
            schema_match = snap_schema == rest_schema

            snap_counts = _table_row_counts(snap_check)
            rest_counts = _table_row_counts(rest_check)
            tables = sorted(rest_counts.keys())
            counts_match = snap_counts == rest_counts
            assert counts_match, f"Table row counts differ after restore drill: snapshot={snap_counts} restored={rest_counts}"
            assert schema_match, "Normalized sqlite_master schema differs between snapshot and restored copy"
            assert integrity == "ok", f"integrity_check failed: {integrity}"
            assert foreign_key_check == "ok", f"foreign_key_check failed: {foreign_key_check}"
            assert restored_sha256 == snapshot_sha256, "Restored copy SHA-256 differs from snapshot"

            return {
                "status": "verified",
                "integrityCheck": integrity,
                "foreignKeyCheck": foreign_key_check,
                "schemaMatch": schema_match,
                "countsMatch": counts_match,
                "tables": tables,
                "tableCounts": rest_counts,
                "snapshotSha256": snapshot_sha256,
                "restoredSha256": restored_sha256,
                "restoredTables": len(tables),
                "snapshotPath": str(snap_file),
            }
        finally:
            snap_check.close()
            rest_check.close()


def main() -> None:
    parser = argparse.ArgumentParser(description="Lingxi IME Cloud Backend Server v4.0")
    parser.add_argument("--host", default="127.0.0.1", help="监听地址 (默认 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8787, help="监听端口 (默认 8787)")
    parser.add_argument("--db", default=str(DEFAULT_DB_PATH), help="SQLite 数据库文件路径")
    parser.add_argument("--self-test", action="store_true", help="运行端到端全链路自检测试并退出")
    parser.add_argument("--backup-drill", action="store_true", help="执行 L5 数据库热快照与恢复演练校验")
    parser.add_argument(
        "--allow-insecure-local-admin",
        action="store_true",
        help="仅限 127.0.0.1/localhost 本地开发：未配置 LINGXI_ADMIN_TOKEN 时允许访问管理接口",
    )
    args = parser.parse_args()

    if args.self_test:
        run_self_test()
        return

    if args.backup_drill:
        db_p = Path(args.db)
        LingxiDatabase(db_p)
        res = run_backup_and_restore_drill(db_p)
        print(f"OK  L5 Backup & Restore Drill Verified: {json.dumps(res, ensure_ascii=False)}")
        return

    httpd = create_server(
        args.host,
        args.port,
        Path(args.db),
        allow_insecure_local_admin=args.allow_insecure_local_admin,
    )
    lan_ip = detect_lan_ip()
    print(f"灵犀输入法云端服务与 Web 控制台已启动 (DB: {args.db})")
    print(f"  - 本机 Web 控制台: http://127.0.0.1:{args.port}/dashboard")
    print(f"  - iPhone 局域网接入地址: http://{lan_ip}:{args.port}")
    if args.host in ("127.0.0.1", "localhost"):
        print("  提示: 如需同一 Wi-Fi 下的 iPhone 直连，请使用 --host 0.0.0.0 启动。")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n正在关闭服务...")
        httpd.shutdown()


if __name__ == "__main__":
    main()
