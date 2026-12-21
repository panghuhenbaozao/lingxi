"""Source-level regression checks for mode-dependent candidate queries."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
INPUT_SOURCE = ROOT / "Keyboard/KeyboardViewController+InputAndCandidates.swift"
CONTROLLER_SOURCE = ROOT / "Keyboard/KeyboardViewController.swift"


class CandidateQueryModeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.input_source = INPUT_SOURCE.read_text(encoding="utf-8")
        cls.controller_source = CONTROLLER_SOURCE.read_text(encoding="utf-8")

    def test_long_pinyin_async_request_uses_expanded_or_collapsed_budget(self):
        marker = "if !isVTool, CandidateQueryPolicy.shouldComputePinyinAsync("
        self.assertIn(marker, self.input_source, "long Pinyin async branch must go through shared policy")
        branch = self.input_source.split(marker, 1)[1].split("launchAsyncCandidates(", 1)[0]

        self.assertIn(
            "limit: CandidateQueryPolicy.limit(isExpanded: isCandidatesExpanded)",
            branch,
            "long Pinyin requests must honor the currently visible candidate mode",
        )

    def test_both_candidate_close_paths_use_the_same_mode_transition(self):
        close_callback = self.controller_source.split("v.onClose = ", 1)[1].split("return v", 1)[0]
        toggle_callback = self.controller_source.split(
            "toolbarView.onToggleExpandCandidates = ", 1
        )[1].split("toolbarView.onAction = ", 1)[0]

        self.assertIn("self.setCandidatesExpanded(false)", close_callback)
        self.assertIn("self.setCandidatesExpanded(!self.isCandidatesExpanded)", toggle_callback)

    def test_mode_transition_recomputes_active_composition(self):
        transition = self.controller_source.split(
            "func setCandidatesExpanded(_ expanded: Bool, requery: Bool)", 1
        )[1].split("\n    }", 1)[0]

        self.assertIn("if requery, CandidateQueryPolicy.shouldRecomputeAfterExpansionChange(", transition)
        self.assertIn("recomputeCandidates(preserveCandidatePriority: true)", transition)

    def test_collapse_trims_expanded_candidates_before_async_refresh(self):
        transition = self.controller_source.split(
            "func setCandidatesExpanded(_ expanded: Bool, requery: Bool)", 1
        )[1].split("\n    }", 1)[0]

        self.assertIn(
            "currentCandidates = Array(currentCandidates.prefix(CandidateQueryPolicy.collapsedLimit))",
            transition,
        )

    def test_reappearance_recomputes_composition_after_candidate_task_was_cancelled(self):
        appear = self.controller_source.split(
            "override func viewWillAppear(_ animated: Bool)", 1
        )[1].split("override func viewDidAppear", 1)[0]

        self.assertIn("if hasDisappearedOnce && activePanel == .letters && !rawComposing.isEmpty", appear)
        self.assertIn("recomputeCandidates(preserveCandidatePriority: true)", appear)

    def test_disappearance_invalidates_candidate_generation_and_preserves_priority(self):
        disappear = self.controller_source.split(
            "override func viewWillDisappear(_ animated: Bool)", 1
        )[1].split("override func viewDidDisappear", 1)[0]

        self.assertIn("invalidateCandidateComputation(preservingCandidatePriority: true)", disappear)

    def test_mode_change_does_not_recompute_during_syllable_edit(self):
        transition = self.controller_source.split(
            "func setCandidatesExpanded(_ expanded: Bool, requery: Bool)", 1
        )[1].split("private func wireCallbacks", 1)[0]

        self.assertIn("let isEditingSyllable = editingSyllableIndex != nil", transition)
        self.assertIn("isEditingSyllable: isEditingSyllable", transition)
        self.assertIn("if requery, CandidateQueryPolicy.shouldRecomputeAfterExpansionChange(", transition)

    def test_async_query_completion_checks_captured_expansion_mode(self):
        self.assertIn(
            "CandidateQueryPolicy.shouldPublishAsyncResult(",
            self.input_source,
            "shared async completion must be mode-scoped",
        )
        helper = self.input_source.split("private func launchAsyncCandidates(", 1)[1].split("\n    func recomputeCandidates(", 1)[0]
        self.assertIn("self.isUsingT9Layout == isT9", helper, "shared completion must validate T9/Pinyin mode")
        self.assertIn("self.lockedT9Syllables == lockedSnap", helper, "shared completion must validate locked T9 syllables")
        self.assertIn("self.rawComposing == rawSnap", helper, "shared completion must validate raw input")
        self.assertIn("launchAsyncCandidates(", self.input_source)
        self.assertGreaterEqual(
            self.input_source.count("isT9: true"),
            1,
            "T9 async branch must publish through the shared guarded helper",
        )
        self.assertIn("isT9: false", self.input_source, "Pinyin async branch must publish through the shared guarded helper")

    def test_syllable_edit_invalidates_pending_candidate_result(self):
        chrome = (ROOT / "Keyboard/KeyboardViewController+ChromeAndEditing.swift").read_text(encoding="utf-8")
        edit = chrome.split("func enterRetroactiveSyllableEdit(at idx: Int)", 1)[1].split("private var activeLayoutPackQuickTokens", 1)[0]

        invalidation = edit.index("invalidateCandidateComputation(")
        edit_transition = edit.index("editingSyllableIndex = idx")
        self.assertLess(invalidation, edit_transition)

    def test_panel_transition_uses_candidate_mode_invalidation(self):
        chrome = (ROOT / "Keyboard/KeyboardViewController+ChromeAndEditing.swift").read_text(encoding="utf-8")
        switch = chrome.split("func switchToPanel(", 1)[1].split("func updateVisiblePanel", 1)[0]

        self.assertIn("setCandidatesExpanded(false, requery: false)", switch)
        self.assertIn("recomputeCandidates(preserveCandidatePriority: true)", switch)
