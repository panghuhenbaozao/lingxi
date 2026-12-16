import re
import sqlite3
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent


class StrokePrefixSQLTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = (ROOT / "Keyboard/Engine/PinyinEngine.swift").read_text(encoding="utf-8")
        match = re.search(
            r'sqlite3_prepare_v2\(handle, "([^"]+)", -1, &strokePrefixStmt, nil\)',
            source,
        )
        if match is None:
            raise AssertionError("Could not locate the production stroke prefix query")
        cls.query = match.group(1)

    def test_alias_codes_do_not_exhaust_unique_candidate_budget(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.execute("CREATE TABLE strokes (code TEXT, word TEXT, py TEXT, weight INTEGER)")
        db.executemany(
            "INSERT INTO strokes VALUES (?, ?, ?, ?)",
            [("hh" + "h" * n, "甲", "jia", 100) for n in range(1, 10)]
            + [("hh" + "h" * n + "s", "乙", "yi", 10) for n in range(1, 10)]
            + [("hh" + "h" * n + "p", "丙", "bing", 5) for n in range(1, 10)]
            + [("hh" + "h" * n + "n", "丁", "ding", 1) for n in range(1, 10)],
        )

        rows = db.execute(self.query, ("hh", "hi", 8)).fetchall()

        self.assertEqual([("甲", "jia"), ("乙", "yi"), ("丙", "bing"), ("丁", "ding")], rows)

    def test_shortest_completion_precedes_more_frequent_longer_completion(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.execute("CREATE TABLE strokes (code TEXT, word TEXT, py TEXT, weight INTEGER)")
        db.executemany(
            "INSERT INTO strokes VALUES (?, ?, ?, ?)",
            [("hs", "十", "shi", 20), ("hspn", "木", "mu", 1000), ("hss", "廿", "nian", 5)],
        )

        rows = db.execute(self.query, ("h", "i", 8)).fetchall()

        self.assertEqual([("十", "shi"), ("廿", "nian"), ("木", "mu")], rows)

    def test_packaged_rain_radical_prefix_keeps_later_unique_candidates(self):
        db = sqlite3.connect((ROOT / "Keyboard/Resources/pinyin.sqlite").as_uri() + "?mode=ro", uri=True)
        self.addCleanup(db.close)

        for prefix, upper in (("hnz", "hn{"), ("hnzs", "hnzt")):
            with self.subTest(prefix=prefix):
                rows = db.execute(self.query, (prefix, upper, 72)).fetchall()
                words = list(dict.fromkeys(word for word, _ in rows))[:36]
                self.assertEqual(36, len(words))
                self.assertIn("霉", words)
                self.assertIn("霄", words)


if __name__ == "__main__":
    unittest.main()
