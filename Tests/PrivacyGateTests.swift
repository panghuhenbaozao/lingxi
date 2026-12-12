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

    func testDefaultContextDeniesEveryAction() {
        let context = PrivacyContext()
        for action in PrivacyAction.allCases where action != .localVoiceLoopback {
            XCTAssertFalse(PrivacyGate.allows(action, in: context), "\(action) must be denied by default")
        }
        // 本机回环（127.0.0.1）不离开设备、不属于外网出网，默认上下文下放行；
        // 它的边界是密码/安全输入框，见 testLoopbackAndRecentEmojiRules。
        XCTAssertTrue(PrivacyGate.allows(.localVoiceLoopback, in: context))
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
        XCTAssertEqual(PrivacyGate.evaluate(.persistDraft, in: context), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.readClipboard, in: context), .denied(.incognito))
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
        XCTAssertEqual(PrivacyGate.evaluate(.persistDraft, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.readClipboard, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.writeClipboard, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.recordClipboardHistory, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.syncToCloud, in: context), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.callAI, in: context), .allowed)
        XCTAssertEqual(PrivacyGate.evaluate(.recordAIHistory, in: context), .allowed)
        XCTAssertEqual(PrivacyGate.evaluate(.recordAIUsage, in: context), .allowed)
    }

    func testLoopbackAndRecentEmojiRules() {
        // 无痕：最近使用表情必须拒绝（属于从用户行为学习并落盘），本机回环放行（不离开设备）。
        var incognito = permissive
        incognito.isIncognito = true
        XCTAssertEqual(PrivacyGate.evaluate(.recordRecentEmoji, in: incognito), .denied(.incognito))
        XCTAssertEqual(PrivacyGate.evaluate(.localVoiceLoopback, in: incognito), .allowed)

        // 密码/安全输入框：两者都必须拒绝。
        var secure = permissive
        secure.isSecureField = true
        XCTAssertEqual(PrivacyGate.evaluate(.recordRecentEmoji, in: secure), .denied(.secureField))
        XCTAssertEqual(PrivacyGate.evaluate(.localVoiceLoopback, in: secure), .denied(.secureField))

        // 未开启完全访问：最近使用表情属于键盘侧落盘，必须拒绝；本机回环不受影响。
        var noFullAccess = permissive
        noFullAccess.isFullAccess = false
        XCTAssertEqual(PrivacyGate.evaluate(.recordRecentEmoji, in: noFullAccess), .denied(.noFullAccess))
        XCTAssertEqual(PrivacyGate.evaluate(.localVoiceLoopback, in: noFullAccess), .allowed)
    }

    func testStatisticsToggleOnlyAffectsStatistics() {
        var context = permissive
        context.isTypingStatsEnabled = false
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingStats, in: context), .denied(.statisticsDisabled))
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
