"""Source-level regression checks for keyboard undo-boundary clearing.

The keyboard controller is not part of the LingxiTests target, so these
checks lock in the boundary clears that keep candidate-learning undo and the
input undo buffer from crossing host-field, language, and keyboard-visibility
boundaries.
"""

from __future__ import annotations

import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
CONTROLLER = ROOT / "Keyboard" / "KeyboardViewController.swift"
EVENT_DISPATCH = ROOT / "Keyboard" / "KeyboardViewController+EventDispatch.swift"
COMMANDS = ROOT / "Keyboard" / "KeyboardViewController+CommandsAndEditPad.swift"


def _between(source: str, start: str, end: str) -> str:
    if start not in source:
        raise AssertionError(f"marker not found: {start}")
    remainder = source.split(start, 1)[1]
    if end not in remainder:
        raise AssertionError(f"end marker not found after {start!r}: {end}")
    return remainder.split(end, 1)[0]


class KeyboardUndoBoundaryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.controller = CONTROLLER.read_text(encoding="utf-8")
        cls.event_dispatch = EVENT_DISPATCH.read_text(encoding="utf-8")
        cls.commands = COMMANDS.read_text(encoding="utf-8")

    def test_keyboard_disappearance_clears_selection_and_history_undo(self):
        disappear = _between(
            self.controller,
            "override func viewWillDisappear(_ animated: Bool) {",
            "\n    @discardableResult",
        )
        self.assertIn("lastSelectionUndo = nil", disappear)
        self.assertIn("clearUndoBuffer()", disappear)

    def test_host_field_change_clears_selection_undo_before_history_reset(self):
        block = _between(
            self.controller,
            "if hostFieldChanged || sinceInternalEdit >= InputStabilityGuard.internalEditEchoWindow {",
            "let hadUndo = undoHistory.current != nil",
        )
        self.assertIn("if hostFieldChanged {", block)
        self.assertIn("lastSelectionUndo = nil", block)

    def test_direct_language_toggle_clears_undo_before_switching_mode(self):
        body = _between(self.event_dispatch, "private func toggleChineseEnglish() {", "isEnglishMode.toggle()")
        self.assertIn("commitRawIfNeeded()", body)
        self.assertIn("lastSelectionUndo = nil", body)
        self.assertIn("clearUndoBuffer()", body)

    def test_swipe_language_toggle_clears_undo_before_switching_mode(self):
        body = _between(self.commands, "case .toggleLang:", "isEnglishMode.toggle()")
        self.assertIn("commitRawIfNeeded()", body)
        self.assertIn("lastSelectionUndo = nil", body)
        self.assertIn("clearUndoBuffer()", body)


if __name__ == "__main__":
    unittest.main()
