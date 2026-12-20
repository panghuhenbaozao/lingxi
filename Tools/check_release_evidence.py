#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Verify that release evidence exists and is bound to a commit SHA.

Pure, local, deterministic: reads only files in an evidence directory, never
calls the network and never mutates the repository.

Expected evidence directory (produced by the CI workflows):

    evidence/
      probe-report-production.json   # Tools/probe_backend.py --contract --report-json ...
      verify_ipa.json                # stdout of Tools/verify_ipa.py <ipa>
      Lingxi-unsigned.ipa.sha256     # `shasum -a 256` output
      Lingxi-unsigned.ipa            # optional; digest is recomputed when present
      LingxiTests.xcresult/          # xcresult bundle (or .xcresult.zip)
      release-evidence.json          # {"commit": "<sha>", "verify_ipa": {...},
                                     #  "ipa_sha256": "<hex>", "ipa_filename": "...",
                                     #  "xcresult": "LingxiTests.xcresult"}

Checks performed:
1. Probe report: at least one report with `tool == "probe_backend.py"`, bound to
   the requested commit, `passed == true`, no issues, `contract == true`, every
   check ok, all auth-hardening contract checks present for every required URL,
   health/admin_overview ok, and the Pages proxy marker check ok for the Pages
   entrypoint. With --expect-version the probed version must match.
2. verify_ipa JSON: `status == "ok"`, app/keyboard bundle IDs consistent,
   offline resources present, version/build recorded.
3. IPA SHA-256: a `*.sha256` file with a valid 64-hex digest for an `.ipa`
   file; when the IPA is present the digest is recomputed and must match. If
   the manifest records `ipa_sha256`/`ipa_filename`, they must agree.
4. xcresult: an `*.xcresult` bundle (or `.xcresult.zip`) exists and is non-empty.
5. Commit binding: a manifest (e.g. release-evidence.json) or verify_ipa.json
   carrying `commit` must match the requested SHA (first 12+ hex chars).
6. D1 recovery metadata (optional): if `d1-time-travel-bookmark.json` or
   `d1-recovery.json` is present in the evidence directory, it must be
   non-empty JSON/text containing only bookmark metadata (never a raw D1
   export / SQL dump / user rows). `--require-d1-bookmark` makes its presence
   mandatory (used by deploy-worker.yml after recording the Time Travel
   bookmark, before migrations are applied).

Usage:
    python Tools/check_release_evidence.py --dir evidence --commit abcdef123456
    python Tools/check_release_evidence.py --dir evidence --commit "$GITHUB_SHA" \
        --expect-version 5.3.0 --report-json release-evidence-check.json
    python Tools/check_release_evidence.py --dir evidence --commit "$GITHUB_SHA" \
        --require-d1-bookmark --no-ipa --no-xcresult

Exit code 0 = all required evidence present and consistent, 1 = issues found.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import sys

PRODUCTION_URLS = (
    "https://lingxi-ime.pages.dev",
    "https://lingxi-cloud.1455952.workers.dev",
)
PAGES_HOST = "lingxi-ime.pages.dev"
PAGES_PROXY_CHECK = "pages_proxy"

EXPECTED_CONTRACT_CHECKS = (
    "contract_apple_device_requires_challenge",
    "contract_passkey_challenge_rejects_invalid",
    "contract_passkey_exchange_rejects_forged",
    "contract_b2b_aggregate_requires_service_key",
    "contract_sync_pull_requires_auth",
)

MANIFEST_FILENAMES = {
    "release-evidence.json",
    "ipa-evidence.json",
    "build-evidence.json",
}
SKIP_PARTS = {".git", "node_modules", "__pycache__", ".venv", "DerivedData"}

COMMIT_RE = re.compile(r"^[0-9a-f]{7,40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")

D1_RECOVERY_FILENAMES = (
    "d1-time-travel-bookmark.json",
    "d1-recovery.json",
)
D1_RECOVERY_MAX_BYTES = 512 * 1024
RAW_D1_DATA_PATTERNS = (
    ("SQL INSERT statement", re.compile(r"\bINSERT\s+INTO\b", re.IGNORECASE)),
    ("SQL CREATE TABLE statement", re.compile(r"\bCREATE\s+TABLE\b", re.IGNORECASE)),
    ("SQL dump pragma", re.compile(r"\bPRAGMA\s+\w+\s*=", re.IGNORECASE)),
    ("COPY ... FROM stdin block", re.compile(r"(?m)^COPY\s+\S+.*FROM\s+stdin", re.IGNORECASE)),
)
RAW_D1_JSON_KEYS = {
    "content_text",
    "contenttext",
    "password_hash",
    "refresh_token_hash",
    "email",
    "user_id",
    "sql",
    "export",
}


def _find_d1_recovery_files(directory: pathlib.Path) -> list[pathlib.Path]:
    found: list[pathlib.Path] = []
    for path in sorted(directory.rglob("*")):
        relative = path.relative_to(directory)
        if any(part in SKIP_PARTS for part in relative.parts) or _inside_bundle(relative.parts):
            continue
        if path.is_file() and path.name.lower() in D1_RECOVERY_FILENAMES:
            found.append(path)
    return found


def _d1_recovery_json_keys(data: object) -> set[str]:
    keys: set[str] = set()
    if isinstance(data, dict):
        for key, value in data.items():
            keys.add(str(key).lower())
            keys.update(_d1_recovery_json_keys(value))
    elif isinstance(data, list):
        for item in data:
            keys.update(_d1_recovery_json_keys(item))
    return keys


def verify_d1_recovery_file(path: pathlib.Path, relative: str) -> tuple[list[str], bool]:
    """Validate a D1 bookmark/recovery metadata file; return (issues, ok)."""
    issues: list[str] = []
    try:
        size = path.stat().st_size
        raw = path.read_bytes()
    except OSError as error:
        return [f"{relative}: cannot read ({error})"], False
    if size <= 0 or not raw.strip():
        return [f"{relative}: D1 bookmark evidence is empty"], False
    if size > D1_RECOVERY_MAX_BYTES:
        return [
            f"{relative}: D1 bookmark evidence is {size} bytes (> {D1_RECOVERY_MAX_BYTES}); "
            "raw D1 exports/user rows must not be stored in release evidence"
        ], False
    text = raw.decode("utf-8-sig", errors="replace")
    data: object = None
    is_json = False
    stripped = text.strip()
    if stripped.startswith(("{", "[")):
        try:
            data = json.loads(stripped)
            is_json = True
        except json.JSONDecodeError as error:
            issues.append(f"{relative}: invalid JSON ({error})")
    if is_json:
        if not data:
            issues.append(f"{relative}: D1 bookmark JSON is empty")
        elif isinstance(data, dict) and str(data.get("status") or "").lower() in {"unavailable", "error", "failed"}:
            issues.append(
                f"{relative}: D1 bookmark evidence reports status={data.get('status')!r} (bookmark was not recorded)"
            )
        bad_keys = sorted(_d1_recovery_json_keys(data) & RAW_D1_JSON_KEYS)
        if bad_keys:
            issues.append(
                f"{relative}: D1 bookmark evidence contains raw user-data/export key(s): {', '.join(bad_keys)}"
            )
    for label, pattern in RAW_D1_DATA_PATTERNS:
        if pattern.search(text):
            issues.append(f"{relative}: D1 bookmark evidence contains {label} (raw D1 export not allowed)")
    return issues, not issues


def normalize_commit(value: object) -> str:
    return str(value or "").strip().lower()


def commit_matches(evidence_commit: object, expected_commit: object) -> bool:
    """True when evidence_commit and expected_commit agree on their common prefix (>=7 hex)."""
    a = normalize_commit(evidence_commit)
    b = normalize_commit(expected_commit)
    if not COMMIT_RE.fullmatch(a) or not COMMIT_RE.fullmatch(b):
        return False
    length = min(len(a), len(b))
    return length >= 7 and a[:length] == b[:length]


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_sha256_file(text: str) -> tuple[str, str] | None:
    """Parse `shasum -a 256` / `sha256sum` output into (digest, filename)."""
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        match = re.match(r"^([0-9a-fA-F]{64})\s+\*?(.+)$", stripped)
        if match:
            return match.group(1).lower(), match.group(2).strip()
    return None


def _inside_bundle(relative_parts: tuple[str, ...]) -> bool:
    return any(part.endswith((".xcresult", ".app", ".appex")) for part in relative_parts)


def _iter_json_files(directory: pathlib.Path) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for path in sorted(directory.rglob("*.json")):
        relative = path.relative_to(directory)
        if any(part in SKIP_PARTS for part in relative.parts):
            continue
        if _inside_bundle(relative.parts[:-1]):
            continue
        files.append(path)
    return files


def _load_json(path: pathlib.Path) -> tuple[object, str]:
    try:
        return json.loads(path.read_text(encoding="utf-8-sig")), ""
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        return None, str(error)


def _is_probe_report(data: object) -> bool:
    return isinstance(data, dict) and data.get("tool") == "probe_backend.py"


def _is_release_check_report(data: object) -> bool:
    return isinstance(data, dict) and data.get("tool") == "check_release_evidence.py"


def _is_verify_ipa_report(data: object) -> bool:
    return (
        isinstance(data, dict)
        and "app_bundle_id" in data
        and "keyboard_bundle_id" in data
        and "offline_resources_present" in data
        and "status" in data
    )


def _is_manifest(path: pathlib.Path, data: object) -> bool:
    if not isinstance(data, dict) or "commit" not in data:
        return False
    if _is_probe_report(data) or _is_verify_ipa_report(data):
        # verify_ipa.json may optionally carry `commit`; it is still a verify report.
        return False
    if path.name.lower() in MANIFEST_FILENAMES:
        return True
    return any(key in data for key in ("verify_ipa", "ipa_sha256", "xcresult"))


def _find_xcresults(directory: pathlib.Path) -> list[pathlib.Path]:
    found: list[pathlib.Path] = []
    for path in sorted(directory.rglob("*")):
        name = path.name.lower()
        relative = path.relative_to(directory)
        if any(part in SKIP_PARTS for part in relative.parts):
            continue
        if name.endswith(".xcresult") or name.endswith(".xcresult.zip"):
            if _inside_bundle(relative.parts[:-1]):
                continue
            found.append(path)
    return found


def _xcresult_non_empty(path: pathlib.Path) -> bool:
    if path.is_dir():
        return any(child.is_file() and child.stat().st_size > 0 for child in path.rglob("*"))
    return path.is_file() and path.stat().st_size > 0


def _find_hash_files(directory: pathlib.Path) -> list[pathlib.Path]:
    found: list[pathlib.Path] = []
    for path in sorted(directory.rglob("*")):
        relative = path.relative_to(directory)
        if any(part in SKIP_PARTS for part in relative.parts) or _inside_bundle(relative.parts):
            continue
        if path.is_file() and path.name.lower().endswith((".sha256", ".sha256.txt")):
            found.append(path)
    return found


def _strip_url(url: object) -> str:
    return str(url or "").strip().rstrip("/")


def _is_pages_url(url: str) -> bool:
    host = url.split("://", 1)[-1].split("/", 1)[0].split(":", 1)[0].lower()
    return host == PAGES_HOST or host.endswith("." + PAGES_HOST)


def verify_verify_ipa_report(report: object) -> list[str]:
    issues: list[str] = []
    if not isinstance(report, dict):
        return ["verify_ipa report is not a JSON object"]
    if report.get("status") != "ok":
        issues.append(f"verify_ipa status={report.get('status')!r}, expected 'ok'")
    app_id = str(report.get("app_bundle_id") or "").strip()
    keyboard_id = str(report.get("keyboard_bundle_id") or "").strip()
    if not app_id:
        issues.append("verify_ipa report missing app_bundle_id")
    if not keyboard_id or (app_id and keyboard_id != app_id + ".keyboard"):
        issues.append(
            f"verify_ipa keyboard_bundle_id={keyboard_id!r} does not match app_bundle_id={app_id!r} + '.keyboard'"
        )
    if report.get("offline_resources_present") is not True:
        issues.append("verify_ipa report must confirm offline_resources_present=true")
    if not str(report.get("version") or "").strip():
        issues.append("verify_ipa report missing version")
    if not str(report.get("build") or "").strip():
        issues.append("verify_ipa report missing build")
    return issues


def verify_probe_report(
    report: object,
    commit: str,
    required_urls: tuple[str, ...] = PRODUCTION_URLS,
    expect_version: str = "",
) -> list[str]:
    issues: list[str] = []
    if not isinstance(report, dict):
        return ["probe report is not a JSON object"]
    if report.get("passed") is not True:
        issues.append("probe report is not passing (passed != true)")
    if report.get("issues"):
        issues.append(f"probe report contains {len(report.get('issues') or [])} issue(s)")
    if not commit_matches(report.get("commit"), commit):
        issues.append(
            f"probe report commit={report.get('commit')!r} does not match expected {normalize_commit(commit)!r}"
        )
    if report.get("expect_commit") and not commit_matches(report.get("expect_commit"), commit):
        issues.append(
            f"probe report expect_commit={report.get('expect_commit')!r} does not match expected {normalize_commit(commit)!r}"
        )
    if report.get("contract") is not True:
        issues.append("probe report was not run with --contract (auth-hardening contract checks missing)")
    if expect_version:
        if str(report.get("expect_version") or "") != expect_version:
            issues.append(
                f"probe report expect_version={report.get('expect_version')!r}, expected {expect_version!r}"
            )

    checks = report.get("checks")
    if not isinstance(checks, list) or not checks:
        issues.append("probe report has no check records")
        return issues
    for index, check in enumerate(checks):
        if not isinstance(check, dict):
            issues.append(f"probe check #{index} is not an object")
            continue
        if check.get("ok") is not True:
            issues.append(
                f"probe check {check.get('name')!r} on {check.get('base')!r} failed "
                f"(status={check.get('status')!r}, expected={check.get('expected')!r})"
            )

    checks_by_base: dict[str, dict[str, dict]] = {}
    for check in checks:
        if not isinstance(check, dict):
            continue
        base = _strip_url(check.get("base"))
        name = str(check.get("name") or "")
        checks_by_base.setdefault(base, {})[name] = check

    for url in required_urls:
        base = _strip_url(url)
        base_checks = checks_by_base.get(base)
        if not base_checks:
            issues.append(f"probe report has no checks for required URL {base}")
            continue
        for required_name in ("health", "admin_overview"):
            check = base_checks.get(required_name)
            if not check or check.get("ok") is not True:
                issues.append(f"probe report missing passing {required_name} check for {base}")
        if _is_pages_url(base):
            check = base_checks.get(PAGES_PROXY_CHECK)
            if not check or check.get("ok") is not True:
                issues.append(f"probe report missing passing {PAGES_PROXY_CHECK} check for {base}")
        for contract_name in EXPECTED_CONTRACT_CHECKS:
            check = base_checks.get(contract_name)
            if not check or check.get("ok") is not True:
                issues.append(f"probe report missing passing {contract_name} check for {base}")
        health = base_checks.get("health") or {}
        tokens = str(health.get("detail") or "").split()
        health_commit_token = next((t for t in tokens if t.startswith("commit=")), "")
        health_commit = health_commit_token[len("commit="):] if health_commit_token else ""
        if not commit_matches(health_commit, commit):
            issues.append(
                f"probe report health check for {base} recorded commit={health_commit or '-'!r}, "
                f"expected {normalize_commit(commit)!r}"
            )
        if expect_version:
            if f"version={expect_version}" not in tokens:
                issues.append(f"probe report health check for {base} did not record version={expect_version}")
    return issues


def evaluate(
    directory: pathlib.Path,
    commit: str,
    expect_version: str = "",
    require_probe: bool = True,
    require_ipa: bool = True,
    require_xcresult: bool = True,
    required_urls: tuple[str, ...] = PRODUCTION_URLS,
    require_d1_bookmark: bool = False,
) -> tuple[list[str], dict]:
    directory = pathlib.Path(directory)
    issues: list[str] = []
    summary: dict = {
        "probe_reports": [],
        "verify_ipa_reports": [],
        "manifests": [],
        "hash_files": [],
        "xcresults": [],
        "d1_recovery": [],
        "d1_bookmark": False,
    }
    if not directory.is_dir():
        return [f"evidence directory not found: {directory}"], summary

    probe_reports: list[tuple[pathlib.Path, dict]] = []
    verify_reports: list[tuple[pathlib.Path, dict]] = []
    manifests: list[tuple[pathlib.Path, dict]] = []

    for path in _iter_json_files(directory):
        relative = path.relative_to(directory).as_posix()
        data, error = _load_json(path)
        if error:
            if "probe" in path.name.lower() or "evidence" in path.name.lower() or "verify_ipa" in path.name.lower():
                issues.append(f"{relative}: invalid JSON ({error})")
            continue
        if _is_probe_report(data):
            probe_reports.append((path, data))  # type: ignore[arg-type]
            summary["probe_reports"].append(relative)
        elif _is_release_check_report(data):
            # Output of this checker itself, if someone passes an evidence root
            # that already contains an earlier check result. Never evidence.
            summary.setdefault("ignored", []).append(relative)
            continue
        elif _is_manifest(path, data):
            manifests.append((path, data))  # type: ignore[arg-type]
            summary["manifests"].append(relative)
        elif _is_verify_ipa_report(data):
            verify_reports.append((path, data))  # type: ignore[arg-type]
            summary["verify_ipa_reports"].append(relative)

    # 1. Probe evidence
    if require_probe:
        if not probe_reports:
            issues.append(
                "missing probe report JSON (run Tools/probe_backend.py --contract --report-json ...)"
            )
        else:
            matching = [(p, r) for p, r in probe_reports if commit_matches(r.get("commit"), commit)]
            if not matching:
                issues.append(
                    f"no probe report is bound to commit {normalize_commit(commit)!r} "
                    f"(found commits: {', '.join(sorted({str(r.get('commit')) for _p, r in probe_reports}))})"
                )
            for path, report in matching:
                relative = path.relative_to(directory).as_posix()
                for issue in verify_probe_report(report, commit, required_urls, expect_version):
                    issues.append(f"{relative}: {issue}")

    # 2. verify_ipa JSON evidence
    if require_ipa:
        if not verify_reports:
            manifest_verify = [m.get("verify_ipa") for _p, m in manifests if isinstance(m.get("verify_ipa"), dict)]
            if not manifest_verify:
                issues.append("missing verify_ipa JSON (Tools/verify_ipa.py output)")
            else:
                for report in manifest_verify:
                    for issue in verify_verify_ipa_report(report):
                        issues.append(f"release manifest verify_ipa: {issue}")
        for path, report in verify_reports:
            relative = path.relative_to(directory).as_posix()
            for issue in verify_verify_ipa_report(report):
                issues.append(f"{relative}: {issue}")
        for _path, manifest in manifests:
            embedded = manifest.get("verify_ipa")
            if isinstance(embedded, dict):
                for issue in verify_verify_ipa_report(embedded):
                    issues.append(f"release manifest verify_ipa: {issue}")

    # 3. IPA SHA-256 evidence
    hash_files = _find_hash_files(directory)
    summary["hash_files"] = [p.relative_to(directory).as_posix() for p in hash_files]
    parsed_hashes: list[tuple[pathlib.Path, str, str]] = []
    if require_ipa:
        if not hash_files:
            issues.append("missing IPA SHA-256 file (*.ipa.sha256)")
        for hash_path in hash_files:
            relative = hash_path.relative_to(directory).as_posix()
            try:
                parsed = parse_sha256_file(hash_path.read_text(encoding="utf-8", errors="replace"))
            except OSError as error:
                issues.append(f"{relative}: cannot read ({error})")
                continue
            if parsed is None:
                issues.append(f"{relative}: no valid '<64-hex>  <file>.ipa' line")
                continue
            digest, filename = parsed
            if not filename.lower().endswith(".ipa"):
                issues.append(f"{relative}: hashed file {filename!r} is not an .ipa")
                continue
            parsed_hashes.append((hash_path, digest, filename))
            ipa_path = (hash_path.parent / filename).resolve()
            if ipa_path.is_file():
                try:
                    actual = sha256_file(ipa_path)
                except OSError as error:
                    issues.append(f"{relative}: cannot hash {filename!r} ({error})")
                else:
                    if actual != digest:
                        issues.append(
                            f"{relative}: SHA-256 mismatch for {filename!r} "
                            f"(file says {digest}, computed {actual})"
                        )
        if hash_files and not parsed_hashes:
            issues.append("no valid IPA SHA-256 hash evidence found")
        for _path, manifest in manifests:
            manifest_digest = manifest.get("ipa_sha256")
            if manifest_digest is None:
                continue
            digest_str = str(manifest_digest).strip().lower()
            if not SHA256_RE.fullmatch(digest_str):
                issues.append(f"release manifest ipa_sha256={manifest_digest!r} is not a 64-hex SHA-256")
                continue
            matching_hashes = [item for item in parsed_hashes if item[1] == digest_str]
            if not matching_hashes:
                issues.append("release manifest ipa_sha256 does not match any *.ipa.sha256 file")
            manifest_name = str(manifest.get("ipa_filename") or "").strip()
            if manifest_name and matching_hashes and all(item[2] != manifest_name for item in matching_hashes):
                issues.append(
                    f"release manifest ipa_filename={manifest_name!r} does not match hashed file(s) "
                    f"{', '.join(sorted({item[2] for item in matching_hashes}))}"
                )

    # 4. xcresult evidence
    xcresults = _find_xcresults(directory)
    summary["xcresults"] = [p.relative_to(directory).as_posix() for p in xcresults]
    if require_xcresult:
        if not xcresults:
            issues.append("missing xcresult bundle (LingxiTests.xcresult)")
        else:
            non_empty = [p for p in xcresults if _xcresult_non_empty(p)]
            if not non_empty:
                issues.append("xcresult bundle is empty")

    # 5. Commit binding for non-probe evidence
    if require_ipa or require_xcresult:
        bound_manifests = [m for _p, m in manifests if commit_matches(m.get("commit"), commit)]
        bound_verify = [v for _p, v in verify_reports if commit_matches(v.get("commit"), commit)]
        if not bound_manifests and not bound_verify:
            commits = sorted(
                {str(m.get("commit")) for _p, m in manifests if m.get("commit")}
                | {str(v.get("commit")) for _p, v in verify_reports if v.get("commit")}
            )
            if commits:
                issues.append(
                    f"IPA/xcresult evidence is not bound to commit {normalize_commit(commit)!r} "
                    f"(found commits: {', '.join(commits)})"
                )
            else:
                issues.append(
                    "missing release evidence manifest bound to commit "
                    "(release-evidence.json with 'commit' and verify_ipa/ipa_sha256)"
                )
        for path, manifest in manifests:
            if not commit_matches(manifest.get("commit"), commit):
                continue
            xcresult_ref = manifest.get("xcresult")
            if require_xcresult and isinstance(xcresult_ref, str) and xcresult_ref.strip():
                candidate = (path.parent / xcresult_ref).resolve()
                names = {p.name for p in xcresults}
                if not candidate.exists() and xcresult_ref not in names:
                    issues.append(
                        f"{path.relative_to(directory).as_posix()}: xcresult reference {xcresult_ref!r} not found"
                    )
            if require_xcresult and xcresult_ref is False:
                issues.append(f"{path.relative_to(directory).as_posix()}: manifest records xcresult=false")

    # 6. Optional D1 recovery/bookmark metadata (never required unless --require-d1-bookmark)
    d1_files = _find_d1_recovery_files(directory)
    d1_valid = 0
    for d1_path in d1_files:
        relative = d1_path.relative_to(directory).as_posix()
        summary["d1_recovery"].append(relative)
        file_issues, ok = verify_d1_recovery_file(d1_path, relative)
        issues.extend(file_issues)
        if ok:
            d1_valid += 1
    summary["d1_bookmark"] = d1_valid > 0
    if require_d1_bookmark:
        if not d1_files:
            issues.append(
                "missing D1 Time Travel bookmark evidence (d1-time-travel-bookmark.json / d1-recovery.json)"
            )
        elif d1_valid == 0:
            issues.append("D1 Time Travel bookmark evidence invalid (see issues above)")

    return issues, summary


def build_result(directory: pathlib.Path, commit: str, issues: list[str], summary: dict) -> dict:
    return {
        "schema_version": 1,
        "tool": "check_release_evidence.py",
        "directory": str(directory),
        "commit": normalize_commit(commit)[:12],
        "ok": not issues,
        "issues": list(issues),
        "evidence": summary,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify release evidence for a commit SHA")
    parser.add_argument("--dir", required=True, help="evidence directory")
    parser.add_argument("--commit", required=True, help="expected commit SHA (7-40 hex chars)")
    parser.add_argument("--expect-version", default="", help="expected probed backend version")
    parser.add_argument(
        "--require-url",
        action="append",
        default=None,
        help="required probed base URL (repeatable; defaults to both production entrypoints)",
    )
    parser.add_argument("--no-probe", action="store_true", help="do not require probe report evidence")
    parser.add_argument("--no-ipa", action="store_true", help="do not require verify_ipa/hash evidence")
    parser.add_argument("--no-xcresult", action="store_true", help="do not require xcresult evidence")
    parser.add_argument(
        "--require-d1-bookmark",
        action="store_true",
        help="require a non-empty D1 Time Travel bookmark evidence file "
        "(d1-time-travel-bookmark.json or d1-recovery.json) without raw user data",
    )
    parser.add_argument("--report-json", default="", help="write structured check result JSON to this path")
    parser.add_argument("--json", action="store_true", help="print structured check result JSON to stdout")
    args = parser.parse_args(argv)

    commit = normalize_commit(args.commit)
    if not COMMIT_RE.fullmatch(commit):
        issues = [f"invalid --commit {args.commit!r}: expected 7-40 hex characters"]
        summary: dict = {}
    else:
        required_urls = (
            tuple(args.require_url) if args.require_url is not None else PRODUCTION_URLS
        )
        issues, summary = evaluate(
            pathlib.Path(args.dir),
            commit,
            expect_version=args.expect_version.strip(),
            require_probe=not args.no_probe,
            require_ipa=not args.no_ipa,
            require_xcresult=not args.no_xcresult,
            required_urls=required_urls,
            require_d1_bookmark=args.require_d1_bookmark,
        )

    result = build_result(pathlib.Path(args.dir), commit, issues, summary)
    if args.report_json:
        report_path = pathlib.Path(args.report_json)
        report_path.parent.mkdir(parents=True, exist_ok=True)
        report_path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    if issues:
        for issue in issues:
            print(f"FAIL: {issue}")
        print(f"FAIL: release evidence incomplete for commit {commit[:12] or commit!r} ({len(issues)} issue(s))")
        return 1
    print(f"PASS: release evidence complete for commit {commit[:12]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
