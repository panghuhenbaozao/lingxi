import re
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
TOKENS_SOURCE = ROOT / "Shared" / "DesignTokens.swift"


class DesignTokenTests(unittest.TestCase):
    def test_semantic_corner_radii_stay_within_compact_ui_scale(self):
        source = TOKENS_SOURCE.read_text(encoding="utf-8")
        match = re.search(r"enum Radius\s*\{(?P<body>.*?)\n\s*\}", source, re.DOTALL)
        self.assertIsNotNone(match, "Design.Radius must remain defined")

        radii = {
            name: float(value)
            for name, value in re.findall(
                r"static let (\w+): CGFloat = ([0-9.]+)",
                match.group("body"),
            )
            if name != "full"
        }
        self.assertTrue(radii, "Expected semantic radius tokens")
        for name, value in radii.items():
            with self.subTest(token=name):
                self.assertLessEqual(value, 8, f"{name} radius exceeds the compact UI limit")
