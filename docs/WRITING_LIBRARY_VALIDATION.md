# Writing library validation

## Delivered workflows

- Open the assistant's everyday task row for writing and project materials, or the search button in the common tab. The native library searches drafts, project materials, directional translation terms, quick phrases, knowledge cards, parameterized templates, recent AI results and saved clipboard records. It does not index the secure vault or configuration-transfer tokens.
- Create a project and associate a draft or material with it. Materials require both a saved per-record permission and an explicit attachment toggle in the editor. The preview shows the exact selected slices: at most four materials, each limited to its first 1600 characters. They are reference data, not global background memory.
- Drafts autosave after a short debounce and flush before closing or backgrounding. Disk failures preserve the in-memory text and offer copy-and-close. A revision and full-record comparison reject stale writes, including a same-revision backup restoration with different contents. Deleted drafts are not silently recreated.
- Offline lint and online correction, concise rewriting and structural editing produce proposals, never automatic replacement. Editing the source cancels a request; generation guards reject late results. Adoption retains up to five previous originals in the saved draft. Restoring an original is explicit and warns about overwriting subsequent edits.
- Local drafts support up to 40,000 characters. Online whole-draft review is limited to 8000 characters, with a request-local output budget increase. A result less than half the length of an original longer than 500 characters is rejected as potentially incomplete. This is only a heuristic, not proof of completeness or factual correctness; the user must inspect the diff before adoption. Provider token limits, failure and model omissions remain possible.
- The translation page previews matching glossary entries by original text, target language and explicit project. Project terms override same-source global entries; disabled or unrelated-project entries are excluded, ASCII word boundaries avoid substring matches, and at most 40 entries are attached. Review and translation disable automatic personal-context injection. The existing privacy shield still processes the user turn. Back-translation and explanations do not force glossary substitutions.
- Parameterized templates validate required fields, read the clipboard only on explicit capture, reject late cancelled output, and can save a generated result as a durable draft. Saving a keyboard skill preserves an existing same-title skill's identity; isolated sandboxes still require the existing configuration-transfer workflow.
- Library JSON export is explicitly plaintext. Import is bounded, validates schema and references, previews additions and conflicts, keeps same-ID local records, and checks the preview generation before writing. Newly imported materials lose their AI-attachment permission. Encrypted backups include the library; older backups without it remain usable.
- SQLite backups use the backup API rather than a checkpoint followed by an uncoordinated file read. Restore validates database integrity, required tables and lexicon columns before an in-place copy into the live connection. A protected multi-file journal supports rollback after a write failure and recovery on the next launch. Legacy lexicon snapshots can add the later nine-key column after restoring.
- Relay matching codes require six ASCII digits. Ingestion rejects undecryptable envelopes, sensitive content and embedded configuration tokens. Encryption failure cannot silently send plaintext. Incoming content is saved as a local clipboard record, never automatically placed in the system pasteboard. Manual re-receive can recreate a deleted record without moving the realtime cursor backwards; changed pairing codes and save failures do not report successful local storage.

## Scope boundaries

The library uses the repository's existing local data directory: an available App Group container or the application fallback sandbox. These workflows are App-side. They are not added to automatic cloud synchronization or keyboard configuration transfer. Project creation, filtering and associated records are present; project renaming/deletion and collaborative editing are not included. Existing cognitive-memory and secure-vault exclusions from encrypted backup are unchanged. Six-digit relay pairing remains the existing low-entropy scheme; these changes do not establish strong long-term end-to-end security.

The earlier adaptive keyboard sizing, rare-character pronunciation and contextual punctuation work is documented separately in [ADAPTIVE_TYPING_VALIDATION.md](ADAPTIVE_TYPING_VALIDATION.md). No new measured typing-accuracy or learning-effectiveness claims are made here.

## Executed checks

Executed again after the final source changes in the Windows workspace on 2026-11-30:

| Check | Actual result |
| --- | --- |
| `python Tools/verify_swift_integrity.py` | `OK Swift Static Integrity Audit Passed (139 files, 3 Xcode targets, 0 conflicts, 0 unresolved members)` |
| `python Tools/engine_prototype.py` | Core suite `92/92`; WowType regressions `66/66` |
| `python -m unittest discover -s Tests -p 'test_*.py'` | `Ran 7 tests`, `OK` |
| `python Server/lingxi_server.py --self-test` | `ALL PASSED (8/8 Architecture Sections + Admin Guard + L5 Backup Drill Verified)` |
| `git diff --check` | No whitespace errors; existing CRLF normalization warnings in two Swift files |
| `xcodebuild test ...` | Could not run: `xcodebuild` is not installed |
| `node scripts/accuracy_report.mjs` | Could not run: repository does not contain this web design gate (`MODULE_NOT_FOUND`) |

The static audit is not a Swift type-check or build. Python regressions do not execute the new Swift library, editor, SQLite restore or relay code. No Xcode, XCTest, simulator, visual, VoiceOver or physical-device pass is claimed. The added XCTest cases have not completed a runtime red/green cycle here. Review was a manual self-review; no independent reviewer was available. No remote CI, build, deployment or release was initiated.

## Added native regression cases, not executed here

`Tests/WritingLibraryTests.swift` covers schema and reference rejection, exact-source adoption guards, project-material consent, glossary scope and word boundaries, merge conflicts and permissions, stale draft and import generations, corrupted-file preservation, deleted-draft handling, token exclusion, required template fields, structured prompts, optional durable history, long-diff memory bounds and relay envelope validation. Clipboard classification cases cover embedded configuration and receipt tokens.

`Tests/BackupReliabilityTests.swift` covers multi-file rollback, interrupted recovery, traversal rejection, WAL-aware snapshots, live connections after restore, malformed snapshots with matching table names but missing columns, legacy lexicon schema migration and cognitive-memory snapshot roundtrips. The cognitive-memory snapshot API does not mean that database is included in user-facing encrypted backup.

## Required macOS and device validation

- Generate the Xcode project; build the app, keyboard extension and test target, then run the complete XCTest suite on an available iOS simulator. Resolve any compiler/type-checking failures before release.
- Exercise autosave, backgrounding, closing, empty/overlength titles and body text, low-storage errors, concurrent disk changes, deletion while an editor is open and restoration of a different draft with the same numeric revision. Confirm that copying unsaved text remains possible.
- Exercise online/offline proposals, source edits and stop during streaming, delayed completion after cancellation, provider errors and truncated output. Confirm no cancelled/failed partial output becomes an adoptable revision. Adopt, close/reopen, restore the original and inspect long diffs.
- Verify project isolation and both material consent controls. Inspect outgoing requests with test content to confirm the preview matches attached material and no unrelated personal context is injected. Verify the privacy shield with the actual configured providers, including custom terms and JSON escaping; source checks alone do not establish disclosure safety.
- Verify glossary direction, project overrides, disabled entries and word boundaries. Change input, language or project while translating; stop translation, back-translation and explanation. Confirm old results cannot overwrite new input or be mislabelled as a completed translation.
- Import valid, old, corrupted, oversized and future-version libraries; repeat an import and edit between preview and confirm. Export and restore a password-protected backup, inject a partial write failure and interrupt rollback, then relaunch. Verify the journal completes recovery without losing unrelated data and all live lexicon connections observe the restored contents.
- Test relay across actual peers: right/wrong keys, whitespace around envelopes, invalid codes, embedded transfer tokens, duplicate/out-of-order messages, pairing changes in flight and storage failure. Confirm system pasteboard contents remain unchanged until the user explicitly copies a record, and that re-receive restores a deleted local record.
- Check narrow/wide devices, large text, VoiceOver and light/dark appearance. Verify icon labels/help, native picker and sheet presentation, empty/error states and no disruptive layout jumps. Repeat relevant workflows with shared and isolated app/keyboard sandboxes.
