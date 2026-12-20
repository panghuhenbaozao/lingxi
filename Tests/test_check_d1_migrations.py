import importlib.util
import pathlib
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCRIPT_PATH = ROOT / "Tools" / "check_d1_migrations.py"

spec = importlib.util.spec_from_file_location("check_d1_migrations", SCRIPT_PATH)
mod = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(mod)


class CheckD1MigrationsTests(unittest.TestCase):
    def test_repo_predeploy_migrations_pass(self):
        files, hits = mod.scan_migrations(ROOT / "CloudflareWorker" / "migrations")
        self.assertTrue(files, "CloudflareWorker/migrations should contain SQL files")
        self.assertEqual([], hits)

    def test_safe_sql_and_comments_pass(self):
        safe_sql = (
            "-- comment mentioning DROP TABLE and DELETE FROM is fine\n"
            "/* block\nDROP TABLE\ncomment */\n"
            "ALTER TABLE passkey_challenges ADD COLUMN mode TEXT NOT NULL DEFAULT 'login';\n"
            "CREATE TABLE t (id TEXT, user_id TEXT REFERENCES users(id) ON DELETE CASCADE);\n"
            "INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (5, 'x');\n"
            "CREATE TABLE note (text TEXT DEFAULT 'DROP TABLE literal');\n"
        )
        with tempfile.TemporaryDirectory(prefix="lingxi-d1-guard-") as tmp:
            root = pathlib.Path(tmp)
            (root / "0001_safe.sql").write_text(safe_sql, encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "-X", "utf8", "-B", str(SCRIPT_PATH), str(root)],
                text=True,
                encoding="utf-8",
                capture_output=True,
            )
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)

    def test_destructive_statements_are_blocked(self):
        cases = (
            "DROP TABLE IF EXISTS clipboard_relays;",
            "ALTER TABLE users DROP COLUMN old;",
            "ALTER TABLE users RENAME TO users_old;",
            "DELETE FROM users WHERE id = 'x';",
            "ALTER TABLE users\n  DROP CONSTRAINT foo;",
        )
        with tempfile.TemporaryDirectory(prefix="lingxi-d1-guard-bad-") as tmp:
            base = pathlib.Path(tmp)
            for idx, sql in enumerate(cases):
                case_dir = base / f"case_{idx}"
                case_dir.mkdir()
                (case_dir / "0002_bad.sql").write_text(sql + "\n", encoding="utf-8")
                res = subprocess.run(
                    [sys.executable, "-X", "utf8", "-B", str(SCRIPT_PATH), str(case_dir)],
                    text=True,
                    encoding="utf-8",
                    capture_output=True,
                )
                self.assertEqual(1, res.returncode, f"expected failure for {sql}: {res.stdout}")


if __name__ == "__main__":
    unittest.main()
