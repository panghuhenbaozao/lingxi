"""Regression checks for live-translation task invalidation boundaries."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
CONTROLLER_SOURCE = ROOT / "Keyboard/KeyboardViewController.swift"
TRANSLATION_SOURCE = ROOT / "Keyboard/KeyboardViewController+CommitAndTranslate.swift"


class TranslationRunLifecycleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.controller_source = CONTROLLER_SOURCE.read_text(encoding="utf-8")
        cls.translation_source = TRANSLATION_SOURCE.read_text(encoding="utf-8")

    def test_keyboard_disappearance_uses_the_shared_translation_invalidator(self):
        disappear = self.controller_source.split(
            "override func viewWillDisappear(_ animated: Bool)", 1
        )[1].split("\n    override func", 1)[0]

        self.assertIn("cancelLiveTranslation()", disappear)
        self.assertNotIn("translateTask?.cancel()", disappear)

    def test_stream_success_and_error_callbacks_all_reject_superseded_runs(self):
        trigger = self.translation_source.split(
            "func triggerTranslation(immediately: Bool)", 1
        )[1].split("private func storeTranslateCache", 1)[0]
        callbacks = trigger.split("await MainActor.run")

        self.assertEqual(len(callbacks) - 1, 3, "chunk, success, and error each publish on MainActor")
        for index, callback in enumerate(callbacks[1:], start=1):
            with self.subTest(callback=index):
                self.assertIn("translateRunGate.accepts(expectedRunID)", callback)

    def test_each_translation_request_gets_a_new_gate_run_id(self):
        trigger = self.translation_source.split(
            "func triggerTranslation(immediately: Bool)", 1
        )[1].split("private func storeTranslateCache", 1)[0]

        self.assertIn("let expectedRunID = translateRunGate.begin()", trigger)
