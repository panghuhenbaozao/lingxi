import XCTest

final class ClipboardWriteCoordinatorTests: XCTestCase {
    func testDeniedCutPerformsNoClipboardOrDeletionSideEffects() {
        let context = PrivacyContext(isFullAccess: false, isIncognito: false, isSecureField: false)
        var events: [String] = []

        let decision = ClipboardWriteCoordinator.perform(
            isCut: true,
            context: context,
            writeClipboard: { events.append("write") },
            recordHistory: { events.append("history") },
            deleteSelection: { events.append("delete") }
        )

        XCTAssertEqual(decision, .denied(.noFullAccess))
        XCTAssertTrue(events.isEmpty)
    }

    func testAllowedCutWritesBeforeRecordingAndDeleting() {
        let context = PrivacyContext(isFullAccess: true, isIncognito: false, isSecureField: false)
        var events: [String] = []

        let decision = ClipboardWriteCoordinator.perform(
            isCut: true,
            context: context,
            writeClipboard: { events.append("write") },
            recordHistory: { events.append("history") },
            deleteSelection: { events.append("delete") }
        )

        XCTAssertEqual(decision, .allowed)
        XCTAssertEqual(events, ["write", "history", "delete"])
    }

    func testCopyNeverDeletesSelection() {
        let context = PrivacyContext(isFullAccess: true, isIncognito: false, isSecureField: false)
        var events: [String] = []

        _ = ClipboardWriteCoordinator.perform(
            isCut: false,
            context: context,
            writeClipboard: { events.append("write") },
            recordHistory: { events.append("history") },
            deleteSelection: { events.append("delete") }
        )

        XCTAssertEqual(events, ["write", "history"])
    }
}
