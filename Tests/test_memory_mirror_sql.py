import re
import sqlite3
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent


class MemoryMirrorSQLTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = (ROOT / "Shared/AICognitiveMemoryDB.swift").read_text(encoding="utf-8")
        section = source.split("func upsertVaultNote(", 1)[1].split("func fetchVaultNotes(", 1)[0]
        cls.note_sql = re.search(r'let sql = """(.*?)"""', section, re.DOTALL).group(1)
        cls.link_sql = re.search(r'let linkSQL = "([^"]+)"', section).group(1)
        version_section = source.split("private func promptDataVersionUnsafe()", 1)[1].split(
            "func invalidatePromptContextCache()", 1
        )[0]
        cls.version_sql = re.search(
            r'sqlite3_prepare_v2\(db, "([^"]+)"', version_section
        ).group(1)

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        url = Path(directory.name) / "memory.sqlite"
        self.db = sqlite3.connect(url)
        self.addCleanup(self.db.close)
        self.other = sqlite3.connect(url)
        self.addCleanup(self.other.close)
        self.db.executescript("""
            CREATE TABLE learned_memories (id TEXT PRIMARY KEY, source TEXT);
            CREATE TABLE vault_notes (
                id TEXT, slug TEXT UNIQUE, title TEXT, folder TEXT,
                summary TEXT, body_markdown TEXT, tags_csv TEXT,
                strength REAL, recall_count INTEGER, source TEXT,
                is_pinned INTEGER, created_at INTEGER, updated_at INTEGER,
                last_recalled_at INTEGER
            );
            CREATE TABLE vault_links (
                from_slug TEXT, to_slug TEXT, relation TEXT, weight REAL,
                updated_at INTEGER, UNIQUE(from_slug, to_slug)
            );
        """)

    def upsert_note(self, required_memory_id):
        values = (
            "note-id", "manual-memory-fact-id", "Test fact", "persona",
            "Test summary", "Test body", "manual", 0.96, 0,
            "user_manual", 1, 0, 0, 0,
            required_memory_id, required_memory_id, 0,
        )
        self.db.execute(self.note_sql, values[:self.note_sql.count("?")])
        self.db.commit()

    def upsert_link(self):
        self.db.execute(
            self.link_sql,
            ("manual-memory-fact-id", "index-note", "related", 1.0, 0, "manual-memory-fact-id")[:self.link_sql.count("?")],
        )
        self.db.commit()

    def test_external_committed_deletion_changes_prompt_data_version(self):
        self.db.execute("INSERT INTO learned_memories VALUES ('fact-id', 'user_manual')")
        self.db.commit()
        version = self.db.execute(self.version_sql).fetchone()[0]

        self.other.execute("DELETE FROM learned_memories WHERE id = 'fact-id'")
        self.other.commit()

        self.assertNotEqual(version, self.db.execute(self.version_sql).fetchone()[0])
        self.assertEqual([], self.db.execute("SELECT id FROM learned_memories").fetchall())

    def test_rolled_back_deletion_keeps_prompt_data_version_and_memory(self):
        self.db.execute("INSERT INTO learned_memories VALUES ('fact-id', 'user_manual')")
        self.db.commit()
        version = self.db.execute(self.version_sql).fetchone()[0]

        self.other.execute("DELETE FROM learned_memories WHERE id = 'fact-id'")
        self.other.rollback()

        self.assertEqual(version, self.db.execute(self.version_sql).fetchone()[0])
        self.assertEqual([('fact-id',)], self.db.execute("SELECT id FROM learned_memories").fetchall())

    def test_repeated_reads_keep_prompt_data_version_stable(self):
        version = self.db.execute(self.version_sql).fetchone()[0]

        self.other.execute("SELECT id FROM learned_memories").fetchall()
        self.db.execute("SELECT slug FROM vault_notes").fetchall()

        self.assertEqual(version, self.db.execute(self.version_sql).fetchone()[0])

    def test_old_snapshot_cannot_recreate_memory_deleted_by_other_connection(self):
        self.db.execute("INSERT INTO learned_memories VALUES ('fact-id', 'user_manual')")
        self.db.commit()
        snapshot_id = self.db.execute("SELECT id FROM learned_memories").fetchone()[0]
        self.upsert_note(snapshot_id)
        self.other.execute("BEGIN IMMEDIATE")
        self.other.execute("DELETE FROM learned_memories WHERE id = ?", (snapshot_id,))
        self.other.execute("DELETE FROM vault_notes")
        self.other.execute("DELETE FROM vault_links")
        self.other.commit()

        self.upsert_note(snapshot_id)

        self.assertEqual([], self.db.execute("SELECT slug FROM vault_notes").fetchall())

    def test_stale_snapshot_cannot_overwrite_an_existing_note(self):
        self.db.execute("INSERT INTO learned_memories VALUES ('fact-id', 'user_manual')")
        self.db.commit()
        self.upsert_note("fact-id")
        self.other.execute("DELETE FROM learned_memories WHERE id = 'fact-id'")
        self.other.commit()
        self.db.execute("UPDATE vault_notes SET summary = 'independent edit'")
        self.db.commit()

        self.upsert_note("fact-id")

        self.assertEqual([("independent edit",)], self.db.execute("SELECT summary FROM vault_notes").fetchall())

    def test_existing_manual_memory_can_create_mirror(self):
        self.db.execute("INSERT INTO learned_memories VALUES ('fact-id', 'user_manual')")
        self.db.commit()

        self.upsert_note("fact-id")

        self.assertEqual([("Test summary",)], self.db.execute("SELECT summary FROM vault_notes").fetchall())

    def test_nonmanual_memory_cannot_authorize_manual_mirror(self):
        self.db.execute("INSERT INTO learned_memories VALUES ('fact-id', 'local_auto')")
        self.db.commit()

        self.upsert_note("fact-id")

        self.assertEqual([], self.db.execute("SELECT slug FROM vault_notes").fetchall())

    def test_independent_note_does_not_require_a_memory(self):
        self.upsert_note(None)

        self.assertEqual(1, self.db.execute("SELECT count(*) FROM vault_notes").fetchone()[0])

    def test_deleted_parent_cannot_receive_new_outgoing_links(self):
        self.upsert_note(None)
        self.other.execute("DELETE FROM vault_notes")
        self.other.commit()
        self.upsert_link()

        self.assertEqual([], self.db.execute("SELECT from_slug FROM vault_links").fetchall())

    def test_existing_parent_can_receive_outgoing_links(self):
        self.upsert_note(None)
        self.upsert_link()

        self.assertEqual([("index-note",)], self.db.execute("SELECT to_slug FROM vault_links").fetchall())


if __name__ == "__main__":
    unittest.main()
