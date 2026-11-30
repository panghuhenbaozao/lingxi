# Writing library implementation

User approved implementing the follow-on capabilities. Extend existing native workflows without changing tab indices or replacing the adaptive typing work.

## Scope and contracts

- A local library holds projects, source materials, durable writing drafts and directional translation terminology. It is separate from the short-lived keyboard recovery cache and secure vault.
- One search surface covers drafts, materials, terms, quick phrases, knowledge cards, templates and recent AI outputs. No secure vault or configuration tokens are indexed.
- Drafts autosave with optimistic revision checking. Review output is a proposal tied to the exact source revision; applying and undoing are explicit. Cancellation and late callbacks cannot write to a newer request.
- Project material is not global background memory. Only explicitly enabled material in the chosen project may be previewed and attached to a review. These requests disable automatic personal context injection.
- Translation glossary matches source text, target language and explicit project scope. Unrelated projects and disabled terms are excluded. Translation, back-translation and explanation have cancellable generation guards.
- Existing parameterized templates gain required-field validation, explicit clipboard capture and late-result protection, rather than a duplicate template catalog.
- Library export/import is versioned and bounded, previews additions/conflicts, keeps local conflicting records and checks the preview is still current. The encrypted backup includes the library. It is not silently added to cloud sync or keyboard handoff.
- Relay code validation and authenticated-decryption handling fail closed. Incoming relay content must not automatically replace the system clipboard.

## Work order

1. Add behavior tests for validation, scope filtering, review snapshots, search, merge conflicts and relay guards.
2. Implement shared local models/store and revision-safe mutations.
3. Build native library/search/editor screens, connect assistant and common tabs.
4. Connect glossary to translation and harden template/translation cancellation.
5. Extend backup and local migration, validate incoming relay payloads.
6. Run available static, engine, Python and server checks; inspect diffs. XCTest, Xcode compilation and visual/device checks require macOS and remain explicitly unverified here.

## UI

Use existing SwiftUI List/Form, semantic system colors and small native headings. No new theme or decoration. Destructive operations require confirmation. Empty/loading/failure/conflict states must have visible recovery actions.

The installed design-doctrine skill has no bundled rule references or runnable web gates. Apply the native repository patterns; do not claim visual/accessibility gate results.

## Implementation and validation status

Steps 1-5 are implemented in the working tree with native XCTest cases added. Available local checks in step 6 pass: Swift repository integrity, input-engine prototype regressions, Python unit tests and the backend self-test. Swift compilation, XCTest execution and native visual/device validation remain outstanding because this workspace has no Xcode or Swift compiler. The unavailable web gate is not counted as a pass.

Review also addressed durable proposal undo, same-revision backup conflicts, oversized diff allocation, legacy SQLite schema validation and in-place restore, explicit-context requests, cancellation and late-result guards, and misleading relay save/clipboard messaging. It was self-review, not independent approval. The implementation does not add cloud library synchronization or project rename/delete workflows.

See [WRITING_LIBRARY_VALIDATION.md](../../WRITING_LIBRARY_VALIDATION.md) for executed command results, actual scope, remaining limitations and the required macOS/device validation matrix. Native tests have not been run here; this status does not certify release readiness.
