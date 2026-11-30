# Adaptive Typing Implementation Plan

**Goal:** Make automatic adaptation useful for key geometry, personal vocabulary and punctuation.

**Architecture:** Extend the settings whitelist and decision history. Keep punctuation local. Apply background geometry changes between keyboard appearances, merging against current settings. Learn vocabulary from real selections rather than repeated analysis.

**Constraints:** iOS 16; one app and one keyboard extension; preserve existing work; no new packages; no network in key handling; no learning in secure or incognito input; preserve the saved autopilot mode; manual reversions suspend automatic changes for that setting.

## Deliverables

- [x] Implement punctuation context rules and add XCTest cases for English mode, Chinese sentence endings, decimals, URLs, email, explicit symbols and double-space consistency. XCTest execution remains pending.
- [x] Add bounded key height/spacing, typed autopilot values, sample thresholds and cooldown. Connect both canvases and defer background changes to the next keyboard appearance without replacing newer manual settings.
- [x] Observe one geometry trial at a time. Use post-adjustment SQLite event IDs for exact new sample counts; propose restoration and pause on a worse backspace proxy. Do not grow dimensions while a trial is unresolved.
- [x] Collect touch calibration only for completed plain letter taps when learning is allowed; exclude gestures, separate changed geometry and refresh persisted progress across processes.
- [x] Add single-character learning, idempotent analysis, explicit pronunciation management and correction undo. Transfer validated pinned pronunciations for isolated sideload installations without fabricating usage counts.
- [x] Add native controls for dimensions, learning progress, manual locks, rollback and punctuation examples.
- [x] Run Windows-compatible Swift integrity checks, Python engine regressions, IPA verifier unit tests, server self-test and diff checks. See `docs/ADAPTIVE_TYPING_VALIDATION.md`.
- [ ] Compile both application targets and execute all XCTest cases on macOS/Xcode.
- [ ] Verify keyboard geometry, punctuation, privacy and isolated-sandbox handoff on iOS, including VoiceOver and both appearances.

## Verification scope

The implementation is present, but it is not a verified iOS release. Python engine tests exercise the prototype, not the modified Swift keyboard. Static integrity checks are not compilation. No measured typing-accuracy improvement, latency result or accessibility score is claimed.

## Follow-on work

Long-text editing, unified search, structured templates, project materials, AI review, translation terminology, relay and migration remain follow-on work, not completed by this change.
