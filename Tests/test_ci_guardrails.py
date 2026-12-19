import importlib.util
import pathlib
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
MODULE_PATH = ROOT / "Tools" / "ci_guardrails.py"

spec = importlib.util.spec_from_file_location("ci_guardrails", MODULE_PATH)
ci_guardrails = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(ci_guardrails)


class GuardrailTests(unittest.TestCase):
    def test_repository_passes_current_guardrails(self):
        errors, _warnings = ci_guardrails.evaluate()
        self.assertEqual([], errors)

    def test_forbidden_patterns_detected(self):
        sample = 'try! foo()\n_ = x as! String\n_ = URL(string: "https://example.com")!\nprint("x")\nDispatchQueue.main.sync {}\n'
        hits = []
        for label, pattern in ci_guardrails.FORBIDDEN_SWIFT:
            if pattern.search(sample):
                hits.append(label)
        self.assertEqual({"try!", "as!", "URL(string:...)!", "print(", "DispatchQueue.main.sync"}, set(hits))

    def test_force_cast_and_url_force_unwrap_reported_by_file_scanner(self):
        errs = ci_guardrails.forbidden_errors_for_file(
            "Shared/Sample.swift",
            'let s = obj as! String\nlet u = URL(string: "https://example.com")!\n',
        )
        self.assertEqual(2, len(errs))
        self.assertIn("as!", errs[0])
        self.assertIn("URL(string:...)!", errs[1])

    def test_app_and_keyboard_uiimage_data_pattern_detected(self):
        app_errs = ci_guardrails.forbidden_errors_for_file("App/Views/SampleView.swift", "let img = UIImage(data: raw)")
        kb_errs = ci_guardrails.forbidden_errors_for_file("Keyboard/UI/Panel.swift", "let img = UIImage(data: raw)")
        self.assertEqual(1, len(app_errs))
        self.assertEqual(1, len(kb_errs))
        self.assertIn("UIImage(data:", kb_errs[0])

    def test_fatal_error_allowlist(self):
        allowed = 'fatalError("init(coder:) has not been implemented")'
        rejected = 'fatalError("boom")'
        self.assertTrue(ci_guardrails.FATAL_ERROR_OK.search(allowed))
        self.assertFalse(ci_guardrails.FATAL_ERROR_OK.search(rejected))

    def test_design_md_changelog_is_rejected(self):
        self.assertEqual([], ci_guardrails.design_doc_errors("# Design\n\n## 1. Rules\n"))
        errs = ci_guardrails.design_doc_errors("# Design\n\n## Changelog\n- v1\n")
        self.assertEqual(1, len(errs))
        self.assertIn("CHANGELOG.md", errs[0])

    def test_test_line_ceiling_ratchet_enforced(self):
        allowlist = ci_guardrails.load_allowlist()
        self.assertEqual(800, allowlist.get("default_max_test_swift_lines"))
        self.assertIn("Tests/LingxiTests.swift", allowlist.get("test_max_swift_lines", {}))
        errors, warnings = ci_guardrails.line_limit_errors(allowlist)
        self.assertEqual([], errors)
        self.assertEqual([], warnings)


if __name__ == "__main__":
    unittest.main()
