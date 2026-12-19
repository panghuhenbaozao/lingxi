"""Guard README dictionary statistics against Keyboard/Resources/pinyin.sqlite meta."""

from __future__ import annotations

import importlib.util
import pathlib
import re
import sqlite3
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
MODULE_PATH = ROOT / "Tools" / "check_docs_stats.py"
DB_PATH = ROOT / "Keyboard" / "Resources" / "pinyin.sqlite"
README_PATH = ROOT / "README.md"

spec = importlib.util.spec_from_file_location("check_docs_stats", MODULE_PATH)
assert spec is not None and spec.loader is not None
check_docs_stats = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_docs_stats)


class DocsStatsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not DB_PATH.exists():
            raise unittest.SkipTest(f"pinyin.sqlite not present at {DB_PATH}")
        cls.meta = check_docs_stats.read_meta(DB_PATH)

    def test_repository_readme_matches_database_meta(self):
        code, report = check_docs_stats.run(DB_PATH, README_PATH)
        self.assertEqual([], report["issues"])
        self.assertEqual(0, code)
        self.assertGreaterEqual(len(report["ok"]), 7)

    def test_meta_matches_actual_table_counts(self):
        self.assertEqual([], check_docs_stats.verify_meta_against_tables(DB_PATH, self.meta))

    def test_stale_numbers_are_reported(self):
        text = README_PATH.read_text(encoding="utf-8")
        stale_number = int(self.meta["entries"]) + 1
        stale, count = re.subn(
            r"\*\*[\d,]+ 条雾凇现代中文词条\*\*",
            f"**{stale_number:,} 条雾凇现代中文词条**",
            text,
            count=1,
        )
        self.assertEqual(1, count)
        issues, _ok = check_docs_stats.check_readme(stale, self.meta, DB_PATH.stat().st_size)
        self.assertTrue(any("rime-ice modern Chinese entries" in item for item in issues), issues)
        self.assertTrue(any(f"{stale_number:,}" in item for item in issues), issues)

    def test_missing_claim_is_reported(self):
        issues, _ok = check_docs_stats.check_readme("no stats here", self.meta, DB_PATH.stat().st_size)
        self.assertGreaterEqual(len(issues), len(check_docs_stats.CLAIMS))

    def test_wrong_size_is_reported(self):
        text = README_PATH.read_text(encoding="utf-8")
        wrong_size = round(DB_PATH.stat().st_size / (1024 * 1024)) + 10
        stale, count = re.subn(r"（约 \d+ MB）", f"（约 {wrong_size} MB）", text, count=1)
        self.assertEqual(1, count)
        issues, _ok = check_docs_stats.check_readme(stale, self.meta, DB_PATH.stat().st_size)
        self.assertTrue(any("pinyin.sqlite ≈" in item for item in issues), issues)

    def test_cli_exit_code_and_json(self):
        result = subprocess.run(
            [sys.executable, "-X", "utf8", "-B", str(MODULE_PATH), "--json"],
            capture_output=True, text=True, encoding="utf-8", timeout=30,
        )
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertIn('"meta"', result.stdout)

    def test_missing_database_returns_two(self):
        with tempfile.TemporaryDirectory() as directory:
            code, report = check_docs_stats.run(pathlib.Path(directory) / "missing.sqlite", README_PATH)
        self.assertEqual(2, code)
        self.assertTrue(any("database not found" in item for item in report["issues"]))

    def test_sample_db_meta_mismatch_detected(self):
        with tempfile.TemporaryDirectory() as directory:
            sample = pathlib.Path(directory) / "sample.sqlite"
            tmp_con = sqlite3.connect(sample)
            tmp_con.executescript(
                "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);"
                "CREATE TABLE dict (word TEXT);"
                "INSERT INTO meta VALUES ('entries', '3');"
                "INSERT INTO dict VALUES ('a');"
            )
            tmp_con.commit()
            tmp_con.close()
            meta = check_docs_stats.read_meta(sample)
            issues = check_docs_stats.verify_meta_against_tables(sample, meta)
            self.assertTrue(any("entries" in item and "1 rows" in item for item in issues), issues)


if __name__ == "__main__":
    unittest.main()
