"""Guard the static Swift integrity checker's Xcode target source coverage.

project.yml compiles Keyboard/Engine/PinyinSyllables.swift into the Lingxi app
target in addition to App/ and Shared/. The duplicate-symbol scan must include
that explicit file entry; otherwise the Lingxi target coverage silently drifts.
"""

from __future__ import annotations

import importlib.util
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
MODULE_PATH = ROOT / "Tools" / "verify_swift_integrity.py"

spec = importlib.util.spec_from_file_location("verify_swift_integrity", MODULE_PATH)
assert spec is not None and spec.loader is not None
verify_swift_integrity = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify_swift_integrity)


class VerifySwiftIntegrityTargetTests(unittest.TestCase):
    def test_lingxi_target_scans_explicit_pinyin_syllables_source(self):
        entries = verify_swift_integrity.TARGET_SOURCES["Lingxi"]
        self.assertIn("Keyboard/Engine/PinyinSyllables.swift", entries)
        files = verify_swift_integrity._iter_target_swift_files(ROOT, entries)
        rels = {path.relative_to(ROOT).as_posix() for path in files}
        self.assertIn("Keyboard/Engine/PinyinSyllables.swift", rels)

    def test_target_source_entries_exist_on_disk(self):
        for target, entries in verify_swift_integrity.TARGET_SOURCES.items():
            for entry in entries:
                with self.subTest(target=target, entry=entry):
                    self.assertTrue((ROOT / entry).exists(), f"{entry} does not exist")

    def test_iter_target_swift_files_supports_directory_and_file_entries(self):
        with tempfile.TemporaryDirectory(prefix="lingxi-integrity-") as directory:
            base = pathlib.Path(directory)
            (base / "App").mkdir()
            (base / "App" / "Main.swift").write_text("struct Main {}\n", encoding="utf-8")
            (base / "Explicit.swift").write_text("enum Explicit {}\n", encoding="utf-8")
            (base / "notes.txt").write_text("not swift\n", encoding="utf-8")

            files = verify_swift_integrity._iter_target_swift_files(
                base, ["App", "Explicit.swift", "notes.txt", "missing-dir"]
            )
            self.assertEqual(
                ["App/Main.swift", "Explicit.swift"],
                [path.relative_to(base).as_posix() for path in files],
            )


if __name__ == "__main__":
    unittest.main()
