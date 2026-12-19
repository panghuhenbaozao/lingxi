#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Read-only production backend probe.

Checks the things that source review cannot prove:
1. /api/v1/health must not expose user/record counts, and must match the expected
   version (and commit when given).
2. /api/v1/dashboard/overview must be fail-closed (503 without ADMIN_TOKEN,
   401/403 when configured). HTTP 200 is a release blocker.
3. The Pages entrypoint must actually proxy to the Worker: every request through
   lingxi-ime.pages.dev must carry the X-Lingxi-Pages-Proxy response header, so a
   stale independent Pages deployment cannot silently serve old code again.
4. Optional authenticated check: with --admin-token-file, a correct admin token
   must receive 200 on overview (proving ADMIN_TOKEN was deployed intact).
5. Optional --contract checks: non-mutating probes of the auth-hardened
   endpoints (no credentials are sent, no records are created):
   - POST /api/v1/auth/apple-device with no body/challenge -> 400/401
   - POST /api/v1/auth/passkey/challenge with invalid mode/state -> 400
   - POST /api/v1/auth/passkey/exchange with a forged code -> 401
   - GET  /api/v1/b2b/aggregate-profiles without X-Service-Key -> 401
   - GET  /api/v1/sync/pull without auth -> 401
   These are opt-in (--contract) so existing/manual invocations keep their
   previous default behavior. Each endpoint is hit at most once per attempt per
   base URL, well below the Worker/Python auth rate limits (20/min, 30/min).

The probe NEVER writes user data and never logs tokens/admin tokens. With
--report-json <path> it writes a structured, secret-free report that
Tools/check_release_evidence.py can validate for a release commit.

Usage:
    python Tools/probe_backend.py
    python Tools/probe_backend.py --expect-version 5.3.0 --expect-commit abcdef123456
    python Tools/probe_backend.py --url https://example.com
    python Tools/probe_backend.py --admin-token-file ~/.lingxi-secrets/admin-token.txt
    python Tools/probe_backend.py --contract --expect-version 5.3.0 \
        --expect-commit abcdef123456 --report-json probe-report-production.json
"""

from __future__ import annotations

import argparse
import datetime
import json
import pathlib
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

DEFAULT_URLS = [
    "https://lingxi-ime.pages.dev",
    "https://lingxi-cloud.1455952.workers.dev",
]

PAGES_HOST = "lingxi-ime.pages.dev"
PAGES_PROXY_HEADER = "X-Lingxi-Pages-Proxy"

ALLOWED_HEALTH_KEYS = {"ok", "status", "service", "version", "commit"}
SENSITIVE_HEALTH_KEYS = {
    "users", "optedInUsers", "syncRecords", "activeDevices",
    "habitEvents", "aiApiLogs", "b2bClients", "b2bBillableUnits",
    "avgAiLatencyMs", "timestamp",
}

# (name, method, path, json_body, expected_statuses, description)
# Every request is deliberately invalid/unauthenticated so no state is created:
# - apple-device has no body -> rejected before any challenge/user write;
# - passkey/challenge has an invalid mode/state -> rejected before any INSERT;
# - passkey/exchange uses a malformed forged code -> rejected by the format
#   guard before the expired-code cleanup query runs;
# - b2b aggregate without X-Service-Key and sync/pull without auth -> 401.
CONTRACT_CHECKS = (
    (
        "contract_apple_device_requires_challenge",
        "POST",
        "/api/v1/auth/apple-device",
        None,
        (400, 401),
        "apple-device without challenge params must not return 200/500",
    ),
    (
        "contract_passkey_challenge_rejects_invalid",
        "POST",
        "/api/v1/auth/passkey/challenge",
        {"mode": "invalid-mode", "state": "invalid-state"},
        (400,),
        "passkey challenge must reject invalid mode/state with 400",
    ),
    (
        "contract_passkey_exchange_rejects_forged",
        "POST",
        "/api/v1/auth/passkey/exchange",
        {
            "code": "forged-code",
            "state": "forged-state",
            "deviceID": "probe",
            "codeVerifier": "forged-verifier",
        },
        (401,),
        "passkey exchange must reject a forged code with 401",
    ),
    (
        "contract_b2b_aggregate_requires_service_key",
        "GET",
        "/api/v1/b2b/aggregate-profiles",
        None,
        (401,),
        "b2b aggregate profiles must require X-Service-Key",
    ),
    (
        "contract_sync_pull_requires_auth",
        "GET",
        "/api/v1/sync/pull?namespace=settings&since=0&limit=1",
        None,
        (401,),
        "sync pull must require authentication",
    ),
)

REPORT_SCHEMA_VERSION = 1


def fetch(
    url: str,
    timeout: float = 15.0,
    headers: dict | None = None,
    method: str = "GET",
    json_body: object | None = None,
) -> tuple[int, dict, dict]:
    sep = "&" if "?" in url else "?"
    busted_url = f"{url}{sep}_probe={int(time.time() * 1000)}"
    request_headers = {
        "User-Agent": "lingxi-probe/1.0",
        "Cache-Control": "no-cache",
        "Pragma": "no-cache",
    }
    if headers:
        request_headers.update(headers)
    data = None
    upper_method = method.upper()
    if json_body is not None:
        data = json.dumps(json_body).encode("utf-8")
        request_headers.setdefault("Content-Type", "application/json")
    elif upper_method in ("POST", "PUT", "PATCH"):
        data = b""
        request_headers.setdefault("Content-Type", "application/json")
    request = urllib.request.Request(busted_url, data=data, headers=request_headers, method=upper_method)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read(256 * 1024)
            return response.status, json.loads(raw.decode("utf-8", errors="replace")), dict(response.headers.items())
    except urllib.error.HTTPError as error:
        raw = error.read(256 * 1024)
        try:
            body = json.loads(raw.decode("utf-8", errors="replace"))
        except Exception:
            body = {}
        return error.code, body, dict(error.headers.items())


def header_value(headers: dict, name: str) -> str | None:
    lowered = name.lower()
    for key, value in headers.items():
        if key.lower() == lowered:
            return value
    return None


def error_code(body: object) -> str:
    if isinstance(body, dict):
        error = body.get("error")
        if isinstance(error, dict):
            return str(error.get("code", "-"))
    return "-"


def record_check(
    records: list[dict] | None,
    base: str,
    name: str,
    method: str,
    path: str,
    status: int | None,
    expected: str,
    ok: bool,
    detail: str = "",
) -> None:
    if records is None:
        return
    records.append(
        {
            "base": base,
            "name": name,
            "method": method,
            "path": path,
            "status": status,
            "expected": expected,
            "ok": bool(ok),
            "detail": detail,
        }
    )


def probe_pages_proxy(
    base: str,
    headers: dict,
    issues: list[str],
    records: list[dict] | None = None,
    status: int | None = None,
) -> None:
    host = urllib.parse.urlparse(base).hostname or ""
    if host != PAGES_HOST and not host.endswith("." + PAGES_HOST):
        return
    marker = header_value(headers, PAGES_PROXY_HEADER)
    print(f"pages proxy: {PAGES_PROXY_HEADER}={marker or '-'}")
    ok = bool(marker)
    if not ok:
        issues.append(
            f"{base} is missing {PAGES_PROXY_HEADER}; Pages may be serving an independent/stale deployment"
        )
    record_check(
        records,
        base,
        "pages_proxy",
        "GET",
        "/api/v1/health",
        status,
        PAGES_PROXY_HEADER,
        ok,
        f"{PAGES_PROXY_HEADER}={marker or '-'}",
    )


def probe_contract(base: str, issues: list[str], records: list[dict] | None = None) -> None:
    for name, method, path, payload, expected_statuses, description in CONTRACT_CHECKS:
        expected_label = "/".join(str(code) for code in expected_statuses)
        record_path = path.split("?", 1)[0]
        try:
            status, body, _headers = fetch(base + path, method=method, json_body=payload)
            code = error_code(body)
            ok = status in expected_statuses
            print(f"{name}: HTTP {status} code={code}")
            if not ok:
                issues.append(
                    f"{base} {name} returned HTTP {status}, expected {expected_label} ({description})"
                )
            record_check(
                records,
                base,
                name,
                method,
                record_path,
                status,
                expected_label,
                ok,
                f"code={code}",
            )
        except Exception as error:  # noqa: BLE001 - probe reports any failure
            issues.append(f"{base} {name} unreachable: {error}")
            print(f"{name}: unreachable ({error})")
            record_check(
                records,
                base,
                name,
                method,
                record_path,
                None,
                expected_label,
                False,
                f"unreachable: {error}",
            )


def probe(
    base: str,
    expect_version: str = "",
    expect_commit: str = "",
    admin_token: str = "",
    contract: bool = False,
    records: list[dict] | None = None,
) -> list[str]:
    issues: list[str] = []
    base = base.strip().rstrip("/")
    if not base.startswith(("http://", "https://")):
        return [f"invalid probe URL: {base!r}"]

    print(f"\n== {base} ==")
    try:
        before_health = len(issues)
        status, health, headers = fetch(base + "/api/v1/health")
        if not isinstance(health, dict):
            issues.append(f"{base} health returned a non-object JSON body (HTTP {status})")
            health = {}
        version = str(health.get("version", "?"))
        commit = str(health.get("commit", "-"))
        print(f"health: HTTP {status} version={version} commit={commit}")
        if status != 200:
            issues.append(f"{base} health returned {status}")
        health_keys = set(health.keys())
        leaked = sorted(SENSITIVE_HEALTH_KEYS.intersection(health_keys))
        if leaked:
            issues.append(f"{base} health leaks private counters: {', '.join(leaked)}")
        unexpected = sorted(health_keys - ALLOWED_HEALTH_KEYS)
        if unexpected:
            issues.append(f"{base} health exposes unexpected fields: {', '.join(unexpected)}")
        if expect_version and version != expect_version:
            issues.append(f"{base} health version={version!r}, expected {expect_version!r}")
        if expect_commit and commit != expect_commit[:12]:
            issues.append(f"{base} health commit={commit!r}, expected {expect_commit[:12]!r}")
        health_ok = len(issues) == before_health
        record_check(
            records,
            base,
            "health",
            "GET",
            "/api/v1/health",
            status,
            "200",
            health_ok,
            f"version={version} commit={commit}",
        )
        probe_pages_proxy(base, headers, issues, records, status)
    except Exception as error:  # noqa: BLE001 - probe reports any failure
        issues.append(f"{base} health unreachable: {error}")
        print(f"health: unreachable ({error})")
        record_check(
            records,
            base,
            "health",
            "GET",
            "/api/v1/health",
            None,
            "200",
            False,
            f"unreachable: {error}",
        )

    try:
        before_admin = len(issues)
        status, body, headers = fetch(base + "/api/v1/dashboard/overview")
        code = error_code(body)
        print(f"admin overview: HTTP {status} code={code}")
        if status == 200:
            issues.append(f"{base} admin overview is OPEN (HTTP 200)")
        elif status not in (401, 403, 503):
            issues.append(f"{base} admin overview returned unexpected HTTP {status}")
        record_check(
            records,
            base,
            "admin_overview",
            "GET",
            "/api/v1/dashboard/overview",
            status,
            "401/403/503",
            len(issues) == before_admin,
            f"code={code}",
        )
        if admin_token:
            admin_status, _admin_body, _admin_headers = fetch(
                base + "/api/v1/dashboard/overview",
                headers={"X-Admin-Token": admin_token},
            )
            print(f"admin overview (token): HTTP {admin_status}")
            token_ok = admin_status == 200
            if not token_ok:
                issues.append(f"{base} admin overview with valid token returned {admin_status}, expected 200")
            record_check(
                records,
                base,
                "admin_overview_with_token",
                "GET",
                "/api/v1/dashboard/overview",
                admin_status,
                "200",
                token_ok,
                "admin token supplied",
            )
    except Exception as error:  # noqa: BLE001
        issues.append(f"{base} admin overview unreachable: {error}")
        print(f"admin overview: unreachable ({error})")
        record_check(
            records,
            base,
            "admin_overview",
            "GET",
            "/api/v1/dashboard/overview",
            None,
            "401/403/503",
            False,
            f"unreachable: {error}",
        )

    if contract:
        probe_contract(base, issues, records)

    return issues


def build_report(
    urls: list[str],
    expect_version: str,
    expect_commit: str,
    contract: bool,
    admin_token_checked: bool,
    attempts: int,
    records: list[dict],
    issues: list[str],
) -> dict:
    """Build a structured, secret-free report (never includes tokens)."""
    normalized_commit = expect_commit[:12] if expect_commit else ""
    return {
        "schema_version": REPORT_SCHEMA_VERSION,
        "tool": "probe_backend.py",
        "generated_at": datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z"),
        "urls": list(urls),
        "attempts": attempts,
        "expect_version": expect_version,
        "expect_commit": expect_commit,
        "commit": normalized_commit,
        "contract": bool(contract),
        "admin_token_checked": bool(admin_token_checked),
        "passed": not issues,
        "issues": list(issues),
        "checks": list(records),
    }


def write_report(path_value: str, report: dict) -> bool:
    try:
        path = pathlib.Path(path_value).expanduser()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"report: wrote {path}")
        return True
    except OSError as error:
        print(f"FAIL: could not write probe report {path_value}: {error}")
        return False


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--url", action="append", default=None, help="probe this base URL (repeatable)")
    parser.add_argument("--expect-version", default="", help="assert /api/v1/health version matches this value")
    parser.add_argument("--expect-commit", default="", help="assert /api/v1/health commit matches prefix (<=12 chars)")
    parser.add_argument("--admin-token-file", default="", help="read admin token from this file for a 200 check")
    parser.add_argument("--retries", type=int, default=1, help="max probe attempts for post-deploy edge propagation")
    parser.add_argument("--retry-delay", type=float, default=3.0, help="seconds between retries")
    parser.add_argument(
        "--contract",
        action="store_true",
        help="also run read-only auth-hardening contract checks (default off; no data writes)",
    )
    parser.add_argument(
        "--report-json",
        default="",
        help="write a structured, secret-free probe report JSON to this path",
    )
    args = parser.parse_args()

    admin_token = ""
    if args.admin_token_file:
        token_path = pathlib.Path(args.admin_token_file).expanduser()
        if not token_path.exists():
            print(f"FAIL: admin token file not found: {token_path}")
            return 1
        admin_token = token_path.read_text(encoding="utf-8").strip()
        if not admin_token:
            print(f"FAIL: admin token file is empty: {token_path}")
            return 1

    urls = list(args.url) if args.url is not None else list(DEFAULT_URLS)
    attempts = max(1, args.retries)
    expect_version = args.expect_version.strip()
    expect_commit = args.expect_commit.strip()
    issues: list[str] = []
    records: list[dict] = []
    attempts_used = 0

    for attempt in range(1, attempts + 1):
        attempts_used = attempt
        if attempts > 1:
            print(f"\n--- probe attempt {attempt}/{attempts} ---")
        issues = []
        records = []
        for url in urls:
            issues.extend(
                probe(
                    url,
                    expect_version=expect_version,
                    expect_commit=expect_commit,
                    admin_token=admin_token,
                    contract=args.contract,
                    records=records,
                )
            )
        if not issues:
            break
        if attempt < attempts:
            time.sleep(max(0.0, args.retry_delay))

    report = build_report(
        urls=urls,
        expect_version=expect_version,
        expect_commit=expect_commit,
        contract=args.contract,
        admin_token_checked=bool(admin_token),
        attempts=attempts_used,
        records=records,
        issues=issues,
    )
    report_written = True
    if args.report_json:
        report_written = write_report(args.report_json, report)

    print()
    if issues:
        for issue in issues:
            print(f"FAIL: {issue}")
        return 1
    if not report_written:
        return 1
    print("PASS: backend health is minimal, admin endpoints are fail-closed, and Pages proxies to the Worker")
    if args.contract:
        print("PASS: auth-hardening contract checks rejected invalid/unauthenticated requests")
    return 0


if __name__ == "__main__":
    sys.exit(main())
