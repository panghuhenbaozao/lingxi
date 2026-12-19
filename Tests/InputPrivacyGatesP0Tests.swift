import Foundation
import XCTest

/// 输入侧隐私门控的纯策略回归（不依赖 UIKit 宿主）。
final class InputPrivacyGatePolicyTests: XCTestCase {
    private func context(
        fullAccess: Bool = true,
        incognito: Bool = false,
        secure: Bool = false,
        stats: Bool = true
    ) -> PrivacyContext {
        PrivacyContext(
            isFullAccess: fullAccess,
            isIncognito: incognito,
            isSecureField: secure,
            isTypingStatsEnabled: stats,
            isCloudSyncEnabled: true,
            isAIConfigured: true
        )
    }

    func testTypingStatsOffDeniesRecordTypingHabitAfterSecureAndIncognitoChecks() {
        var ctx = context(stats: false)
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingHabit, in: ctx), .denied(.statisticsDisabled))
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingHabit, in: context(stats: true)), .allowed)

        ctx.isSecureField = true
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingHabit, in: ctx), .denied(.secureField))

        ctx.isSecureField = false
        ctx.isIncognito = true
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingHabit, in: ctx), .denied(.incognito))

        ctx.isIncognito = false
        ctx.isFullAccess = false
        XCTAssertEqual(PrivacyGate.evaluate(.recordTypingHabit, in: ctx), .denied(.noFullAccess))
    }

    func testSecureAndIncognitoBlockTranslationBuffersAndHistory() {
        XCTAssertTrue(PrivacyGate.allowsEphemeralTextBuffer(isSecureField: false, isIncognito: false))
        XCTAssertFalse(PrivacyGate.allowsEphemeralTextBuffer(isSecureField: true, isIncognito: false))
        XCTAssertFalse(PrivacyGate.allowsEphemeralTextBuffer(isSecureField: false, isIncognito: true))
        XCTAssertFalse(PrivacyGate.allowsEphemeralTextBuffer(isSecureField: true, isIncognito: true))
    }

    func testHabitCountersAndLearningMutationsRequireConsent() {
        XCTAssertTrue(PrivacyGate.allowsTypingHabitTracking(
            isFullAccess: true, isIncognito: false, isSecureField: false,
            isTypingStatsEnabled: true, userLearningEnabled: true
        ))
        XCTAssertFalse(PrivacyGate.allowsTypingHabitTracking(
            isFullAccess: true, isIncognito: false, isSecureField: false,
            isTypingStatsEnabled: false, userLearningEnabled: true
        ))
        XCTAssertFalse(PrivacyGate.allowsTypingHabitTracking(
            isFullAccess: true, isIncognito: true, isSecureField: false,
            isTypingStatsEnabled: true, userLearningEnabled: true
        ))
        XCTAssertFalse(PrivacyGate.allowsTypingHabitTracking(
            isFullAccess: true, isIncognito: false, isSecureField: true,
            isTypingStatsEnabled: true, userLearningEnabled: true
        ))
        XCTAssertFalse(PrivacyGate.allowsTypingHabitTracking(
            isFullAccess: false, isIncognito: false, isSecureField: false,
            isTypingStatsEnabled: true, userLearningEnabled: true
        ))
        // 学习开关与独立打字统计解耦：关闭词库学习不关闭每日打字统计。
        XCTAssertTrue(PrivacyGate.allowsTypingHabitTracking(
            isFullAccess: true, isIncognito: false, isSecureField: false,
            isTypingStatsEnabled: true, userLearningEnabled: false
        ))

        XCTAssertTrue(PrivacyGate.allowsPersonalLearningMutation(
            isFullAccess: true, isIncognito: false, isSecureField: false, userLearningEnabled: true
        ))
        XCTAssertFalse(PrivacyGate.allowsPersonalLearningMutation(
            isFullAccess: true, isIncognito: true, isSecureField: false, userLearningEnabled: true
        ))
        XCTAssertFalse(PrivacyGate.allowsPersonalLearningMutation(
            isFullAccess: true, isIncognito: false, isSecureField: true, userLearningEnabled: true
        ))
        XCTAssertFalse(PrivacyGate.allowsPersonalLearningMutation(
            isFullAccess: true, isIncognito: false, isSecureField: false, userLearningEnabled: false
        ))
    }

    func testHabitBufferResetClearsCountersBeforeFlush() {
        var buffer = KeyboardSessionHabitBuffer()
        buffer.recordCommittedText("私密内容")
        buffer.vModeCount = 1
        buffer.emojiPickCount = 1
        buffer.undoLearnCount = 1
        XCTAssertNotNil(buffer.buildFlushPayloads(settings: LingxiSettings(), isSearchField: false))
        buffer.reset()
        XCTAssertEqual(buffer, KeyboardSessionHabitBuffer())
        XCTAssertNil(buffer.buildFlushPayloads(settings: LingxiSettings(), isSearchField: false))
    }
}

/// 使用隔离 App Group 目录验证真实存储层门控。
final class InputPrivacyPersistenceGateTests: PrivacyIsolatedTestCase {
    private let habitFiles = [
        "lingxi_habit_events_all.json",
        "lingxi_habit_events_pending.json",
        "lingxi_habit_profile.json"
    ]

    private func saveSettings(incognito: Bool, typingStats: Bool, userLearning: Bool = true) throws {
        var settings = LingxiSettings()
        settings.incognitoModeEnabled = incognito
        settings.typingStatsEnabled = typingStats
        settings.userLearningEnabled = userLearning
        guard settings.save(notify: false) else {
            throw NSError(domain: "InputPrivacyGatesP0Tests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法写入隔离测试设置"])
        }
        LingxiSettings.invalidateCache()
    }

    private func sampleEvent() -> TypingHabitEventPayload {
        TypingHabitEventPayload(
            startedAt: 1_760_000_000,
            durationSeconds: 15,
            committedChars: 24,
            committedWords: 6,
            deleteCount: 1,
            undoLearnCount: 0,
            schemeID: "quanpin",
            layoutID: "qwerty26",
            activeHour: 10,
            deviceID: "test-device"
        )
    }

    private func assertNoHabitFiles(file: StaticString = #filePath, line: UInt = #line) {
        for name in habitFiles {
            let url = AppGroup.fileURL(name)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                           "\(name) must not be written when habit recording is denied",
                           file: file, line: line)
        }
    }

    func testTypingStatsOffDeniesRecordTypingHabitAndWritesNoFiles() throws {
        try saveSettings(incognito: false, typingStats: false)
        PrivacyGate.clearAudit()

        _ = TypingHabitTracker.shared.recordTypingEvent(sampleEvent())

        assertNoHabitFiles()
        XCTAssertTrue(PrivacyGate.recentDenials().contains {
            $0.action == .recordTypingHabit && $0.reason == .statisticsDisabled
        })
    }

    func testTypingStatsOnStillRecordsEventsAndProfile() throws {
        try saveSettings(incognito: false, typingStats: true)
        PrivacyGate.clearAudit()

        let profile = TypingHabitTracker.shared.recordTypingEvent(sampleEvent())

        XCTAssertEqual(profile.totalChars, 24)
        XCTAssertTrue(FileManager.default.fileExists(atPath: AppGroup.fileURL("lingxi_habit_events_all.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: AppGroup.fileURL("lingxi_habit_profile.json").path))
        let events = AppGroup.readJSON([TypingHabitEventPayload].self, from: "lingxi_habit_events_all.json")
        XCTAssertEqual(events?.count, 1)
    }

    func testSecureFieldAndIncognitoDenyTypingHabitWithoutWriting() throws {
        try saveSettings(incognito: false, typingStats: true)
        PrivacyGate.clearAudit()

        _ = TypingHabitTracker.shared.recordTypingEvent(sampleEvent(), isSecureField: true)
        assertNoHabitFiles()
        XCTAssertTrue(PrivacyGate.recentDenials().contains {
            $0.action == .recordTypingHabit && $0.reason == .secureField
        })

        PrivacyGate.clearAudit()
        try saveSettings(incognito: true, typingStats: true)
        _ = TypingHabitTracker.shared.recordTypingEvent(sampleEvent())
        assertNoHabitFiles()
        XCTAssertTrue(PrivacyGate.recentDenials().contains {
            $0.action == .recordTypingHabit && $0.reason == .incognito
        })
    }

    func testAIRecentHistoryStoreRejectsSecureFieldAndIncognito() throws {
        try saveSettings(incognito: false, typingStats: true)
        PrivacyGate.clearAudit()
        let url = AppGroup.fileURL("lingxi_ai_recent_history.json")
        let normal = LingxiSettings.load()

        XCTAssertFalse(AIRecentHistoryStore.record(
            title: "密码",
            output: "不能保存的回答",
            prompt: "不能保存的问题",
            isSecureField: true,
            settings: normal
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(PrivacyGate.recentDenials().contains {
            $0.action == .recordAIHistory && $0.reason == .secureField
        })

        XCTAssertTrue(AIRecentHistoryStore.record(
            title: "正常",
            output: "可以保存的回答",
            prompt: "可以保存的问题",
            isSecureField: false,
            settings: normal
        ))
        XCTAssertEqual(AIRecentHistoryStore.load().first?.output, "可以保存的回答")

        let before = try Data(contentsOf: url)
        var incognito = normal
        incognito.incognitoModeEnabled = true
        XCTAssertFalse(AIRecentHistoryStore.record(
            title: "无痕",
            output: "不能保存的回答",
            prompt: "不能保存的问题",
            isSecureField: false,
            settings: incognito
        ))
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertTrue(PrivacyGate.recentDenials().contains {
            $0.action == .recordAIHistory && $0.reason == .incognito
        })
    }

    func testPersonalHabitPromptSuffixHonorsTypingStatsOptOutAndIncognito() throws {
        var profile = UserTypingHabitProfile()
        profile.totalWords = 10
        profile.habitTags = ["全拼流式输入"]
        TypingHabitTracker.shared.saveServerProfile(profile)

        try saveSettings(incognito: false, typingStats: true)
        XCTAssertTrue(TypingHabitTracker.shared.personalHabitSystemPromptSuffix().contains("全拼流式输入"))

        try saveSettings(incognito: false, typingStats: false)
        XCTAssertEqual(TypingHabitTracker.shared.personalHabitSystemPromptSuffix(), "")

        try saveSettings(incognito: true, typingStats: true)
        XCTAssertEqual(TypingHabitTracker.shared.personalHabitSystemPromptSuffix(), "")
    }
}
