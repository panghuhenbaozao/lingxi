"""Exercise the actual IPA verifier against small generated archives; never extract them."""
import json
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[1]
VERIFIER = ROOT / "Tools" / "verify_ipa.py"
APP = "Payload/Lingxi.app/"
EXT = APP + "PlugIns/LingxiKeyboard.appex/"


class VerifyIPATests(unittest.TestCase):
    def fixture(self):
        main = {
            "CFBundleIdentifier": "com.lingxi.ime",
            "CFBundleExecutable": "Lingxi",
            "CFBundleShortVersionString": "7.1.0",
            "CFBundleVersion": "42",
            "MinimumOSVersion": "16.0",
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["lingxi"]}],
        }
        keyboard = {
            "CFBundleIdentifier": "com.lingxi.ime.keyboard",
            "CFBundleExecutable": "LingxiKeyboard",
            "CFBundleShortVersionString": "7.1.0",
            "CFBundleVersion": "42",
            "MinimumOSVersion": "16.0",
            "NSExtension": {
                "NSExtensionPointIdentifier": "com.apple.keyboard-service",
                "NSExtensionPrincipalClass": "LingxiKeyboard.KeyboardViewController",
                "NSExtensionAttributes": {"IsASCIICapable": True, "RequestsOpenAccess": True},
            },
        }
        files = {
            APP + "Info.plist": plistlib.dumps(main),
            EXT + "Info.plist": plistlib.dumps(keyboard),
            APP + "Lingxi": b"\xcf\xfa\xed\xfe" + bytes(28),
            EXT + "LingxiKeyboard": b"\xcf\xfa\xed\xfe" + bytes(28),
            EXT + "pinyin.sqlite": b"SQLite format 3\x00" + bytes(100),
            EXT + "supplement_lexicon.tsv": "lingxi\t灵犀\n".encode(),
        }
        return files

    def run_verifier(self, files):
        with tempfile.TemporaryDirectory(prefix="lingxi-ipa-test-") as directory:
            archive = Path(directory) / "fixture.ipa"
            with zipfile.ZipFile(archive, "w") as output:
                for name, data in files.items():
                    output.writestr(name, data)
            result = subprocess.run([sys.executable, "-I", str(VERIFIER), str(archive)],
                                    capture_output=True, text=True, encoding="utf-8", timeout=15)
            return result

    def test_unsigned_app_and_one_keyboard_with_offline_resources_pass(self):
        result = self.run_verifier(self.fixture())
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report["app_id_count"], 2)
        self.assertFalse(report["signature_verified"])
        self.assertEqual(report["keyboard_bundle_id"], "com.lingxi.ime.keyboard")

    def test_equivalent_minimum_os_versions_are_accepted(self):
        files = self.fixture()
        for prefix in (APP, EXT):
            info = plistlib.loads(files[prefix + "Info.plist"])
            info["MinimumOSVersion"] = "16.0.0"
            files[prefix + "Info.plist"] = plistlib.dumps(info)
        result = self.run_verifier(files)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_dictionary_is_rejected(self):
        files = self.fixture()
        del files[EXT + "pinyin.sqlite"]
        result = self.run_verifier(files)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("pinyin.sqlite", result.stderr)

    def test_non_keyboard_or_extra_extension_is_rejected(self):
        files = self.fixture()
        info = plistlib.loads(files[EXT + "Info.plist"])
        info["NSExtension"]["NSExtensionPointIdentifier"] = "com.apple.widgetkit-extension"
        files[EXT + "Info.plist"] = plistlib.dumps(info)
        result = self.run_verifier(files)
        self.assertEqual(result.returncode, 1)
        self.assertIn("not a keyboard service", result.stderr)
        files = self.fixture()
        files[APP + "PlugIns/Extra.appex/Info.plist"] = files[EXT + "Info.plist"]
        result = self.run_verifier(files)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Expected one keyboard extension", result.stderr)

    def test_wrong_bundle_id_or_version_is_rejected(self):
        for key, value in [("CFBundleIdentifier", "com.other.keyboard"), ("CFBundleVersion", "99"), ("MinimumOSVersion", "17.0")]:
            with self.subTest(key=key):
                files = self.fixture()
                info = plistlib.loads(files[EXT + "Info.plist"])
                info[key] = value
                files[EXT + "Info.plist"] = plistlib.dumps(info)
                result = self.run_verifier(files)
                self.assertEqual(result.returncode, 1)
                expected = "bundle identifier" if key == "CFBundleIdentifier" else key
                self.assertIn(expected, result.stderr)

    def test_traversal_paths_and_broken_binaries_are_rejected(self):
        files = self.fixture()
        files["Payload/../escape"] = b"bad"
        result = self.run_verifier(files)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Invalid archive path", result.stderr)
        files = self.fixture()
        files[EXT + "LingxiKeyboard"] = b"not a binary"
        result = self.run_verifier(files)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Mach-O", result.stderr)
        files = self.fixture()
        files[EXT + "pinyin.sqlite"] = b"not a database"
        result = self.run_verifier(files)
        self.assertEqual(result.returncode, 1)
        self.assertIn("SQLite header", result.stderr)

    def test_missing_callback_scheme_is_rejected(self):
        files = self.fixture()
        info = plistlib.loads(files[APP + "Info.plist"])
        info["CFBundleURLTypes"] = []
        files[APP + "Info.plist"] = plistlib.dumps(info)
        result = self.run_verifier(files)
        self.assertEqual(result.returncode, 1)
        self.assertIn("callback URL scheme", result.stderr)


if __name__ == "__main__":
    unittest.main()
