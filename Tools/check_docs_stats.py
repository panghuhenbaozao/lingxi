#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Validate dictionary statistics claimed in README.md against pinyin.sqlite meta.

Usage:
    python Tools/check_docs_stats.py
    python Tools/check_docs_stats.py --json

Exit codes:
    0 - all README statistics match the database meta table
    1 - at least one claim is stale or missing, or meta disagrees with row counts
    2 - README or database not found / unreadable

This script only checks and reports; it never edits README.md.
"""

from __future__ import annotations

import argparse
import contextlib
import json
import pathlib
import re
import sqlite3
import sys

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_DB = ROOT / "Keyboard" / "Resources" / "pinyin.sqlite"
DEFAULT_README = ROOT / "README.md"

# (claim key in sqlite meta, README regex with one numeric capture group, human label)
CLAIMS: tuple[tuple[str, str, str], ...] = (
    ("entries", r"\*\*([\d,]+) 条雾凇现代中文词条\*\*", "rime-ice modern Chinese entries"),
    ("bigrams", r"\*\*([\d,]+) 条二元搭配\*\*", "system bigrams"),
    ("en_entries", r"\*\*([\d,]+) 条英文词库", "English entries"),
    ("wubi_entries", r"\*\*([\d,]+) 条五笔 86 码表\*\*", "Wubi 86 entries"),
    ("chaizi_entries", r"\*\*([\d,]+) 条部件拆字\*\*", "radical decomposition entries"),
    ("stroke_entries", r"\*\*([\d,]+) 条五笔画反查\*\*", "stroke reverse-lookup entries"),
    ("glide_entries", r"\*\*([\d,]+) 条滑行输入几何索引桶\*\*", "glide index buckets"),
)

SIZE_PATTERN = r"（约 (\d+) MB）"
META_TABLE = {
    "entries": "dict",
    "en_entries": "en_dict",
    "bigrams": "sys_bigrams",
    "wubi_entries": "wubi",
    "chaizi_entries": "chaizi",
    "stroke_entries": "strokes",
    "glide_entries": "glide_dict",
}


def connect_readonly(db_path: pathlib.Path) -> sqlite3.Connection:
    uri = db_path.resolve().as_uri() + "?mode=ro"
    return sqlite3.connect(uri, uri=True)


def read_meta(db_path: pathlib.Path) -> dict[str, str]:
    with contextlib.closing(connect_readonly(db_path)) as con:
        rows = con.execute("SELECT key, value FROM meta").fetchall()
    return {str(k): str(v) for k, v in rows}


def verify_meta_against_tables(db_path: pathlib.Path, meta: dict[str, str]) -> list[str]:
    issues: list[str] = []
    with contextlib.closing(connect_readonly(db_path)) as con:
        for key, table in META_TABLE.items():
            if key not in meta:
                issues.append(f"meta missing key '{key}'")
                continue
            try:
                count = con.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
            except sqlite3.Error as exc:
                issues.append(f"meta '{key}': cannot count table {table}: {exc}")
                continue
            try:
                claimed = int(meta[key])
            except ValueError:
                issues.append(f"meta '{key}' is not an integer: {meta[key]!r}")
                continue
            if claimed != count:
                issues.append(f"meta '{key}'={claimed} but table {table} has {count} rows")
    return issues


def check_readme(text: str, meta: dict[str, str], db_size_bytes: int | None = None) -> tuple[list[str], list[str]]:
    """Return (issues, ok_lines). Stale numbers are reported with meta truth."""
    issues: list[str] = []
    ok: list[str] = []
    for key, pattern, label in CLAIMS:
        match = re.search(pattern, text)
        if match is None:
            issues.append(f"README claim not found for {label} (meta {key}={meta.get(key, '<missing>')})")
            continue
        raw = match.group(1).replace(",", "")
        try:
            claimed = int(raw)
        except ValueError:
            issues.append(f"README claim for {label} is not numeric: {match.group(1)!r}")
            continue
        try:
            actual = int(meta[key])
        except (KeyError, ValueError):
            issues.append(f"database meta lacks numeric '{key}' (README claims {claimed})")
            continue
        if claimed != actual:
            issues.append(f"README says {label} = {claimed:,}, pinyin.sqlite meta {key} = {actual:,}")
        else:
            ok.append(f"{label}: {actual:,}")

    size_match = re.search(SIZE_PATTERN, text)
    if size_match is not None and db_size_bytes is not None:
        claimed_mb = int(size_match.group(1))
        actual_mb = round(db_size_bytes / (1024 * 1024))
        if claimed_mb != actual_mb:
            issues.append(f"README says pinyin.sqlite ≈ {claimed_mb} MB, actual {actual_mb} MB ({db_size_bytes} bytes)")
        else:
            ok.append(f"pinyin.sqlite size: ≈ {actual_mb} MB")
    return issues, ok


def run(db_path: pathlib.Path = DEFAULT_DB, readme_path: pathlib.Path = DEFAULT_README) -> tuple[int, dict]:
    report: dict = {"db": str(db_path), "readme": str(readme_path), "issues": [], "ok": []}
    if not db_path.exists():
        report["issues"].append(f"database not found: {db_path}")
        return 2, report
    if not readme_path.exists():
        report["issues"].append(f"README not found: {readme_path}")
        return 2, report
    try:
        meta = read_meta(db_path)
    except sqlite3.Error as exc:
        report["issues"].append(f"cannot read meta table: {exc}")
        return 2, report
    report["meta"] = meta
    meta_issues = verify_meta_against_tables(db_path, meta)
    text = readme_path.read_text(encoding="utf-8")
    issues, ok = check_readme(text, meta, db_path.stat().st_size)
    report["issues"] = meta_issues + issues
    report["ok"] = ok
    return (0 if not report["issues"] else 1), report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Check README dictionary statistics against pinyin.sqlite meta")
    parser.add_argument("--db", type=pathlib.Path, default=DEFAULT_DB)
    parser.add_argument("--readme", type=pathlib.Path, default=DEFAULT_README)
    parser.add_argument("--json", action="store_true", help="emit machine-readable JSON")
    args = parser.parse_args(argv)
    code, report = run(args.db, args.readme)
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        for line in report["ok"]:
            print(f"OK: {line}")
        for issue in report["issues"]:
            print(f"ERROR: {issue}")
        if code == 0:
            print(f"PASS: README stats match pinyin.sqlite meta ({len(report['ok'])} checks)")
        else:
            print(f"FAIL: {len(report['issues'])} issue(s)")
    return code


if __name__ == "__main__":
    sys.exit(main())
