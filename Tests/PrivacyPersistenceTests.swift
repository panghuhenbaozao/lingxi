import Foundation
import XCTest

final class PrivacyPersistenceTests: PrivacyIsolatedTestCase {
    private func usageEntry(_ id: String) -> AIUsageLedgerEntry {
        AIUsageLedgerEntry(id: id, provider: "openAICompatible", model: "test-model", feature: "polish",
                           thinkingMode: "off", ttftMs: 1, totalMs: 2, inputChars: 10,
                           outputChars: 20, thoughtChars: 0, source: .app)
    }

    func testWorkbenchHistorySavesNormallyAndIncognitoDoesNotChangeExistingFiles() throws {
        let threadURL = AppGroup.fileURL("lingxi_ai_workbench_threads.json")
        let sessionURL = AppGroup.fileURL("lingxi_ai_workbench_turns.json")
        try setIncognito(true)
        let secretTurn = AIChatTurn(role: "user", content: "无痕测试正文")
        AIWorkbenchThreadsStore.save([AIWorkbenchThread(title: "无痕", turns: [secretTurn])])
        AIWorkbenchSessionStore.save([secretTurn])
        XCTAssertFalse(FileManager.default.fileExists(atPath: threadURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionURL.path))
        try setIncognito(false)
        let normalTurn = AIChatTurn(role: "user", content: "正常测试正文")
        AIWorkbenchThreadsStore.save([AIWorkbenchThread(title: "正常", turns: [normalTurn])])
        AIWorkbenchSessionStore.save([normalTurn])
        let normalThreads = try XCTUnwrap(AppGroup.readJSON([AIWorkbenchThread].self, from: "lingxi_ai_workbench_threads.json"))
        let normalTurns = try XCTUnwrap(AppGroup.readJSON([AIChatTurn].self, from: "lingxi_ai_workbench_turns.json"))
        XCTAssertEqual(normalThreads.first?.turns.first?.content, normalTurn.content)
        XCTAssertEqual(normalTurns.first?.content, normalTurn.content)
        let threadsBefore = try Data(contentsOf: threadURL)
        let turnsBefore = try Data(contentsOf: sessionURL)
        try setIncognito(true)
        AIWorkbenchThreadsStore.save([AIWorkbenchThread(title: "无痕", turns: [secretTurn])])
        AIWorkbenchSessionStore.save([secretTurn])
        XCTAssertEqual(try Data(contentsOf: threadURL), threadsBefore)
        XCTAssertEqual(try Data(contentsOf: sessionURL), turnsBefore)
        XCTAssertTrue(PrivacyGate.recentDenials().contains { $0.action == .recordAIHistory && $0.reason == .incognito })
    }

    func testExplicitThreadClearAndDeleteDoNotPersistIncognitoMemory() throws {
        try setIncognito(false)
        let first = AIWorkbenchThread(title: "first", turns: [AIChatTurn(role: "user", content: "stored-first")])
        let second = AIWorkbenchThread(title: "second", turns: [AIChatTurn(role: "user", content: "stored-second")])
        AIWorkbenchThreadsStore.save([first, second])
        try setIncognito(true)
        var inMemory = [first, second]
        inMemory[1].turns.append(AIChatTurn(role: "user", content: "incognito-secret"))
        AIWorkbenchThreadsStore.save(inMemory)
        XCTAssertTrue(AIWorkbenchThreadsStore.clearThread(id: first.id))
        var stored = AIWorkbenchThreadsStore.load()
        XCTAssertTrue(stored.first { $0.id == first.id }?.turns.isEmpty ?? false)
        XCTAssertEqual(stored.first { $0.id == second.id }?.turns.map(\.content), ["stored-second"])
        XCTAssertTrue(AIWorkbenchThreadsStore.deleteThread(id: first.id))
        stored = AIWorkbenchThreadsStore.load()
        XCTAssertFalse(stored.contains { $0.id == first.id })
        XCTAssertEqual(stored.first?.turns.map(\.content), ["stored-second"])
        XCTAssertTrue(AIWorkbenchThreadsStore.deleteThread(id: second.id))
        XCTAssertTrue(AIWorkbenchThreadsStore.load().isEmpty)
    }

    func testWorkbenchLegacyReadDoesNotMigrateToDiskInIncognito() throws {
        let legacy = [AIChatTurn(role: "user", content: "已有旧会话")]
        XCTAssertTrue(AppGroup.writeJSON(legacy, to: "lingxi_ai_workbench_turns.json"))
        let legacyURL = AppGroup.fileURL("lingxi_ai_workbench_turns.json")
        let before = try Data(contentsOf: legacyURL)
        let target = AppGroup.fileURL("lingxi_ai_workbench_threads.json")
        try setIncognito(true)
        XCTAssertEqual(AIWorkbenchThreadsStore.load().first?.turns.first?.content, "已有旧会话")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: legacyURL), before)
        try setIncognito(false)
        XCTAssertEqual(AIWorkbenchThreadsStore.load().first?.turns.first?.content, "已有旧会话")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    func testRecentHistoryStorageBlocksIncognitoAndAllowsNormalRecording() throws {
        let url = AppGroup.fileURL("lingxi_ai_recent_history.json")
        try setIncognito(true)
        AIRecentHistoryStore.record(title: "无痕", output: "不能保存的回答", prompt: "不能保存的问题")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try setIncognito(false)
        AIRecentHistoryStore.record(title: "正常", output: "可保存的回答", prompt: "可保存的问题")
        XCTAssertEqual(AIRecentHistoryStore.load().first?.output, "可保存的回答")
        let before = try Data(contentsOf: url)
        try setIncognito(true)
        AIRecentHistoryStore.record(title: "无痕", output: "不能保存的回答", prompt: "不能保存的问题")
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testUsageAppendAndMergeAreBlockedWithoutCreatingOrChangingFilesInIncognito() throws {
        let name = "privacy-usage-\(UUID().uuidString).json"
        let legacy = "privacy-legacy-\(UUID().uuidString).json"
        let url = AppGroup.fileURL(name)
        let entry = usageEntry("normal")
        let calendar = TypingStatsDayKey.calendar(.current)
        var incoming = AIUsageSnapshot()
        incoming.append(entry, calendar: calendar)
        try setIncognito(true)
        AIUsageLedgerStore.append(entry, fileName: name, legacyFileName: legacy)
        XCTAssertFalse(AIUsageLedgerStore.merge(incoming, fileName: name, legacyFileName: legacy))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try setIncognito(false)
        AIUsageLedgerStore.append(entry, fileName: name, legacyFileName: legacy)
        XCTAssertEqual(AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy).entries.map(\.id), ["normal"])
        incoming.append(usageEntry("imported"), calendar: calendar)
        XCTAssertTrue(AIUsageLedgerStore.merge(incoming, fileName: name, legacyFileName: legacy))
        XCTAssertEqual(AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy).entries.count, 2)
        let before = try Data(contentsOf: url)
        try setIncognito(true)
        AIUsageLedgerStore.append(usageEntry("incognito"), fileName: name, legacyFileName: legacy)
        XCTAssertFalse(AIUsageLedgerStore.merge(incoming, fileName: name, legacyFileName: legacy))
        XCTAssertEqual(try Data(contentsOf: url), before)
        // 显式删除是允许的用户动作，不能被新增记录门禁误伤。
        let cutoff = Date().addingTimeInterval(1)
        XCTAssertTrue(AIUsageLedgerStore.clear(at: cutoff, fileName: name, legacyFileName: legacy))
        let cleared = AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy)
        XCTAssertTrue(cleared.entries.isEmpty)
        XCTAssertTrue(cleared.daily.isEmpty)
        XCTAssertNotNil(cleared.clearedBefore)
    }

    func testUsageLegacyReadIsReadOnlyInIncognitoAndMigratesNormally() throws {
        let name = "privacy-migrated-\(UUID().uuidString).json"
        let legacy = "privacy-legacy-\(UUID().uuidString).json"
        let old = [usageEntry("legacy")]
        XCTAssertTrue(AppGroup.writeJSON(old, to: legacy))
        let oldURL = AppGroup.fileURL(legacy)
        let target = AppGroup.fileURL(name)
        let before = try Data(contentsOf: oldURL)
        try setIncognito(true)
        let loaded = AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy)
        XCTAssertEqual(loaded.entries.map(\.id), ["legacy"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: oldURL), before)
        try setIncognito(false)
        XCTAssertEqual(AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy).entries.map(\.id), ["legacy"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: oldURL), before)
    }

    func testExplicitUsageClearRemainsAvailableForLegacyFilesInIncognito() throws {
        let name = "privacy-clear-\(UUID().uuidString).json"
        let legacy = "privacy-legacy-\(UUID().uuidString).json"
        XCTAssertTrue(AppGroup.writeJSON([usageEntry("old")], to: legacy))
        try setIncognito(true)
        XCTAssertTrue(AIUsageLedgerStore.clear(at: Date().addingTimeInterval(1), fileName: name, legacyFileName: legacy))
        let cleared = AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy)
        XCTAssertTrue(cleared.entries.isEmpty)
        XCTAssertTrue(cleared.daily.isEmpty)
        XCTAssertNotNil(cleared.clearedBefore)
    }
}
