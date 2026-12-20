#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Pre-deploy D1 migration safety guard (P1-11).

Pre-deploy migrations (`CloudflareWorker/migrations/`) run while the previous
Worker version is still serving traffic, so destructive SQL statements
(`DROP TABLE`, `DROP COLUMN`, `RENAME TO`, `DELETE FROM`, `ALTER TABLE ... DROP`)
are forbidden here. Destructive cleanup must live in
`CloudflareWorker/migrations_post_deploy/` and run only after the new Worker
passes post-deploy verification.

Usage:
    python -X utf8 -B Tools/check_d1_migrations.py [migrations_dir]

Exit codes:
    0 - no destructive statements found
    1 - destructive statement(s) detected
"""

from __future__ import annotations

import pathlib
import re
import sys

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_MIGRATIONS_DIR = ROOT / "CloudflareWorker" / "migrations"

DESTRUCTIVE: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("DROP TABLE", re.compile(r"\bDROP\s+TABLE\b", re.IGNORECASE)),
    ("DROP COLUMN", re.compile(r"\bDROP\s+COLUMN\b", re.IGNORECASE)),
    ("RENAME TO", re.compile(r"\bRENAME\s+TO\b", re.IGNORECASE)),
    ("DELETE FROM", re.compile(r"\bDELETE\s+FROM\b", re.IGNORECASE)),
    ("ALTER TABLE ... DROP", re.compile(r"\bALTER\s+TABLE\b[^;]*\bDROP\b", re.IGNORECASE)),
)


def strip_sql(text: str) -> str:
    """Remove SQL comments and single-quoted literals while preserving newlines."""
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        if text.startswith("--", i):
            j = text.find("\n", i)
            i = n if j == -1 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            end = n if j == -1 else j + 2
            # Preserve newline count so reported line numbers stay accurate.
            out.append("\n" * text[i:end].count("\n") or " ")
            i = end
        elif text[i] == "'":
            j = i + 1
            newlines = 0
            while j < n:
                if text[j] == "\n":
                    newlines += 1
                if text[j] == "'":
                    if j + 1 < n and text[j + 1] == "'":
                        j += 2
                        continue
                    j += 1
                    break
                j += 1
            out.append("''" + ("\n" * newlines))
            i = j
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def scan_migrations(migrations_dir: pathlib.Path) -> tuple[list[pathlib.Path], list[str]]:
    """Scan all `.sql` files in `migrations_dir` and return `(files, hits)`."""
    files = sorted(migrations_dir.glob("*.sql")) if migrations_dir.is_dir() else []
    hits: list[str] = []
    for path in files:
        cleaned = strip_sql(path.read_text(encoding="utf-8", errors="replace"))
        for label, pattern in DESTRUCTIVE:
            for match in pattern.finditer(cleaned):
                line = cleaned.count("\n", 0, match.start()) + 1
                hits.append(f"{path.as_posix()}:{line}: destructive statement `{label}`")
    return files, hits


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    target = pathlib.Path(args[0]) if args else DEFAULT_MIGRATIONS_DIR
    files, hits = scan_migrations(target)
    if not files:
        print(f"::warning::未找到预部署迁移文件：{target}")
        return 0
    if hits:
        for hit in hits:
            print(f"::error::{hit}")
        print(
            "::error::预部署迁移（migrations/）包含破坏性语句；请改为部署前增量迁移，"
            "并把破坏性变更放到 migrations_post_deploy/（新 Worker 通过验收后再执行）。"
        )
        return 1
    print(
        f"D1 migration guard OK: scanned {len(files)} pre-deploy migration file(s), "
        "no destructive statements (migrations_post_deploy/ is exempt)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
