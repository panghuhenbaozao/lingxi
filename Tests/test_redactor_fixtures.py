"""Fixture and precision/recall checks for Redactor's email masking rule.

The Swift implementation in Shared/Redactor.swift cannot run on Windows, so this
test executes a line-for-line Python mirror of the rule list (same order, same
patterns, same validators) against the shared fixture scored by
Tests/RedactorTests.swift. The fixture is the single source of truth for both.
"""

from __future__ import annotations

import json
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
FIXTURE = ROOT / "Tests" / "Fixtures" / "redactor_cases.json"
REDACTOR_SWIFT = ROOT / "Shared" / "Redactor.swift"

# Keep this list in the same order as Redactor.compiledRules.
_NON_EMAIL_FILE_EXTENSIONS = {
    "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "bmp", "heic", "tif", "tiff",
    "pdf", "plist", "json", "xml", "yaml", "yml", "swift", "strings", "xib", "nib",
    "ttf", "otf", "woff", "woff2", "sqlite", "db", "log", "mp3", "mp4", "wav", "aac",
    "gz", "tar", "exe", "dll", "dylib", "class", "jar",
}


def _passes_luhn(digits: str) -> bool:
    total = 0
    should_double = False
    for ch in reversed(digits):
        if not ch.isdigit():
            return False
        value = ord(ch) - 48
        if should_double:
            doubled = value * 2
            total += doubled - 9 if doubled > 9 else doubled
        else:
            total += value
        should_double = not should_double
    return total % 10 == 0


def _is_likely_email(candidate: str) -> bool:
    at = candidate.rfind("@")
    if at < 0:
        return False
    domain = candidate[at + 1:].lower()
    labels = domain.split(".")
    if len(labels) < 2:
        return False
    if labels[-1] in _NON_EMAIL_FILE_EXTENSIONS:
        return False
    for label in labels:
        if not label or len(label) > 63:
            return False
        if label.startswith("-") or label.endswith("-"):
            return False
    return True


def _validate_card(candidate: str) -> bool:
    digits = "".join(ch for ch in candidate if ch.isdigit())
    return 16 <= len(digits) <= 19 and _passes_luhn(digits)


def _email_replacement(match: re.Match[str]) -> str:
    return "<masked:email>" if _is_likely_email(match.group(0)) else match.group(0)


# Each entry: (compiled regex, literal replacement or callable(match) -> str).
_RULES = [
    (re.compile(r"Bearer\s+[A-Za-z0-9._\-+/=]{8,}", re.IGNORECASE), "Bearer <masked:token>"),
    (re.compile(r"(?:lxt\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+|lxr_[A-Za-z0-9_\-]{12,})"), "<masked:token>"),
    (
        re.compile(
            r"(?:sk-ant-[A-Za-z0-9_\-]{12,}|sk-[A-Za-z0-9_\-]{16,}|AIza[0-9A-Za-z_\-]{20,}"
            r"|ghp_[A-Za-z0-9]{20,}|lx_live_[A-Za-z0-9_\-]{12,}|lxb_live_[A-Za-z0-9_\-]{12,}"
            r"|lx_[A-Za-z0-9_\-]{16,})"
        ),
        "<masked:key>",
    ),
    (
        re.compile(
            r"([?&](?:key|api_key|apikey|token|access_token|refresh_token|secret|password|passwd|auth|authorization|x-api-key)=)[^&#\s]+",
            re.IGNORECASE,
        ),
        lambda m: m.group(1) + "<masked:param>",
    ),
    (re.compile(r"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"), _email_replacement),
    (
        re.compile(
            r"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)"
        ),
        "<masked:id>",
    ),
    (
        re.compile(r"(?<!\d)(?:\d[ -]?){15,19}(?!\d)"),
        lambda m: "<masked:card>" if _validate_card(m.group(0)) else m.group(0),
    ),
    (re.compile(r"(?<!\d)1[3-9]\d{9}(?!\d)"), "<masked:phone>"),
]


def redact(text: str) -> str:
    output = text
    for regex, replacement in _RULES:
        if isinstance(replacement, str):
            output = regex.sub(lambda _m, r=replacement: r, output)
        else:
            output = regex.sub(replacement, output)
    return output


class RedactorMirrorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fixture = json.loads(FIXTURE.read_text(encoding="utf-8"))
        cls.cases = cls.fixture["cases"]

    def test_fixture_cases_match_mirror_and_are_idempotent(self):
        for case in self.cases:
            with self.subTest(case=case["name"]):
                output = redact(case["input"])
                self.assertEqual(case["expected"], output)
                self.assertEqual(output, redact(output), "redaction must be idempotent")

    def test_email_precision_and_recall_across_fixture(self):
        expected_emails: list[str] = []
        leaked: list[str] = []
        false_positives: list[str] = []
        total_masked_tokens = 0
        for case in self.cases:
            output = redact(case["input"])
            masked_count = output.count("<masked:email>")
            total_masked_tokens += masked_count
            emails = case.get("emails", [])
            expected_emails.extend(emails)
            for email in emails:
                if email in output:
                    leaked.append(f"{case['name']}: {email}")
            for benign in case.get("not_emails", []):
                if benign in case["input"] and benign not in output:
                    false_positives.append(f"{case['name']}: {benign}")
            self.assertGreaterEqual(masked_count, len(emails), case["name"])
        precision = (total_masked_tokens - len(false_positives)) / max(total_masked_tokens, 1)
        recall = (len(expected_emails) - len(leaked)) / max(len(expected_emails), 1)
        self.assertEqual([], leaked)
        self.assertEqual([], false_positives)
        self.assertEqual(1.0, precision)
        self.assertEqual(1.0, recall)
        self.assertGreaterEqual(len(expected_emails), 15)

    def test_typical_log_text_has_no_false_positives(self):
        sample = (
            "2026-12-20 00:23:27 [INFO] build v7.1.0 path=/var/log/lingxi/app.log "
            "icon@2x.png user@localhost @MainActor root@127.0.0.1 ?email=unknown"
        )
        self.assertEqual(sample, redact(sample))

    def test_swift_redactor_keeps_email_rule_between_params_and_id(self):
        source = REDACTOR_SWIFT.read_text(encoding="utf-8")
        email_at = source.index('"[A-Za-z0-9._%+\\\\-]+@[A-Za-z0-9.\\\\-]+\\\\.[A-Za-z]{2,}"')
        id_at = source.index('"(?<!\\\\d)[1-9]\\\\d{5}(?:19|20)')
        param_at = source.index("([?&](?:key|api_key")
        self.assertLess(param_at, email_at)
        self.assertLess(email_at, id_at)
        self.assertIn("<masked:email>", source)
        self.assertIn("isLikelyEmail", source)


if __name__ == "__main__":
    unittest.main()
