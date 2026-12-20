import Foundation
import XCTest

final class PrivacyZeroNetworkTests: PrivacyIsolatedTestCase {
    private func assertZeroNetwork(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 0, file: file, line: line)
        XCTAssertEqual(NetworkAuditTracker.snapshot().totalExternalCount, 0, file: file, line: line)
    }

    private func resetNetwork() {
        PrivacySpyURLProtocol.reset()
        NetworkAuditTracker.reset()
    }

    private func assertIncognitoDenied(_ operation: () async throws -> Void,
                                       file: StaticString = #filePath, line: UInt = #line) async {
        PrivacyGate.clearAudit()
        do {
            try await operation()
            XCTFail("无痕操作应在出网前被拒绝", file: file, line: line)
        } catch let error as CloudBackendError {
            if case .badRequest = error {} else {
                XCTFail("应收到隐私门禁 badRequest，实际为 \(error)", file: file, line: line)
            }
        } catch {
            XCTFail("非预期错误：\(error)", file: file, line: line)
        }
        assertZeroNetwork(file: file, line: line)
        XCTAssertTrue(PrivacyGate.recentDenials().contains {
            $0.action == .syncToCloud && $0.reason == .incognito
        }, file: file, line: line)
    }

    func testOfflineCandidatesEmitZeroAuditedRequestsWithWorkingDatabase() async throws {
        // 缺库会明确失败，不能跳过，也不影响独立的云门禁用例。
        let dbURL = try XCTUnwrap(TestDBHelper.findTestDBURL(), "缺少测试资源 pinyin.sqlite")
        try setIncognito(true)
        // 候选引擎没有网络会话参数：在整个计算窗口注册默认加载路径的拦截器。
        // 使用非注入 shared 会话作正向对照，而非只证明一个未被候选使用的私有会话。
        XCTAssertTrue(URLProtocol.registerClass(PrivacySpyURLProtocol.self))
        defer { URLProtocol.unregisterClass(PrivacySpyURLProtocol.self); resetNetwork() }
        resetNetwork()
        let controlURL = try XCTUnwrap(URL(string: "https://127.0.0.1:9/offline-spy-control"))
        _ = try? await URLSession.shared.data(for: URLRequest(url: controlURL))
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1, "默认加载路径必须真实命中全局注册的 spy")
        // URLProtocol 不覆盖原始套接字或显式覆盖 protocolClasses 的独立会话；
        // 此测试还验证已接入审计入口的计数，不能称为全进程网络监控。
        NetworkAuditTracker.record(.ai)
        XCTAssertEqual(NetworkAuditTracker.snapshot().totalExternalCount, 1)
        resetNetwork()
        let dataDirectory = AppGroup.dataDirectory
        let databaseDirectory = dataDirectory.appendingPathComponent("lexicon", isDirectory: true)
        try FileManager.default.createDirectory(at: databaseDirectory, withIntermediateDirectories: true)
        // 函数返回后 engine/service 释放，tearDown 才删除整个隔离目录（含 WAL/SHM）。
        let engine = PinyinEngine(databaseURL: dbURL,
                                  userLexicon: UserLexicon(databaseURL: databaseDirectory.appendingPathComponent("user.sqlite")))
        let service = CandidateService(engine: engine)
        let request = CandidateRequest(raw: "nihao", scheme: .quanpin, isT9: false,
                                       settings: LingxiSettings.load(), limit: 8)
        let response = await service.compute(request)
        XCTAssertNotNil(response)
        XCTAssertTrue(response?.candidates.contains { $0.word == "你好" } ?? false)
        // 计算后立即断言；此处之前没有 reset，不会抹掉候选阶段的审计证据。
        assertZeroNetwork()
    }

    func testIncognitoLocalRecordingGates() throws {
        try setIncognito(true)
        XCTAssertFalse(DraftRecoveryStore.shouldCapture(
            "这是一段用于验证无痕模式下绝不落盘也绝不出网的长测试文本",
            isSecureField: false, isIncognito: true, enabled: true))
        XCTAssertNil(ClipboardStore.record("无痕模式测试剪贴板内容"))
        XCTAssertFalse(TypingStatsRecordingContext(settings: LingxiSettings.load(), isSecureField: false).allowsRecording)
        let noAccess = PrivacyContext(isFullAccess: false, isTypingStatsEnabled: true,
                                      isCloudSyncEnabled: true, isAIConfigured: true)
        for action in [PrivacyAction.syncToCloud, .recordTypingStats, .learnWord] {
            XCTAssertFalse(PrivacyGate.allows(action, in: noAccess))
        }
        XCTAssertTrue(PrivacyGate.allows(.callAI, in: PrivacyContext(isIncognito: true, isAIConfigured: true)))
    }

    func testCloudProductionTransportPositiveControlAndIncognitoSyncEntrypoints() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetNetwork() }
        var configuration = CloudBackendConfig()
        configuration.serverBaseURL = "https://127.0.0.1:9"
        // 凭证只注入到此实例；不调用真实 CloudCredentialStore，因而无需破坏性清理/恢复。
        let client = CloudBackendClient(urlSession: session, configuration: configuration, apiKey: "privacy-test-key")
        try setIncognito(false)
        resetNetwork()
        do {
            _ = try await client.requestJSON(method: "GET", path: "/__privacy_control__",
                                             body: nil, requireAuth: false, allowRetryOn401: false)
            XCTFail("spy 拦截后必须失败")
        } catch {}
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1)
        XCTAssertEqual(NetworkAuditTracker.snapshot().count(for: .cloudSync), 1)
        // 真实底层 pull 的普通态正向对照，证明不会仅因鉴权失败而假通过。
        resetNetwork()
        do {
            _ = try await client.pull(namespace: .settings, since: 0)
            XCTFail("spy 拦截后必须失败")
        } catch {}
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1)
        XCTAssertEqual(NetworkAuditTracker.snapshot().count(for: .cloudSync), 1)
        let change = SyncChange(namespace: .settings, key: "control", ciphertext: Data(),
                                lamportTS: 1, deviceID: "test", tombstone: true)
        resetNetwork()
        do {
            _ = try await client.push([change])
            XCTFail("spy 拦截后必须失败")
        } catch {}
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1)
        XCTAssertEqual(NetworkAuditTracker.snapshot().count(for: .cloudSync), 1)
        try setIncognito(true)
        resetNetwork()
        await assertIncognitoDenied { _ = try await client.syncAllImportantDataAndHabits() }
        await assertIncognitoDenied { _ = try await client.pull(namespace: .settings, since: 0) }
        await assertIncognitoDenied { _ = try await client.push([change]) }
        await assertIncognitoDenied {
            _ = try await client.requestJSON(method: "GET", path: "/api/v1/sync/pull",
                                             body: nil, requireAuth: true)
        }
    }

    func testConcurrentExpiredSyncRequestsShareOneRefresh() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetNetwork() }
        var configuration = CloudBackendConfig()
        configuration.serverBaseURL = "https://127.0.0.1:9"
        let auth = AuthSession(userID: "test", accessToken: "old-access", refreshToken: "refresh-test", accessExpiry: Date())
        let client = CloudBackendClient(urlSession: session, configuration: configuration, authSession: auth)
        try setIncognito(false)
        resetNetwork()
        let body = "{\"userID\":\"test\",\"accessToken\":\"new-access\",\"refreshToken\":\"new-refresh\",\"accessExpiry\":\(Date().addingTimeInterval(3600).timeIntervalSince1970)}"
        PrivacySpyURLProtocol.respond(status: 200, body: body, delay: 0.1) {}
        async let first = client.pull(namespace: .settings, since: 0)
        async let second = client.pull(namespace: .settings, since: 0)
        _ = try await (first, second)
        let requests = PrivacySpyURLProtocol.capturedRequests
        XCTAssertEqual(requests.filter { $0.url?.path == "/api/v1/auth/refresh" }.count, 1)
        XCTAssertEqual(requests.filter { $0.url?.path == "/api/v1/sync/pull" }.count, 2)
        XCTAssertEqual(client.currentSession?.accessToken, "new-access")
    }

    func testSync401DoesNotRefreshAfterIncognitoEnabledWhileRequestIsInFlight() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetNetwork() }
        var configuration = CloudBackendConfig()
        configuration.serverBaseURL = "https://127.0.0.1:9"
        let auth = AuthSession(userID: "test", accessToken: "access-test", refreshToken: "refresh-test",
                               accessExpiry: Date().addingTimeInterval(3600))
        let client = CloudBackendClient(urlSession: session, configuration: configuration, authSession: auth)
        try setIncognito(false)
        resetNetwork()
        PrivacySpyURLProtocol.respond(status: 401) {
            var settings = LingxiSettings()
            settings.incognitoModeEnabled = true
            XCTAssertTrue(settings.save(notify: false))
        }
        do {
            _ = try await client.pull(namespace: .settings, since: 0)
            XCTFail("无痕开启后不可自动刷新或重试同步")
        } catch let error as CloudBackendError {
            if case .badRequest = error {} else { XCTFail("错误应来自无痕门禁：\(error)") }
        }
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1, "只允许已启动的同步；不得另发刷新请求")
        XCTAssertEqual(NetworkAuditTracker.snapshot().count(for: .cloudSync), 1)
        XCTAssertTrue(PrivacyGate.recentDenials().contains { $0.action == .syncToCloud && $0.reason == .incognito })
    }

    func testSyncOriginRefreshTransportHonorsIncognitoGate() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetNetwork() }
        var configuration = CloudBackendConfig()
        configuration.serverBaseURL = "https://127.0.0.1:9"
        let client = CloudBackendClient(urlSession: session, configuration: configuration)
        try setIncognito(true)
        resetNetwork()
        await assertIncognitoDenied {
            _ = try await client.requestJSON(method: "POST", path: "/api/v1/auth/refresh", body: [:],
                                             requireAuth: false, originatedFromSync: true)
        }
        // 用户明确发起的账号操作不被同步来源门禁误伤。
        do {
            _ = try await client.requestJSON(method: "POST", path: "/api/v1/auth/refresh", body: [:], requireAuth: false)
            XCTFail("spy 应拦截明确账号操作")
        } catch {}
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1)
    }

    func testRelayProductionTransportPositiveControlsAndIncognitoGates() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetNetwork() }
        var configuration = CloudBackendConfig()
        configuration.serverBaseURL = "https://127.0.0.1:9"
        XCTAssertTrue(configuration.save()) // 写入的是本组隔离目录。
        let relay = ClipboardRelayService(session: session, sseSession: session)
        let relaySecret = ClipboardRelayCrypto.generateChannelSecret()
        // SSE 预检要求本机接力配置的通道密钥与订阅参数一致，先写入本组隔离目录。
        var relayConfig = ClipboardRelayConfig()
        relayConfig.channelSecret = relaySecret
        relayConfig.autoRelayEnabled = true
        XCTAssertTrue(relayConfig.save())
        try setIncognito(false)
        resetNetwork()
        do {
            _ = try await relay.push(text: "接力测试正文", channelSecret: relaySecret)
            XCTFail("spy 拦截后必须失败")
        } catch {}
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1)
        XCTAssertEqual(NetworkAuditTracker.snapshot().count(for: .relay), 1)
        let pushRequest = try XCTUnwrap(PrivacySpyURLProtocol.capturedRequests.last)
        XCTAssertEqual(pushRequest.value(forHTTPHeaderField: "X-Relay-Channel-Secret"), relaySecret)
        XCTAssertFalse(pushRequest.url?.absoluteString.contains(relaySecret) ?? true, "通道密钥不得进入 URL")
        resetNetwork()
        do {
            _ = try await relay.pullLatest(channelSecret: relaySecret)
            XCTFail("spy 拦截后必须失败")
        } catch {}
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1)
        XCTAssertEqual(NetworkAuditTracker.snapshot().count(for: .relay), 1)
        resetNetwork()
        // SSE 普通态必须实际命中同一个生产 bytes(for:) 入口，再取消并等待任务退出。
        let captured = expectation(description: "SSE 正向拦截")
        let positive = relay.subscribeRealtimeStream(channelSecret: relaySecret) { _ in }
        let observer = Task {
            while !Task.isCancelled {
                if PrivacySpyURLProtocol.capturedCount > 0 { captured.fulfill(); return }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        await waitFor([captured], timeout: 3)
        observer.cancel()
        await observer.value
        positive.cancel()
        await positive.value
        XCTAssertGreaterThan(PrivacySpyURLProtocol.capturedCount, 0)
        XCTAssertGreaterThan(NetworkAuditTracker.snapshot().count(for: .relay), 0)
        try setIncognito(true)
        resetNetwork()
        await assertIncognitoDenied { _ = try await relay.push(text: "无痕正文", channelSecret: relaySecret) }
        await assertIncognitoDenied { _ = try await relay.pullLatest(channelSecret: relaySecret) }
        PrivacyGate.clearAudit()
        let blocked = relay.subscribeRealtimeStream(channelSecret: relaySecret) { _ in XCTFail("无痕不可收到接力回调") }
        let exited = expectation(description: "无痕 SSE 立即退出")
        let waiter = Task { await blocked.value; exited.fulfill() }
        await waitFor([exited], timeout: 2)
        blocked.cancel()
        await waiter.value
        assertZeroNetwork()
        XCTAssertTrue(PrivacyGate.recentDenials().contains { $0.action == .syncToCloud && $0.reason == .incognito })
    }

    func testURLProtocolSpyAndNetworkAuditTrackerDistinguishExternalVsLocalTraffic() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetNetwork() }
        resetNetwork()
        let url = try XCTUnwrap(URL(string: "https://example.invalid/ping"))
        _ = try? await session.data(for: URLRequest(url: url))
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1)
        NetworkAuditTracker.record(.ai)
        NetworkAuditTracker.record(.voiceLocal)
        let snapshot = NetworkAuditTracker.snapshot()
        XCTAssertEqual(snapshot.totalExternalCount, 1)
        XCTAssertEqual(snapshot.count(for: .ai), 1)
        XCTAssertEqual(snapshot.count(for: .voiceLocal), 1)
    }

    func testCognitiveMemoryDBBlocksWritesWhenIncognitoEnabled() throws {
        let directory = AppGroup.dataDirectory
        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("cognitive.sqlite"))
        db.recordTypingObservation(TypingObservationSample(charsCommitted: 42, wordsCommitted: 12), isIncognito: true)
        db.recordVocabLearning(word: "无痕测试词", pinyin: "wu'hen'ce'shi'ci", isIncognito: true)
        db.recordAIInteraction(featureTag: "polish", scene: "chat", outcome: "accepted", isIncognito: true)
        db.upsertMemory(CognitiveMemoryFact(category: "style", memoryKey: "k_incognito", content: "不应写入"), isIncognito: true)
        db.upsertVaultNote(ObsidianVaultNote(title: "无痕笔记", summary: "不应写入", bodyMarkdown: "内容"), isIncognito: true)
        db.appendEvolutionLog(action: "create", noteTitle: "无痕笔记", detail: "不应写入", isIncognito: true)
        let blocked = db.loadStats()
        XCTAssertEqual(blocked.totalObservations, 0)
        XCTAssertEqual(blocked.memoryCount, 0)
        XCTAssertEqual(blocked.vocabCount, 0)
        XCTAssertEqual(blocked.vaultNoteCount, 0)
        XCTAssertTrue(db.fetchRecentInteractions().isEmpty)
        XCTAssertTrue(db.fetchEvolutionLogs().isEmpty)
        db.recordTypingObservation(TypingObservationSample(charsCommitted: 18, wordsCommitted: 5), isIncognito: false)
        db.recordVocabLearning(word: "正常词条", pinyin: "zheng'chang'ci'tiao", isIncognito: false)
        db.recordAIInteraction(featureTag: "polish", scene: "chat", outcome: "accepted", isIncognito: false)
        db.upsertMemory(CognitiveMemoryFact(category: "style", memoryKey: "k_normal", content: "正常记忆"), isIncognito: false)
        db.upsertVaultNote(ObsidianVaultNote(title: "正常笔记", summary: "摘要", bodyMarkdown: "正文"), isIncognito: false)
        db.appendEvolutionLog(action: "create", noteTitle: "正常笔记", detail: "正常日志", isIncognito: false)
        let persisted = db.loadStats()
        XCTAssertGreaterThan(persisted.totalObservations, 0)
        XCTAssertGreaterThan(persisted.memoryCount, 0)
        XCTAssertGreaterThan(persisted.vocabCount, 0)
        XCTAssertGreaterThan(persisted.vaultNoteCount, 0)
        XCTAssertFalse(db.fetchRecentInteractions().isEmpty)
        XCTAssertFalse(db.fetchEvolutionLogs().isEmpty)
    }

    func testGeoLocationContextClearResetsCacheSafely() {
        var sample = GeoLocationContext()
        sample.city = "上海市"
        sample.district = "徐汇区"
        sample.pois = [GeoPOIEntry(word: "漕河泾", pinyin: "cao'he'jing", abbr: "chj", t9Abbr: "245", category: "地标", boostScore: 120)]
        XCTAssertTrue(sample.save())
        XCTAssertEqual(GeoLocationContext.load().city, "上海市")
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            if index % 3 == 0 { GeoLocationContext.clear() } else { _ = GeoLocationContext.load() }
        }
        GeoLocationContext.clear()
        XCTAssertFalse(GeoLocationContext.load().isPopulated)
    }

    func testAIConfigLoadCacheInvalidatesOnSave() {
        var first = AIConfig()
        first.aiTriggerPrefix = "@privacy_one"
        XCTAssertTrue(first.save())
        XCTAssertEqual(AIConfig.load().aiTriggerPrefix, "@privacy_one")
        var second = first
        second.aiTriggerPrefix = "@privacy_two"
        XCTAssertTrue(second.save())
        XCTAssertEqual(AIConfig.load().aiTriggerPrefix, "@privacy_two")
    }

    func testPinyinToneClassifierConcurrentSafety() {
        for (pinyin, tone) in [("mā", 1), ("má", 2), ("mǎ", 3), ("mà", 4), ("ma", 0)] {
            XCTAssertEqual(PinyinToneClassifier.detectToneFromMarkedPinyin(pinyin), tone)
        }
        let chars = ["好", "中", "国", "人", "学", "工", "言", "语"]
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            _ = PinyinToneClassifier.tone(for: chars[index % chars.count])
        }
    }
}
