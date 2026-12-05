#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Read-only production backend probe.

Checks the two things that source review cannot prove:
1. /api/v1/health must not expose user/record counts.
2. /api/v1/dashboard/overview must be fail-closed (503 without ADMIN_TOKEN,
   401 with a token configured). HTTP 200 is a release blocker.

Usage:
    python Tools/probe_backend.py
    python Tools/probe_backend.py --url https://example.com
"""

from __future__ import annotations

import argparse
import json
import sys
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
    request = urllib.request.Request(url, headers={"User-Agent": "lingxi-probe/1.0"})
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


def probe(base: str) -> list[str]:
    issues: list[str] = []
    base = base.rstrip("/")
    print(f"\n== {base} ==")
    try:
        status, health = fetch(base + "/api/v1/health")
        print(f"health: HTTP {status} version={health.get('version', '?')}")
        if status != 200:
            issues.append(f"{base} health returned {status}")
        leaked = sorted(SENSITIVE_HEALTH_KEYS.intersection(health.keys()))
        if leaked:
            issues.append(f"{base} health leaks private counters: {', '.join(leaked)}")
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
    args = parser.parse_args()
    urls = args.url or DEFAULT_URLS
    issues: list[str] = []
    for url in urls:
        issues.extend(probe(url))
    print()
    if issues:
        for issue in issues:
            print(f"FAIL: {issue}")
        return 1
    print("PASS: backend health is minimal and admin endpoints are fail-closed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
