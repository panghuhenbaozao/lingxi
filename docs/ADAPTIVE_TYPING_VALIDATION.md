# Adaptive typing validation

## Implemented behavior

- The saved autopilot mode is preserved. Suggestion mode does not apply changes; full autopilot permits bounded local adjustments. Privacy settings and learning permission are not model-writable.
- QWERTY geometry proposals require at least 3 recorded batches, 200 characters in the habit profile and observation database, and 120 usable letter touches (at least 8 per included key). A backspace proxy of at least 15% and a mean per-key offset of at least 3 pt are additional conditions. These are design thresholds, not measured efficacy.
- Each round proposes one dimension: increase the height offset by at most 4 pt toward +8 pt, or reduce spacing by at most 0.05 toward 0.9. No more than one automatic sizing round per 24 hours. Nine-key layout supports manual sizing only. Candidate font size is manually adjustable, not inferred from touch data.
- A trial records the current geometry context and SQLite observation cursor. It waits for at least 200 new characters and the cooldown before review. A backspace-rate rise of at least the larger of 3 percentage points or 20% of the baseline proposes restoring the previous value and pausing that setting. Backspaces are only a proxy, not a wrong-key accuracy measurement.
- An unresolved trial blocks new geometry proposals. Changed geometry, manual pauses or missing observation history invalidate the old trial. Background changes are merged at the next keyboard appearance; stale results cannot replace newer manual settings. Decisions are logged after settings are successfully saved in the application and keyboard persistence paths.
- Incognito, secure fields, disabled personal learning and missing full access disable keyboard learning. Only completed ordinary letter taps contribute touch samples; flicks, long presses and glides do not. Real geometry changes reset the touch context.
- Single Han characters can be learned with their selected pronunciation. Immediate correction undoes the learning count. Repeated analysis does not increment vocabulary usage. Explicit pronunciation saves are pinned and idempotent; they do not increment typing usage. Note-title transliteration is not treated as confirmed pronunciation.
- Isolated-sandbox handoff includes up to 512 validated pinned pronunciations, merges without deleting existing keyboard entries and invalidates candidate caches after import. It does not provide automatic bidirectional learning-history synchronization. Shared-container touch progress refreshes from persisted data.
- Automatic punctuation considers English mode, the current clause, numeric separators and technical/URL/email contexts. Explicit long-press and symbol-panel choices are literal. Double-space completion shares the punctuation rules and is disabled for URL/email input.

## Executed checks

Executed in the Windows workspace during this implementation session:

| Command | Actual result |
| --- | --- |
| `python Tools/verify_swift_integrity.py` | `OK Swift Static Integrity Audit Passed (131 files, 3 Xcode targets, 0 conflicts, 0 unresolved members)` |
| `python Tools/engine_prototype.py` | Core suite `92/92`; WowType regressions `66/66` |
| `python -m unittest discover -s Tests -p 'test_*.py'` | `Ran 7 tests`, `OK` |
| `python Server/lingxi_server.py --self-test` | All passed: `8/8 Architecture Sections + Admin Guard + L5 Backup Drill Verified` |
| `git diff --check` | Exit 0; line-ending warnings for two existing Swift files, no whitespace errors |
| `node scripts/accuracy_report.mjs` | Unavailable: repository does not contain this web design gate (`MODULE_NOT_FOUND`). No UI quality score is inferred. |

The Swift integrity script is a static repository audit. It does not type-check Swift, compile SwiftUI/UIKit, run XCTest or exercise the system keyboard. The Python prototype regressions and packaging-tool tests do not execute the new Swift adaptation logic.

## Added iOS regression coverage, not executed here

`Tests/AdaptiveTypingTests.swift` covers punctuation modes and literal choices, legacy settings decoding, bounds, stale merges, model value types, privacy gates, evidence/cooldown conditions, trial observation and rollback, post-cursor sample counts, touch-context isolation and refresh, rare-character pronunciation lookup in both layouts, idempotent pronunciation transfer and vocabulary correction/forgetting. Related legacy expectations are updated in `Tests/LingxiTests.swift`.

No Swift compiler, Xcode, iOS simulator or physical iOS device is available in this environment. The existing macOS CI workflow includes an XCTest step, but it has not been triggered or observed for these uncommitted changes.

## Required release validation

- Generate the Xcode project and compile the app, keyboard extension and tests; run the complete XCTest suite.
- Verify narrow/wide devices, portrait/landscape, both layouts, number row, one-handed mode and elder-care toggling. Check actual hit areas and ensure no mid-keystroke automatic resizing.
- Verify English and Chinese sentences, a Chinese sentence ending after a number, decimals, URLs, email, double spaces and explicit `.` / Chinese-period selection in real host applications.
- Verify manual pause/resume, trial observation, rollback, stale suggestions, save failures and a manual edit while a model request is pending.
- Verify shared and isolated app/keyboard sandboxes: transfer a rare-character reading, reject an invalid reading, repeat import, obtain the matching receipt and confirm candidate lookup after reopening the keyboard.
- Check incognito, secure input, learning disabled, full-access removal, VoiceOver, large text and light/dark appearances on iOS. No visual or accessibility pass is claimed yet.

Long-text editing, unified search, project materials, advanced templates and translation terminology belong to the follow-on implementation documented in [WRITING_LIBRARY_VALIDATION.md](WRITING_LIBRARY_VALIDATION.md), not the adaptive-typing checks above.
