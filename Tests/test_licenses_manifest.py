"""Validate Tools/data/SOURCES.lock.json against the files on disk.

Checks:
- every file under Tools/data/ (except the lock itself) is listed;
- listed files that exist have matching size and SHA-256 (fail on mismatch);
  entries marked ``hash_encoding: text-lf`` are normalized CRLF -> LF first so
  Windows CRLF working copies and LF CI checkouts verify identically;
- git-ignored raw upstream rime_* downloads and generated resources that are
  absent are skipped with a printed note (they are documented as optional);
- generated resources that exist have matching hashes;
- the license manifest mentions every Tools/data file.
"""

from __future__ import annotations

import hashlib
import json
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
LOCK_PATH = ROOT / "Tools" / "data" / "SOURCES.lock.json"
DATA_DIR = ROOT / "Tools" / "data"
LICENSES_PATH = ROOT / "THIRD_PARTY_LICENSES.md"


def canonical_bytes(path: pathlib.Path, entry: dict) -> bytes:
    """Read file bytes in the manifest's canonical form.

    Text entries marked ``hash_encoding == "text-lf"`` are hashed after
    CRLF -> LF normalization so the manifest verifies identically on a Windows
    CRLF working copy and on an LF CI checkout. Binary files stay raw.
    """
    data = path.read_bytes()
    if entry.get("hash_encoding") == "text-lf":
        return data.replace(b"\r\n", b"\n")
    return data


def sha256_of(path: pathlib.Path, entry: dict | None = None) -> str:
    return hashlib.sha256(canonical_bytes(path, entry or {})).hexdigest()


class LicensesManifestTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.lock = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
        cls.entries = cls.lock["files"]
        cls.by_path = {entry["path"]: entry for entry in cls.entries}
        cls.generated = cls.lock["generated_resources"]

    def test_schema_and_unique_paths(self):
        self.assertEqual(1, self.lock["schema"])
        self.assertEqual("sha256", self.lock["hash_algorithm"])
        paths = [entry["path"] for entry in self.entries]
        self.assertEqual(len(paths), len(set(paths)))
        for entry in self.entries:
            with self.subTest(path=entry["path"]):
                for field in ("size", "sha256", "bundled_in_ipa", "license", "license_status"):
                    self.assertIn(field, entry)
                self.assertRegex(entry["sha256"], r"^[0-9a-f]{64}$")
                if not entry["bundled_in_ipa"]:
                    self.assertTrue(
                        entry["license_status"] in {
                            "verified-upstream-license-file",
                            "verified-upstream-repository-license",
                            "declared-in-file-header",
                            "project-authored",
                            "unverified",
                            "verified-upstream-license-file; secondary-upstream-terms-unverified",
                            "project-authored; underlying-source-unverified",
                        },
                        entry["license_status"],
                    )

    def test_every_tools_data_file_is_listed(self):
        actual = {
            path.relative_to(ROOT).as_posix()
            for path in DATA_DIR.rglob("*")
            if path.is_file() and path.name != "SOURCES.lock.json"
        }
        listed = set(self.by_path)
        self.assertEqual(set(), actual - listed, "unlisted files under Tools/data")
        missing = listed - actual
        for path in sorted(missing):
            with self.subTest(path=path):
                self.assertFalse(
                    self.by_path[path].get("required_in_workspace", True),
                    f"required Tools/data file missing on disk: {path}",
                )
                print(f"NOTE: skipping absent optional raw upstream file {path}")

    def test_present_hashes_and_sizes_match(self):
        for entry in self.entries:
            path = ROOT / entry["path"]
            if not path.exists():
                if not entry.get("required_in_workspace", True):
                    print(f"NOTE: skipping absent optional raw upstream file {entry['path']}")
                    continue
                self.fail(f"listed Tools/data file missing on disk: {entry['path']}")
            with self.subTest(path=entry["path"]):
                data = canonical_bytes(path, entry)
                self.assertEqual(entry["size"], len(data))
                self.assertEqual(entry["sha256"], hashlib.sha256(data).hexdigest())

    def test_generated_resources_hashes_when_present(self):
        for entry in self.generated:
            path = ROOT / entry["path"]
            if not path.exists():
                if entry.get("required_in_workspace"):
                    self.fail(f"required generated resource missing: {entry['path']}")
                print(f"NOTE: skipping absent generated resource {entry['path']}")
                continue
            with self.subTest(path=entry["path"]):
                data = canonical_bytes(path, entry)
                self.assertEqual(entry["size"], len(data))
                self.assertEqual(entry["sha256"], hashlib.sha256(data).hexdigest())
                self.assertTrue(entry["bundled_in_ipa"])

    def test_text_lf_entries_verify_from_crlf_and_lf_copies(self):
        text_entries = [
            entry for entry in self.entries + self.generated
            if entry.get("hash_encoding") == "text-lf"
        ]
        self.assertTrue(text_entries, "expected at least one text-lf manifest entry")
        with tempfile.TemporaryDirectory(prefix="lingxi-lock-eol-") as directory:
            base = pathlib.Path(directory)
            for entry in text_entries:
                path = ROOT / entry["path"]
                if not path.exists():
                    continue
                lf = canonical_bytes(path, entry)
                crlf = lf.replace(b"\n", b"\r\n")
                lf_path = base / "lf.bin"
                crlf_path = base / "crlf.bin"
                lf_path.write_bytes(lf)
                crlf_path.write_bytes(crlf)
                with self.subTest(path=entry["path"]):
                    self.assertEqual(entry["size"], len(lf))
                    self.assertEqual(entry["sha256"], sha256_of(lf_path, entry))
                    self.assertEqual(entry["sha256"], sha256_of(crlf_path, entry))
                    self.assertNotEqual(lf, crlf)

    def test_ipa_bundling_flags_match_project_yml(self):
        project = (ROOT / "project.yml").read_text(encoding="utf-8")
        bundled = [entry["path"] for entry in self.entries if entry["bundled_in_ipa"]]
        self.assertEqual([], bundled, "no Tools/data file may be copied directly into the IPA")
        for entry in self.generated:
            if entry["path"].startswith("Keyboard/Resources/"):
                self.assertIn(entry["path"], project)

    def test_license_manifest_mentions_every_data_file_and_unverified_items(self):
        text = LICENSES_PATH.read_text(encoding="utf-8")
        for entry in self.entries:
            with self.subTest(path=entry["path"]):
                self.assertIn(entry["path"], text)
        self.assertIn("SOURCES.lock.json", text)
        self.assertIn("unverified", text.lower())
        unverified = [entry["path"] for entry in self.entries if "unverified" in entry["license_status"]]
        self.assertIn("Tools/data/wowtype/regress.tsv", unverified)
        for path in unverified:
            self.assertIn(path, text)

    def test_bundled_third_party_entries_record_upstream_and_license(self):
        for entry in self.entries:
            if not entry["bundled_in_ipa"]:
                continue
            with self.subTest(path=entry["path"]):
                upstream = entry.get("upstream")
                self.assertIsNotNone(upstream, "bundled third-party data needs upstream URL")
                self.assertTrue(upstream.get("url", "").startswith("https://"))
                self.assertTrue(entry["license"])
                self.assertTrue(entry["modification"])


if __name__ == "__main__":
    unittest.main()
