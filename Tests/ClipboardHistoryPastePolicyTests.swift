import XCTest

final class ClipboardHistoryPastePolicyTests: XCTestCase {
    override func tearDown() {
        PrivacyGate.clearAudit()
        super.tearDown()
    }

    func testNoFullAccessUsesLocalHistoryWithoutReadingSystemClipboard() {
        var systemReads = 0
        let result = ClipboardHistoryPastePolicy.text(
            context: PrivacyContext(isFullAccess: false),
            systemText: { systemReads += 1; return "system text" },
            historyText: { "  saved phrase  " }
        )
        XCTAssertEqual(result, "saved phrase")
        XCTAssertEqual(systemReads, 0)
    }

    func testSecureAndIncognitoContextsDoNotReadEitherSource() {
        let contexts = [
            PrivacyContext(isFullAccess: true, isSecureField: true),
            PrivacyContext(isFullAccess: true, isIncognito: true),
            PrivacyContext(isFullAccess: false, isIncognito: true)
        ]
        for context in contexts {
            var reads = 0
            let result = ClipboardHistoryPastePolicy.text(
                context: context,
                systemText: { reads += 1; return "system text" },
                historyText: { reads += 1; return "saved phrase" }
            )
            XCTAssertNil(result)
            XCTAssertEqual(reads, 0)
        }
    }

    func testSystemTextTakesPriorityWithoutLoadingHistory() {
        var historyReads = 0
        let result = ClipboardHistoryPastePolicy.text(
            context: PrivacyContext(isFullAccess: true),
            systemText: { "current clipboard" },
            historyText: { historyReads += 1; return "old text" }
        )
        XCTAssertEqual(result, "current clipboard")
        XCTAssertEqual(historyReads, 0)
    }

    func testMissingSystemTextFallsBackToHistory() {
        XCTAssertEqual(ClipboardHistoryPastePolicy.text(
            context: PrivacyContext(isFullAccess: true),
            systemText: { nil },
            historyText: { "saved phrase" }
        ), "saved phrase")
    }

    func testSameReaderStopsReadingAfterContextBecomesPrivate() {
        var context = PrivacyContext(isFullAccess: true)
        var historyReads = 0
        let read = {
            ClipboardHistoryPastePolicy.text(
                context: context,
                systemText: { nil },
                historyText: { historyReads += 1; return "saved phrase" }
            )
        }
        XCTAssertEqual(read(), "saved phrase")
        context.isIncognito = true
        XCTAssertNil(read())
        context.isIncognito = false
        context.isSecureField = true
        XCTAssertNil(read())
        XCTAssertEqual(historyReads, 1)
    }

    func testSecureFieldAuditTakesPriorityOverIncognito() {
        XCTAssertNil(ClipboardHistoryPastePolicy.text(
            context: PrivacyContext(isFullAccess: true, isIncognito: true, isSecureField: true),
            systemText: { XCTFail("system clipboard must not be read"); return nil },
            historyText: { XCTFail("history must not be read"); return nil }
        ))
        XCTAssertEqual(PrivacyGate.recentDenials().first?.reason, .secureField)
    }

    func testClipboardDraftIsDiscardedWhenPrivacyChanges() {
        for context in [PrivacyContext(isIncognito: true), PrivacyContext(isSecureField: true)] {
            var draft = ClipboardAwareDraft()
            draft.set("saved phrase", fromClipboard: true)
            XCTAssertTrue(draft.discardClipboardText(in: context))
            XCTAssertEqual(draft.text, "")
            XCTAssertFalse(draft.discardClipboardText(in: context))
        }
    }

    func testEditingPastedTextKeepsClipboardOriginUntilCleared() {
        var draft = ClipboardAwareDraft()
        draft.set("saved phrase", fromClipboard: true)
        draft.update("saved phrase plus my question")
        XCTAssertTrue(draft.discardClipboardText(in: PrivacyContext(isIncognito: true)))
        XCTAssertEqual(draft.text, "")
    }

    func testDraftTransferKeepsClipboardOrigin() {
        var dock = ClipboardAwareDraft()
        dock.set("saved phrase", fromClipboard: true)
        dock.update("saved phrase with edits")
        var panel = ClipboardAwareDraft()
        panel.set(dock.text, fromClipboard: dock.containsClipboardText)
        XCTAssertTrue(panel.discardClipboardText(in: PrivacyContext(isSecureField: true)))
        XCTAssertEqual(panel.text, "")
    }

    func testClearingPastedTextAllowsPrivateUserInput() {
        var draft = ClipboardAwareDraft()
        draft.set("saved phrase", fromClipboard: true)
        draft.update("")
        draft.update("my own question")
        XCTAssertFalse(draft.containsClipboardText)
        XCTAssertFalse(draft.discardClipboardText(in: PrivacyContext(isIncognito: true)))
        XCTAssertEqual(draft.text, "my own question")
    }

    func testReplacingWithUserDraftSurvivesIncognitoChange() {
        var draft = ClipboardAwareDraft()
        draft.set("saved phrase", fromClipboard: true)
        draft.set("my own question")
        XCTAssertFalse(draft.discardClipboardText(in: PrivacyContext(isIncognito: true)))
        XCTAssertEqual(draft.text, "my own question")
    }

    func testOrdinaryContextKeepsClipboardDraftWithoutFullAccess() {
        var draft = ClipboardAwareDraft()
        draft.set("saved phrase", fromClipboard: true)
        XCTAssertFalse(draft.discardClipboardText(in: PrivacyContext()))
        XCTAssertEqual(draft.text, "saved phrase")
    }

    func testHistoryRejectsEmptyMissingAndSensitiveEntries() {
        let values: [String?] = [nil, " \n ", "4111111111111111", "-----BEGIN PRIVATE KEY-----\nsecret\n-----END PRIVATE KEY-----"]
        for value in values {
            XCTAssertNil(ClipboardHistoryPastePolicy.text(
                context: PrivacyContext(isFullAccess: false),
                systemText: { nil },
                historyText: { value }
            ))
        }
    }
}
