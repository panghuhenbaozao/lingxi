#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Read-only production backend probe.

Checks the two things that source review cannot prove:
1. /api/v1/health must not expose user/record counts (and optionally matches expected version/commit).
2. /api/v1/dashboard/overview must be fail-closed (503 without ADMIN_TOKEN,
   401 with a token configured, 403 behind Access). HTTP 200 is a release blocker.

Usage:
    python Tools/probe_backend.py
    python Tools/probe_backend.py --url https://example.com
    python Tools/probe_backend.py --expect-commit abcdef123456 --retries 5 --retry-delay 5
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.error
import urllib.request

DEFAULT_URLS = [
    "https://lingxi-ime.pages.dev",
    "https://lingxi-cloud.1455952.workers.dev",
]

SENSITIVE_HEALTH_KEYS = {
    "users", "optedInUsers", "syncRecords", "activeDevices",
    "habitEvents", "aiApiLogs", "b2bClients", "b2bBillableUnits",
}


def fetch(url: str, timeout: float = 15.0) -> tuple[int, dict]:
    sep = "&" if "?" in url else "?"
    busted_url = f"{url}{sep}_probe={int(time.time() * 1000)}"
    request = urllib.request.Request(
        busted_url,
        headers={
            "User-Agent": "lingxi-probe/1.0",
            "Cache-Control": "no-cache",
            "Pragma": "no-cache",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read(256 * 1024)
            return response.status, json.loads(raw.decode("utf-8", errors="replace"))
    except urllib.error.HTTPError as error:
        raw = error.read(256 * 1024)
        try:
            body = json.loads(raw.decode("utf-8", errors="replace"))
        except Exception:
            body = {}
        return error.code, body


def probe(
    base: str,
    expect_version: str = "",
    expect_commit: str = "",
) -> list[str]:
    issues: list[str] = []
    base = base.strip().rstrip("/")
    if not base.startswith(("http://", "https://")):
        return [f"invalid probe URL: {base!r}"]

    print(f"\n== {base} ==")
    try:
        status, health = fetch(base + "/api/v1/health")
        version = str(health.get("version", "?"))
        commit = str(health.get("commit", "-"))
        print(f"health: HTTP {status} version={version} commit={commit}")
        if status != 200:
            issues.append(f"{base} health returned {status}")
        leaked = sorted(SENSITIVE_HEALTH_KEYS.intersection(health.keys()))
        if leaked:
            issues.append(f"{base} health leaks private counters: {', '.join(leaked)}")
        if expect_version and version != expect_version:
            issues.append(f"{base} health version={version!r}, expected {expect_version!r}")
        if expect_commit and commit != expect_commit[:12]:
            issues.append(f"{base} health commit={commit!r}, expected {expect_commit[:12]!r}")
    except Exception as error:  # noqa: BLE001 - probe reports any failure
        issues.append(f"{base} health unreachable: {error}")
        print(f"health: unreachable ({error})")

    try:
        status, body = fetch(base + "/api/v1/dashboard/overview")
        print(f"admin overview: HTTP {status} code={body.get('error', {}).get('code', '-')}")
        if status == 200:
            issues.append(f"{base} admin overview is OPEN (HTTP 200)")
        elif status not in (401, 403, 503):
            issues.append(f"{base} admin overview returned unexpected HTTP {status}")
    except Exception as error:  # noqa: BLE001
        issues.append(f"{base} admin overview unreachable: {error}")
        print(f"admin overview: unreachable ({error})")
    return issues


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--url", action="append", default=None, help="probe this base URL (repeatable)")
    parser.add_argument("--expect-version", default="", help="assert /api/v1/health version matches this value")
    parser.add_argument("--expect-commit", default="", help="assert /api/v1/health commit matches prefix (<=12 chars)")
    parser.add_argument("--retries", type=int, default=1, help="max probe attempts for post-deploy edge propagation")
    parser.add_argument("--retry-delay", type=float, default=3.0, help="seconds between retries")
    args = parser.parse_args()

    urls = args.url if args.url is not None else DEFAULT_URLS
    attempts = max(1, args.retries)
    issues: list[str] = []

    for attempt in range(1, attempts + 1):
        if attempts > 1:
            print(f"\n--- probe attempt {attempt}/{attempts} ---")
        issues = []
        for url in urls:
            issues.extend(probe(url, expect_version=args.expect_version.strip(), expect_commit=args.expect_commit.strip()))
        if not issues:
            break
        if attempt < attempts:
            time.sleep(max(0.0, args.retry_delay))

    print()
    if issues:
        for issue in issues:
            print(f"FAIL: {issue}")
        return 1
    print("PASS: backend health is minimal and admin endpoints are fail-closed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
