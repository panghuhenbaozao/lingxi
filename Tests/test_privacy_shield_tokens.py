"""Source-level checks for AIPrivacyShield's outbound secret/token redaction rules.

Swift XCTest cannot run on Windows, so this test extracts the regex literals
from Shared/AIPrivacyShield.swift and compiles them with Python's re module.
It guards the token formats that Redactor already masks (Lingxi access/refresh
tokens, lx_ API keys, short sk-ant- keys, Bearer headers) against regressions
in the outbound AI privacy shield.
"""

from __future__ import annotations

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SHIELD_SOURCE = ROOT / "Shared" / "AIPrivacyShield.swift"

RULE_RE = re.compile(r'#"(.*?)"#,\s*"([A-Z]+)",\s*"([^"]+)"', re.S)

SECRET_SAMPLES = (
    "lxt.mock.token",
    "lxt.eyJhbGciOiJIUzI1NiJ9.signatureValue",
    "lxr_abcdefghijkl",
    "lx_live_abcdefghijkl",
    "lx_abcdefghijklmnop",
    "sk-ant-1234567890ab",
    "sk-abcdef1234567890abcd",
    "AIzaSyD-abcdefghijklmnopqrstuv",
    "ghp_abcdefghijklmnopqrst",
    "Bearer abcdef1234567890",
)

NON_SECRET_SAMPLES = (
    "lx",
    "lxt",
    "lx_short",
    "lxr_short",
    "Bearer",
    "sk-short",
    "普通文本没有密钥",
)


class PrivacyShieldTokenRuleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = SHIELD_SOURCE.read_text(encoding="utf-8")
        cls.rules = [(re.compile(pattern), tag, category) for pattern, tag, category in RULE_RE.findall(source)]
        cls.secret_rules = [regex for regex, tag, _ in cls.rules if tag == "SECRET"]

    def test_compiled_rules_are_present_and_compile(self):
        self.assertGreaterEqual(len(self.rules), 7)
        self.assertGreaterEqual(len(self.secret_rules), 1)
        tags = {tag for _, tag, _ in self.rules}
        for expected in ("SECRET", "ID", "EMAIL", "PHONE", "CARD", "IP"):
            self.assertIn(expected, tags)

    def test_secret_rules_cover_lingxi_and_provider_tokens(self):
        for sample in SECRET_SAMPLES:
            with self.subTest(sample=sample):
                self.assertTrue(
                    any(regex.search(sample) for regex in self.secret_rules),
                    f"SECRET rules do not redact token sample: {sample}",
                )

    def test_secret_rules_do_not_match_benign_text(self):
        for sample in NON_SECRET_SAMPLES:
            with self.subTest(sample=sample):
                self.assertFalse(
                    any(regex.search(sample) for regex in self.secret_rules),
                    f"SECRET rules false-positive on benign text: {sample}",
                )


if __name__ == "__main__":
    unittest.main()
