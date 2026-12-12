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

    def test_direct_urlsession_is_detected_outside_the_gate(self):
        hits = ci_guardrails.direct_session_errors_for_text(
            "Shared/Sample.swift",
            "let session = URLSession(configuration: cfg)\n",
        )
        self.assertEqual(1, len(hits))
        self.assertIn("Shared/NetworkSessionGate", hits[0])

    def test_gate_factory_itself_is_allowed(self):
        hits = ci_guardrails.direct_session_errors_for_text(
            "Shared/NetworkSessionGate.swift",
            "return URLSession(configuration: configuration)\n",
        )
        self.assertEqual([], hits)

    def test_tests_directory_may_build_spy_sessions(self):
        hits = ci_guardrails.direct_session_errors_for_text(
            "Tests/PrivacyZeroNetworkTests.swift",
            "let spy = URLSession(configuration: cfg)\n",
        )
        self.assertEqual([], hits)

    def test_tryurlsession_function_name_is_not_a_false_positive(self):
        # tryURLSession( 是函数名，不是直建会话，门禁不得误判。
        hits = ci_guardrails.direct_session_errors_for_text(
            "Shared/Services/CloudBackendClient.swift",
            "func tryURLSession(base: String) async throws -> (Int, Data) {\n",
        )
        self.assertEqual([], hits)


    # --- 出网闸门扩展 ---
    def test_urlsession_shared_is_detected(self):
        hits = ci_guardrails.direct_session_errors_for_text(
            "Shared/Sample.swift", "let (d, _) = try await URLSession.shared.data(from: url)\n"
        )
        self.assertEqual(1, len(hits))
        self.assertIn("URLSession.shared", hits[0])

    def test_nwconnection_outside_allowlist_is_detected(self):
        hits = ci_guardrails.direct_session_errors_for_text(
            "Keyboard/Engine/Sample.swift", "let c = NWConnection(host: h, port: p, using: .tcp)\n"
        )
        self.assertEqual(1, len(hits))
        self.assertIn("RAW_CONNECTION_ALLOWLIST", hits[0])

    def test_audited_nwconnection_call_sites_are_allowed(self):
        for rel in ci_guardrails.RAW_CONNECTION_ALLOWLIST:
            self.assertEqual(
                [], ci_guardrails.direct_session_errors_for_text(rel, "let c = NWConnection(to: e, using: .tls)\n")
            )

    # --- 跨 target 可见性（复现 CI #109-#111：SelectionUndoRecord 只在键盘 target 声明）---
    def test_keyboard_only_type_used_from_shared_is_rejected(self):
        errs = ci_guardrails.target_visibility_errors_for_texts({
            "Keyboard/UI/UndoSupport.swift": "struct SelectionUndoRecord { let text: String }\n",
            "Shared/KeyboardUndoHistory.swift": "final class KeyboardUndoHistory {\n    var last: SelectionUndoRecord?\n}\n",
        })
        self.assertTrue(errs)
        self.assertTrue(all("SelectionUndoRecord" in e for e in errs))
        self.assertTrue(any("target Lingxi " in e for e in errs))

    def test_shared_types_are_visible_to_every_target(self):
        errs = ci_guardrails.target_visibility_errors_for_texts({
            "Shared/Debounce.swift": "final class Debouncer {}\n",
            "App/Views/A.swift": "let d = Debouncer()\n",
            "Keyboard/UI/B.swift": "let d = Debouncer()\n",
            "Tests/CTests.swift": "let d = Debouncer()\n",
        })
        self.assertEqual([], errs)

    def test_tests_see_engine_but_not_keyboard_ui(self):
        errs = ci_guardrails.target_visibility_errors_for_texts({
            "Keyboard/Engine/E.swift": "final class PinyinEngine {}\n",
            "Keyboard/UI/V.swift": "final class CandidateBarView {}\n",
            "Tests/T.swift": "let e = PinyinEngine()\nlet v = CandidateBarView()\n",
        })
        self.assertEqual(1, len(errs))
        self.assertIn("CandidateBarView", errs[0])
        self.assertIn("LingxiTests", errs[0])

    def test_type_names_in_comments_and_strings_are_ignored(self):
        errs = ci_guardrails.target_visibility_errors_for_texts({
            "Keyboard/UI/V.swift": "final class CandidateBarView {}\n",
            "App/A.swift": '// CandidateBarView lives in the keyboard\nlet s = "CandidateBarView"\n',
        })
        self.assertEqual([], errs)

    # --- private 成员跨 extension 文件（复现 CI #111：invalidateEngineAndCandidateCaches）---
    def test_private_controller_member_used_from_other_extension_is_rejected(self):
        errs = ci_guardrails.private_cross_file_errors_for_texts({
            "Keyboard/KeyboardViewController.swift":
                "final class KeyboardViewController {\n    private func invalidateEngineAndCandidateCaches() {}\n}\n",
            "Keyboard/KeyboardViewController+Undo.swift":
                "extension KeyboardViewController {\n    func undo() { invalidateEngineAndCandidateCaches() }\n}\n",
        })
        self.assertEqual(1, len(errs))
        self.assertIn("invalidateEngineAndCandidateCaches", errs[0])
        self.assertIn("KeyboardViewController+Undo.swift:2", errs[0])

    def test_internal_controller_member_is_allowed(self):
        errs = ci_guardrails.private_cross_file_errors_for_texts({
            "Keyboard/KeyboardViewController.swift":
                "final class KeyboardViewController {\n    func invalidateEngineAndCandidateCaches() {}\n}\n",
            "Keyboard/KeyboardViewController+Undo.swift":
                "extension KeyboardViewController {\n    func undo() { invalidateEngineAndCandidateCaches() }\n}\n",
        })
        self.assertEqual([], errs)

    def test_same_private_name_redeclared_locally_is_not_flagged(self):
        errs = ci_guardrails.private_cross_file_errors_for_texts({
            "Keyboard/KeyboardViewController.swift": "final class KeyboardViewController {\n    private var pendingText = \"\"\n}\n",
            "Keyboard/KeyboardViewController+X.swift": "extension KeyboardViewController {\n    func f() { let pendingText = 1; _ = pendingText }\n}\n",
        })
        self.assertEqual([], errs)

    # --- 棘轮 ---
    def test_controller_and_test_budgets_are_configured(self):
        allowlist = ci_guardrails.load_allowlist()
        self.assertIn("max_keyboard_controller_total_lines", allowlist)
        errors, _ = ci_guardrails.keyboard_controller_budget(allowlist)
        self.assertEqual([], errors)
        errors, _ = ci_guardrails.keyboard_controller_budget({"max_keyboard_controller_total_lines": 10})
        self.assertEqual(1, len(errors))
        errors, _ = ci_guardrails.test_file_limit_errors({"default_max_test_swift_lines": 10, "max_test_swift_lines": {}})
        self.assertTrue(errors)

if __name__ == "__main__":
    unittest.main()
