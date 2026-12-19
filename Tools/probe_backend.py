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

Usage:
    python Tools/probe_backend.py
    python Tools/probe_backend.py --expect-version 5.2.0 --expect-commit abcdef123456
    python Tools/probe_backend.py --url https://example.com
    python Tools/probe_backend.py --admin-token-file ~/.lingxi-secrets/admin-token.txt
"""

from __future__ import annotations

import argparse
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


def fetch(url: str, timeout: float = 15.0, headers: dict | None = None) -> tuple[int, dict, dict]:
    sep = "&" if "?" in url else "?"
    busted_url = f"{url}{sep}_probe={int(time.time() * 1000)}"
    request_headers = {
        "User-Agent": "lingxi-probe/1.0",
        "Cache-Control": "no-cache",
        "Pragma": "no-cache",
    }
    if headers:
        request_headers.update(headers)
    request = urllib.request.Request(busted_url, headers=request_headers)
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


def probe_pages_proxy(base: str, headers: dict, issues: list[str]) -> None:
    host = urllib.parse.urlparse(base).hostname or ""
    if host != PAGES_HOST and not host.endswith("." + PAGES_HOST):
        return
    marker = header_value(headers, PAGES_PROXY_HEADER)
    print(f"pages proxy: {PAGES_PROXY_HEADER}={marker or '-'}")
    if not marker:
        issues.append(
            f"{base} is missing {PAGES_PROXY_HEADER}; Pages may be serving an independent/stale deployment"
        )


def probe(
    base: str,
    expect_version: str = "",
    expect_commit: str = "",
    admin_token: str = "",
) -> list[str]:
    issues: list[str] = []
    base = base.strip().rstrip("/")
    if not base.startswith(("http://", "https://")):
        return [f"invalid probe URL: {base!r}"]

    print(f"\n== {base} ==")
    try:
        status, health, headers = fetch(base + "/api/v1/health")
        version = str(health.get("version", "?"))
        commit = str(health.get("commit", "-"))
        print(f"health: HTTP {status} version={version} commit={commit}")
        if status != 200:
            issues.append(f"{base} health returned {status}")
        leaked = sorted(SENSITIVE_HEALTH_KEYS.intersection(health.keys()))
        if leaked:
            issues.append(f"{base} health leaks private counters: {', '.join(leaked)}")
        unexpected = sorted(set(health.keys()) - ALLOWED_HEALTH_KEYS)
        if unexpected:
            issues.append(f"{base} health exposes unexpected fields: {', '.join(unexpected)}")
        if expect_version and version != expect_version:
            issues.append(f"{base} health version={version!r}, expected {expect_version!r}")
        if expect_commit and commit != expect_commit[:12]:
            issues.append(f"{base} health commit={commit!r}, expected {expect_commit[:12]!r}")
        probe_pages_proxy(base, headers, issues)
    except Exception as error:  # noqa: BLE001 - probe reports any failure
        issues.append(f"{base} health unreachable: {error}")
        print(f"health: unreachable ({error})")

    try:
        status, body, headers = fetch(base + "/api/v1/dashboard/overview")
        print(f"admin overview: HTTP {status} code={body.get('error', {}).get('code', '-')}")
        if status == 200:
            issues.append(f"{base} admin overview is OPEN (HTTP 200)")
        elif status not in (401, 403, 503):
            issues.append(f"{base} admin overview returned unexpected HTTP {status}")
        if admin_token:
            admin_status, _admin_body, _admin_headers = fetch(
                base + "/api/v1/dashboard/overview",
                headers={"X-Admin-Token": admin_token},
            )
            print(f"admin overview (token): HTTP {admin_status}")
            if admin_status != 200:
                issues.append(f"{base} admin overview with valid token returned {admin_status}, expected 200")
    except Exception as error:  # noqa: BLE001
        issues.append(f"{base} admin overview unreachable: {error}")
        print(f"admin overview: unreachable ({error})")
    return issues


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--url", action="append", default=None, help="probe this base URL (repeatable)")
    parser.add_argument("--expect-version", default="", help="assert /api/v1/health version matches this value")
    parser.add_argument("--expect-commit", default="", help="assert /api/v1/health commit matches prefix (<=12 chars)")
    parser.add_argument("--admin-token-file", default="", help="read admin token from this file for a 200 check")
    parser.add_argument("--retries", type=int, default=1, help="max probe attempts for post-deploy edge propagation")
    parser.add_argument("--retry-delay", type=float, default=3.0, help="seconds between retries")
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

    urls = args.url if args.url is not None else DEFAULT_URLS
    attempts = max(1, args.retries)
    issues: list[str] = []

    for attempt in range(1, attempts + 1):
        if attempts > 1:
            print(f"\n--- probe attempt {attempt}/{attempts} ---")
        issues = []
        for url in urls:
            issues.extend(
                probe(
                    url,
                    expect_version=args.expect_version.strip(),
                    expect_commit=args.expect_commit.strip(),
                    admin_token=admin_token,
                )
            )
        if not issues:
            break
        if attempt < attempts:
            time.sleep(max(0.0, args.retry_delay))

    print()
    if issues:
        for issue in issues:
            print(f"FAIL: {issue}")
        return 1
    print("PASS: backend health is minimal, admin endpoints are fail-closed, and Pages proxies to the Worker")
    return 0


if __name__ == "__main__":
    sys.exit(main())
