import XCTest

final class PrivacyGateTests: XCTestCase {
    private var permissive: PrivacyContext {
        PrivacyContext(
            isFullAccess: true,
            isIncognito: false,
            isSecureField: false,
            isTypingStatsEnabled: true,
            isCloudSyncEnabled: true,
            isAIConfigured: true
        )
    }

    override func tearDown() {
        PrivacyGate.clearAudit()
        super.tearDown()
    }

    func testDefaultContextDeniesActionsRequiringKeyboardAccess() {
        let context = PrivacyContext()
        for action in PrivacyAction.allCases where action != .readClipboardHistory {
            XCTAssertFalse(PrivacyGate.allows(action, in: context), "\(action) must be denied by default")
        }
        XCTAssertEqual(PrivacyGate.evaluate(.readClipboardHistory, in: context), .allowed)
    }

    func testPermissiveContextAllowsEveryAction() {
        for action in PrivacyAction.allCases {
            XCTAssertEqual(PrivacyGate.evaluate(action, in: permissive), .allowed, "\(action) should be allowed")
        }
    }

    func testSecureFieldDeniesEverythingIncludingAI() {
        var context = permissive
        context.isSecureField = true
        for action in PrivacyAction.allCases {
            XCTAssertEqual(PrivacyGate.evaluate(action, in: context), .denied(.secureField))
        }
    }

    func testIncognitoBlocksLocalPersistenceButAllowsUserInitiatedAI() {
        var context = permissive
        context.isIncognito = true
        XCTAssertEqual(PrivacyGate.evaluate(.learnWord, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingStats, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingHabit, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.recordRecentEmoji, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.persistDraft, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.readClipboard, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.readClipboardHistory, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.writeClipboard, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.recordClipboardHistory, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.recordAIHistory, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.recordAIUsage, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.syncToCloud, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.callAI, in: context), .allowed)
    }

    func testNoFullAccessBlocksKeyboardOnlyActionsButNotAppAI() {
        var context = permissive
        context.isFullAccess = false
        XCTAssertEqual(PrivacyGate.evaluate(.learnWord, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingStats, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingHabit, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.recordRecentEmoji, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.persistDraft, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.readClipboard, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.readClipboardHistory, in: context), .allowed)
        XCTAssertEqual(PrivacyGate.evaluate(.writeClipboard, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.recordClipboardHistory, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.syncToCloud, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.callAI, in: context), .allowed)
        XCTAssertEqual(PrivacyGate.evaluate(.recordAIHistory, in: context), .allowed)
        XCTAssertEqual(PrivacyGate.evaluate(.recordAIUsage, in: context), .allowed)
    }

    func testStatisticsToggleOnlyAffectsStatistics() {
        var context = permissive
        context.isTypingStatsEnabled = false
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingStats, in: context), .denied(.statisticsDisabled))
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingHabit, in: context), .denied(.statisticsDisabled))
        XCTAssertEqual(PrivacyGate.evaluate(.learnWord, in: context), .allowed)
        XCTAssertEqual(PrivacyGate.evaluate(.persistDraft, in: context), .allowed)
    }

    func testCloudSyncToggleOnlyAffectsSync() {
        var context = permissive
        context.isCloudSyncEnabled = false
        XCTAssertEqual(PrivacyGate.evaluate(.syncToCloud, in: context), .denied(.cloudSyncDisabled))
        XCTAssertEqual(PrivacyGate.evaluate(.callAI, in: context), .allowed)
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingStats, in: context), .allowed)
    }

    func testAIConfigurationGatesOnlyAIActions() {
        var context = permissive
        context.isAIConfigured = false
        XCTAssertEqual(PrivacyGate.evaluate(.callAI, in: context), .denied(.aiNotConfigured))
        XCTAssertEqual(PrivacyGate.evaluate(.recordAIHistory, in: context), .denied(.aiNotConfigured))
        XCTAssertEqual(PrivacyGate.evaluate(.recordAIUsage, in: context), .denied(.aiNotConfigured))
        XCTAssertEqual(PrivacyGate.evaluate(.learnWord, in: context), .allowed)
        XCTAssertEqual(PrivacyGate.evaluate(.syncToCloud, in: context), .allowed)
    }

    func testEnforceRecordsAuditRingBufferWithCap() {
        PrivacyGate.clearAudit()
        XCTAssertTrue(PrivacyGate.enforce(.callAI, in: permissive))
        XCTAssertTrue(PrivacyGate.recentDenials().isEmpty)

        var incognito = permissive
        incognito.isIncognito = true
        for index in 0..<520 {
            let action: PrivacyAction = index % 2 == 0 ? .persistDraft : .recordAIUsage
            XCTAssertFalse(PrivacyGate.enforce(action, in: incognito))
        }
        let recent = PrivacyGate.recentDenials(limit: 600)
        XCTAssertEqual(recent.count, PrivacyGate.maxAuditEntries)
        XCTAssertEqual(recent.first?.action, .recordAIUsage)
        XCTAssertEqual(recent.first?.reason, .incognito)

        PrivacyGate.clearAudit()
        XCTAssertTrue(PrivacyGate.recentDenials().isEmpty)
    }

    func testDenialMessagesAreUserFacingAndShort() {
        let reasons: [PrivacyDenialReason] = [.secureField, .incognito, .noFullAccess, .statisticsDisabled, .aiNotConfigured, .cloudSyncDisabled]
        for reason in reasons {
            let message = PrivacyGate.message(for: reason)
            XCTAssertFalse(message.isEmpty)
            XCTAssertLessThan(message.count, 80)
        }
    }
}
