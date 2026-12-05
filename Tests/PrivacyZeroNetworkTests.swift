import Foundation
import XCTest

private final class ZeroNetworkSpyURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var requests: [URLRequest] = []

    static func reset() {
        lock.lock()
        requests.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    static var capturedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return requests.count
    }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.lock()
        requests.append(request)
        lock.unlock()
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}

final class PrivacyZeroNetworkTests: XCTestCase {
    func testIncognitoAndOfflinePathsEmitZeroNetworkRequestsAndEnforcePrivacyGate() async throws {
        ZeroNetworkSpyURLProtocol.reset()
        NetworkAuditTracker.reset()
        PrivacyGate.clearAudit()

        let previousSettings = LingxiSettings.load()
        var incognitoSettings = previousSettings
        incognitoSettings.incognitoModeEnabled = true
        incognitoSettings.typingStatsEnabled = true
        XCTAssertTrue(incognitoSettings.save())
        defer {
            _ = previousSettings.save()
            ZeroNetworkSpyURLProtocol.reset()
            NetworkAuditTracker.reset()
            PrivacyGate.clearAudit()
        }

        XCTAssertFalse(
            DraftRecoveryStore.shouldCapture(
                "这是一段用于验证无痕模式下绝不落盘也绝不出网的长测试文本",
                isSecureField: false,
                isIncognito: true,
                enabled: true
            )
        )
        XCTAssertNil(ClipboardStore.record("无痕模式测试剪贴板内容"))
        XCTAssertFalse(TypingStatsRecordingContext(settings: incognitoSettings, isSecureField: false).allowsRecording)

        let noFullAccessCtx = PrivacyContext(isFullAccess: false, isIncognito: false, isSecureField: false, isTypingStatsEnabled: true, isCloudSyncEnabled: true, isAIConfigured: true)
        XCTAssertFalse(PrivacyGate.allows(.syncToCloud, in: noFullAccessCtx))
        XCTAssertFalse(PrivacyGate.allows(.recordTypingStats, in: noFullAccessCtx))
        XCTAssertFalse(PrivacyGate.allows(.learnWord, in: noFullAccessCtx))

        // Offline query pipeline must emit zero network calls.
        let lexiconURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("privacy-zero-net-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: lexiconURL) }
        if let dbURL = TestDBHelper.findTestDBURL() {
            let engine = PinyinEngine(databaseURL: dbURL, userLexicon: UserLexicon(databaseURL: lexiconURL))
            let service = CandidateService(engine: engine)
            let req = CandidateRequest(raw: "nihao", scheme: .quanpin, isT9: false, settings: incognitoSettings, limit: 8)
            _ = await service.compute(req)
        }

        XCTAssertEqual(ZeroNetworkSpyURLProtocol.capturedCount, 0)
        XCTAssertEqual(NetworkAuditTracker.snapshot().totalExternalCount, 0)
        XCTAssertFalse(PrivacyGate.recentDenials(limit: 10).isEmpty)
    }

    func testURLProtocolSpyAndNetworkAuditTrackerDistinguishExternalVsLocalTraffic() async throws {
        ZeroNetworkSpyURLProtocol.reset()
        NetworkAuditTracker.reset()
        defer {
            ZeroNetworkSpyURLProtocol.reset()
            NetworkAuditTracker.reset()
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ZeroNetworkSpyURLProtocol.self]
        let spySession = URLSession(configuration: cfg)
        defer { spySession.invalidateAndCancel() }

        let url = try XCTUnwrap(URL(string: "https://example.invalid/ping"))
        _ = try? await spySession.data(for: URLRequest(url: url))
        XCTAssertEqual(ZeroNetworkSpyURLProtocol.capturedCount, 1)

        NetworkAuditTracker.record(.ai)
        NetworkAuditTracker.record(.voiceLocal)
        let snap = NetworkAuditTracker.snapshot()
        XCTAssertEqual(snap.totalExternalCount, 1, "Local loopback calls must not increment external counter")
        XCTAssertEqual(snap.count(for: .ai), 1)
        XCTAssertEqual(snap.count(for: .voiceLocal), 1)
    }

    func testCognitiveMemoryDBBlocksWritesWhenIncognitoEnabled() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cog-privacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = AICognitiveMemoryDB(url: dir.appendingPathComponent("cognitive.sqlite"))
        db.recordTypingObservation(TypingObservationSample(charsCommitted: 42, wordsCommitted: 12), isIncognito: true)
        db.recordVocabLearning(word: "无痕测试词", pinyin: "wu'hen'ce'shi'ci", isIncognito: true)
        db.recordAIInteraction(featureTag: "polish", scene: "chat", outcome: "accepted", isIncognito: true)
        db.upsertMemory(CognitiveMemoryFact(category: "style", memoryKey: "k_incognito", content: "不应写入"), isIncognito: true)
        db.upsertVaultNote(ObsidianVaultNote(title: "无痕笔记", summary: "不应写入", bodyMarkdown: "内容"), isIncognito: true)
        db.appendEvolutionLog(action: "create", noteTitle: "无痕笔记", detail: "不应写入", isIncognito: true)

        let blockedStats = db.loadStats()
        XCTAssertEqual(blockedStats.totalTypingEvents, 0)
        XCTAssertEqual(blockedStats.totalMemories, 0)
        XCTAssertEqual(blockedStats.totalVocabEntries, 0)
        XCTAssertEqual(blockedStats.totalVaultNotes, 0)

        db.recordTypingObservation(TypingObservationSample(charsCommitted: 18, wordsCommitted: 5), isIncognito: false)
        db.recordVocabLearning(word: "正常词条", pinyin: "zheng'chang'ci'tiao", isIncognito: false)
        db.upsertMemory(CognitiveMemoryFact(category: "style", memoryKey: "k_normal", content: "正常记忆"), isIncognito: false)
        db.upsertVaultNote(ObsidianVaultNote(title: "正常笔记", summary: "摘要", bodyMarkdown: "正文"), isIncognito: false)

        let persistedStats = db.loadStats()
        XCTAssertGreaterThan(persistedStats.totalTypingEvents, 0)
        XCTAssertGreaterThan(persistedStats.totalMemories, 0)
        XCTAssertGreaterThan(persistedStats.totalVocabEntries, 0)
        XCTAssertGreaterThan(persistedStats.totalVaultNotes, 0)
    }

    func testGeoLocationContextClearResetsCacheSafely() {
        let initial = GeoLocationContext.load(force: true)
        defer { _ = initial.save() }

        var sample = GeoLocationContext()
        sample.city = "上海市"
        sample.district = "徐汇区"
        sample.pois = [GeoPOIEntry(word: "漕河泾", pinyin: "cao'he'jing", abbr: "chj", t9Abbr: "245", category: "地标", boostScore: 120)]
        XCTAssertTrue(sample.save())
        XCTAssertEqual(GeoLocationContext.load().city, "上海市")

        DispatchQueue.concurrentPerform(iterations: 24) { idx in
            if idx % 3 == 0 {
                GeoLocationContext.clear()
            } else {
                _ = GeoLocationContext.load()
            }
        }
        GeoLocationContext.clear()
        XCTAssertFalse(GeoLocationContext.load().isPopulated)
    }

    func testAIConfigLoadCacheInvalidatesOnSave() {
        let original = AIConfig.load(force: true)
        defer {
            _ = original.save()
            AIConfig.invalidateCache()
        }

        var first = original
        first.aiTriggerPrefix = "@wave5_one"
        XCTAssertTrue(first.save())
        XCTAssertEqual(AIConfig.load().aiTriggerPrefix, "@wave5_one")
        XCTAssertEqual(AIConfig.load().aiTriggerPrefix, "@wave5_one")

        var second = first
        second.aiTriggerPrefix = "@wave5_two"
        XCTAssertTrue(second.save())
        XCTAssertEqual(AIConfig.load().aiTriggerPrefix, "@wave5_two")
    }

    func testPinyinToneClassifierConcurrentSafety() {
        XCTAssertEqual(PinyinToneClassifier.detectToneFromMarkedPinyin("mā"), 1)
        XCTAssertEqual(PinyinToneClassifier.detectToneFromMarkedPinyin("má"), 2)
        XCTAssertEqual(PinyinToneClassifier.detectToneFromMarkedPinyin("mǎ"), 3)
        XCTAssertEqual(PinyinToneClassifier.detectToneFromMarkedPinyin("mà"), 4)
        XCTAssertEqual(PinyinToneClassifier.detectToneFromMarkedPinyin("ma"), 0)

        let chars = ["好", "中", "国", "人", "学", "工", "言", "语"]
        DispatchQueue.concurrentPerform(iterations: 40) { idx in
            _ = PinyinToneClassifier.tone(for: chars[idx % chars.count])
        }
    }
}
