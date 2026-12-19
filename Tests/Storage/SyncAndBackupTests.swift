import CryptoKit
import Foundation
import XCTest

final class SyncAndBackupTests: XCTestCase {
    // MARK: - M1.5 加密备份

    func testBackupEncryptDecryptRoundtrip() throws {
        let createdAt = Date(timeIntervalSince1970: 1_760_000_000)
        let payload = LingxiBackup.Payload(
            schemaVersion: LingxiBackup.currentSchemaVersion,
            createdAt: createdAt,
            files: [
                "lingxi_settings.json": Data("{\"candidateBarHeight\":50}".utf8),
                "user_dict.sqlite": Data([0x53, 0x51, 0x4C, 0x69, 0x74, 0x65])
            ]
        )
        let data = try LingxiBackup.encrypt(
            password: "correct-horse-8",
            payload: payload,
            appVersion: "2.3.0",
            now: createdAt
        )
        let decoded = try LingxiBackup.decrypt(data: data, password: "correct-horse-8")
        XCTAssertEqual(decoded.files, payload.files)
        XCTAssertEqual(decoded.schemaVersion, payload.schemaVersion)
        XCTAssertEqual(decoded.createdAt, createdAt)
    }

    func testBackupWrongPasswordAndTamperDetection() throws {
        let payload = LingxiBackup.Payload(
            schemaVersion: 1,
            createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            files: ["lingxi_phrases.json": Data("[]".utf8)]
        )
        let data = try LingxiBackup.encrypt(password: "password-123", payload: payload)

        // 错误密码：GCM 认证失败，统一归类为密码错误或损坏
        XCTAssertThrowsError(try LingxiBackup.decrypt(data: data, password: "password-124")) { error in
            XCTAssertEqual(error as? LingxiBackup.BackupError, .wrongPasswordOrCorrupted)
        }

        // 篡改密文尾部字节后必须解密失败（防篡改）
        var tampered = data
        tampered[tampered.count - 3] ^= 0xFF
        XCTAssertThrowsError(try LingxiBackup.decrypt(data: tampered, password: "password-123"))
    }

    func testBackupWeakPasswordAndInvalidFormat() throws {
        let payload = LingxiBackup.Payload(schemaVersion: 1, createdAt: Date(), files: [:])
        XCTAssertThrowsError(
            try LingxiBackup.encrypt(password: "short", payload: payload)
        ) { error in
            XCTAssertEqual(error as? LingxiBackup.BackupError, .weakPassword)
        }
        XCTAssertNil(LingxiBackup.peekMetadata(from: Data("not a backup".utf8)))
    }

    func testBackupPeekMetadataWithoutDecrypting() throws {
        let payload = LingxiBackup.Payload(
            schemaVersion: 1,
            createdAt: Date(timeIntervalSince1970: 1_760_000_123),
            files: [:]
        )
        let data = try LingxiBackup.encrypt(password: "password-123", payload: payload, appVersion: "2.4.0")
        let meta = try XCTUnwrap(LingxiBackup.peekMetadata(from: data))
        XCTAssertEqual(meta.format, "LINGXI-BACKUP")
        XCTAssertEqual(meta.schemaVersion, LingxiBackup.currentSchemaVersion)
        XCTAssertEqual(meta.appVersion, "2.4.0")
        XCTAssertEqual(meta.kdf, "PBKDF2-HMAC-SHA256")
        XCTAssertEqual(meta.kdfRounds, LingxiBackup.kdfRounds)
    }

    // MARK: - M1.5 打字统计趋势窗口

    func testTypingStatsRecentDaysWindow() {
        // 测试使用独立实例（不与 shared 单例串状态）；先清空再构造确定性数据
        let statsFile = "test_recent_stats_" + UUID().uuidString + ".json"
        defer { try? FileManager.default.removeItem(at: AppGroup.fileURL(statsFile)) }
        let store = TypingStatsStore(fileName: statsFile)
        let now = Date()
        let day: TimeInterval = 86400
        store.recordCommit(text: "三天前写的", at: now.addingTimeInterval(-3 * day))
        store.recordCommit(text: "四十天前写的", at: now.addingTimeInterval(-40 * day))
        store.recordCommit(text: "今天写的", at: now)

        let entries = store.recentDays(limit: 30, now: now)
        XCTAssertEqual(entries.count, 2, "40 天前的记录不应出现在 30 天窗口内")
        XCTAssertEqual(entries.first?.chars, 5)
        XCTAssertEqual(entries.last?.chars, 4)
        XCTAssertLessThan(entries[0].day, entries[1].day, "趋势数据必须按日期升序")
    }

    // MARK: - M2 同步地基（Lamport / LWW / E2EE）

    private func makeChange(ns: String, key: String, ts: UInt64, device: String, tombstone: Bool = false) -> SyncChange {
        SyncChange(
            namespace: SyncNamespace(rawValue: ns),
            key: key,
            ciphertext: Data("v-\(ts)-\(device)".utf8),
            lamportTS: ts,
            deviceID: device,
            tombstone: tombstone
        )
    }

    func testLamportClockTickAndObserve() {
        var persisted: [UInt64] = []
        let clock = LamportClock(initial: 5, persist: { persisted.append($0) })
        XCTAssertEqual(clock.value, 5)
        XCTAssertEqual(clock.tick(), 6)
        XCTAssertEqual(clock.observe(remote: 10), 11)
        XCTAssertEqual(clock.observe(remote: 3), 12, "远端时钟落后时本地仍递增（ADR 0001：max(local, remote) + 1）")
        XCTAssertEqual(clock.value, 12)
        XCTAssertEqual(persisted, [6, 11, 12], "每次变化都必须落盘，崩溃后恢复值只增不减")
    }

    func testLamportClockRestoreFromPersistedValue() {
        let clock = LamportClock(initial: 42)
        XCTAssertEqual(clock.tick(), 43, "崩溃重启后从持久化值恢复，时钟绝不回退")
    }

    func testLWWMergeEngineRemoteWinsByLamport() {
        let local = [makeChange(ns: "settings", key: "haptic", ts: 10, device: "A")]
        let remote = [makeChange(ns: "settings", key: "haptic", ts: 12, device: "B")]
        let outcome = LWWMergeEngine.merge(local: local, remote: remote)
        XCTAssertEqual(outcome.merged.count, 1)
        XCTAssertEqual(outcome.merged.first?.deviceID, "B")
        XCTAssertEqual(outcome.toApply.count, 1)
        XCTAssertEqual(outcome.watermark, 12)
    }

    func testLWWMergeEngineTieBrokenByDeviceID() {
        let local = [makeChange(ns: "settings", key: "haptic", ts: 10, device: "B")]
        let remote = [makeChange(ns: "settings", key: "haptic", ts: 10, device: "C")]
        let outcome = LWWMergeEngine.merge(local: local, remote: remote)
        XCTAssertEqual(outcome.merged.first?.deviceID, "C", "lamport 相同时 deviceID 字典序大者胜")
        XCTAssertEqual(outcome.toApply.first?.deviceID, "C")
    }

    func testLWWMergeEngineTombstoneWins() {
        let local = [makeChange(ns: "phrases", key: "p1", ts: 10, device: "A")]
        let remote = [makeChange(ns: "phrases", key: "p1", ts: 11, device: "B", tombstone: true)]
        let outcome = LWWMergeEngine.merge(local: local, remote: remote)
        XCTAssertEqual(outcome.merged.first?.tombstone, true, "删除也是一次写入：墓碑参与决胜")
        XCTAssertEqual(outcome.toApply.first?.tombstone, true)
    }

    func testLWWMergeEngineLocalWinsKeepsState() {
        let local = [makeChange(ns: "settings", key: "k", ts: 20, device: "A")]
        let remote = [makeChange(ns: "settings", key: "k", ts: 5, device: "B")]
        let outcome = LWWMergeEngine.merge(local: local, remote: remote)
        XCTAssertEqual(outcome.merged.first?.deviceID, "A")
        XCTAssertTrue(outcome.toApply.isEmpty, "本地胜出时远端旧记录不应落本地")
        XCTAssertEqual(outcome.watermark, 20)
    }

    func testLWWMergeEngineBatchSameKeyOnlyFinalWinnerApplied() {
        let remote = [
            makeChange(ns: "lexicon", key: "w1", ts: 8, device: "B"),
            makeChange(ns: "lexicon", key: "w1", ts: 15, device: "B"),
            makeChange(ns: "lexicon", key: "w1", ts: 12, device: "C")
        ]
        let outcome = LWWMergeEngine.merge(local: [], remote: remote)
        XCTAssertEqual(outcome.merged.count, 1)
        XCTAssertEqual(outcome.merged.first?.lamportTS, 15)
        XCTAssertEqual(outcome.toApply.count, 1, "批内同键多版本只应用最终胜者")
        XCTAssertEqual(outcome.toApply.first?.lamportTS, 15)
        XCTAssertEqual(outcome.watermark, 15)
    }

    func testLWWMergeEngineNamespacesIsolated() {
        let local = [makeChange(ns: "settings", key: "same", ts: 30, device: "A")]
        let remote = [makeChange(ns: "theme", key: "same", ts: 10, device: "B")]
        let outcome = LWWMergeEngine.merge(local: local, remote: remote)
        XCTAssertEqual(outcome.merged.count, 2, "不同命名空间的同名 key 互不冲突")
        XCTAssertEqual(outcome.toApply.count, 1)
        XCTAssertEqual(outcome.watermark, 30)
    }

    func testSyncCryptoSealOpenRoundtripAndTamper() throws {
        let master = Data("master-secret-material-0123456789ab".utf8)
        let key = SyncCrypto.deriveSyncKey(from: master)
        let value = Data("{\"candidateBarHeight\":50}".utf8)

        let sealed = try SyncCrypto.seal(value, key: key)
        XCTAssertNotEqual(sealed, value, "密文不得等于明文")
        XCTAssertEqual(try SyncCrypto.open(sealed, key: key), value)

        // nonce 每次随机：同明文两次加密密文不同
        let sealed2 = try SyncCrypto.seal(value, key: key)
        XCTAssertNotEqual(sealed, sealed2)

        // 篡改密文必须解密失败（GCM 认证标签）
        var tampered = sealed
        tampered[tampered.count - 1] ^= 0x01
        XCTAssertThrowsError(try SyncCrypto.open(tampered, key: key))

        // 错误密钥材料必须解密失败
        let wrongKey = SyncCrypto.deriveSyncKey(from: Data("another-master-material-9876543210".utf8))
        XCTAssertThrowsError(try SyncCrypto.open(sealed, key: wrongKey))

        // 同一材料派生确定性一致（多设备同凭据可恢复同钥）
        let keyAgain = SyncCrypto.deriveSyncKey(from: master)
        XCTAssertEqual(try SyncCrypto.open(sealed, key: keyAgain), value)
    }

    func testDeviceIdentityStableAcrossCalls() {
        let first = SyncInfra.deviceIdentity()
        XCTAssertFalse(first.deviceID.isEmpty)
        let second = SyncInfra.deviceIdentity()
        XCTAssertEqual(first, second, "设备身份必须稳定（LWW 决胜第二排序键的前提）")
    }

    // MARK: - M3-pre 同步引擎（SyncEngine / SnapshotSyncSource）

    /// 测试用同步服务桩：记录推送批次与拉取调用，按需返回拉取页与冲突
    private final class MockSyncService: SyncService {
        var pushedBatches: [[SyncChange]] = []
        var pullCalls: [SyncNamespace] = []
        var pullResult: SyncPage
        var conflicts: [SyncConflict]

        init(pullResult: SyncPage = SyncPage(changes: [], nextCursor: 0, hasMore: false),
             conflicts: [SyncConflict] = []) {
            self.pullResult = pullResult
            self.conflicts = conflicts
        }

        func pull(namespace: SyncNamespace, since: UInt64) async throws -> SyncPage {
            pullCalls.append(namespace)
            return pullResult
        }

        func push(_ changes: [SyncChange]) async throws -> [SyncConflict] {
            pushedBatches.append(changes)
            return conflicts
        }
    }

    /// 引擎测试夹具：测试专用文件名 + 注入时钟 + 独立账本文件，绝不触碰真实用户数据
    private func makeEngineFixture(_ mock: SyncService, testFile: String, ledgerFile: String) -> (SyncEngine, URL) {
        let engine = SyncEngine(
            sync: mock,
            source: SnapshotSyncSource(entries: [.init(namespace: .settings, fileName: testFile)]),
            clock: LamportClock(),
            deviceID: "test-device",
            ledgerStore: SyncLedgerStore(fileName: ledgerFile)
        )
        return (engine, AppGroup.fileURL(testFile))
    }

    func testSyncEngineLocalPushThenDedup() async throws {
        let mock = MockSyncService()
        let (engine, url) = makeEngineFixture(mock, testFile: "test_sync_a.json", ledgerFile: "test_ledger_a.json")
        defer { try? FileManager.default.removeItem(at: url) }

        try "v1".write(to: url, atomically: true, encoding: .utf8)
        let r1 = try await engine.syncNow()
        XCTAssertEqual(r1.pushed, 1)
        XCTAssertEqual(mock.pushedBatches.count, 1)
        XCTAssertEqual(r1.applied, 0)

        let r2 = try await engine.syncNow()
        XCTAssertEqual(r2.pushed, 0, "内容未变不得重复推送（账本字节级去重）")
        XCTAssertEqual(mock.pushedBatches.count, 1)

        try "v2".write(to: url, atomically: true, encoding: .utf8)
        let r3 = try await engine.syncNow()
        XCTAssertEqual(r3.pushed, 1, "内容变化后再次推送新版本")
    }

    func testSyncEngineRemoteWinOverwritesLocalFile() async throws {
        let remoteChange = SyncChange(
            namespace: .settings, key: "main",
            ciphertext: Data("remote-v9".utf8),
            lamportTS: 99, deviceID: "device-b"
        )
        let mock = MockSyncService(pullResult: SyncPage(changes: [remoteChange], nextCursor: 99, hasMore: false))
        let (engine, url) = makeEngineFixture(mock, testFile: "test_sync_b.json", ledgerFile: "test_ledger_b.json")
        defer { try? FileManager.default.removeItem(at: url) }

        try "local-v1".write(to: url, atomically: true, encoding: .utf8)
        let report = try await engine.syncNow()

        XCTAssertEqual(report.applied, 1, "远端更高时间戳胜出并落盘")
        XCTAssertEqual(try Data(contentsOf: url), Data("remote-v9".utf8))
        XCTAssertEqual(mock.pullCalls, [.settings])
        XCTAssertEqual(report.pushed, 1)
    }

    func testSyncEngineTombstoneDeletesLocalFile() async throws {
        let tombstone = SyncChange(
            namespace: .settings, key: "main",
            ciphertext: Data(), lamportTS: 50, deviceID: "device-b", tombstone: true
        )
        let mock = MockSyncService(pullResult: SyncPage(changes: [tombstone], nextCursor: 50, hasMore: false))
        let (engine, url) = makeEngineFixture(mock, testFile: "test_sync_c.json", ledgerFile: "test_ledger_c.json")
        defer { try? FileManager.default.removeItem(at: url) }

        try "to-be-deleted".write(to: url, atomically: true, encoding: .utf8)
        let report = try await engine.syncNow()
        XCTAssertEqual(report.applied, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "墓碑胜出后本地文件应被删除")
    }

    func testSyncEngineLocalWinKeepsLocalFile() async throws {
        let staleRemote = SyncChange(
            namespace: .settings, key: "main",
            ciphertext: Data("stale".utf8),
            lamportTS: 0, deviceID: "device-old"
        )
        let mock = MockSyncService(pullResult: SyncPage(changes: [staleRemote], nextCursor: 0, hasMore: false))
        let (engine, url) = makeEngineFixture(mock, testFile: "test_sync_d.json", ledgerFile: "test_ledger_d.json")
        defer { try? FileManager.default.removeItem(at: url) }

        try "local-current".write(to: url, atomically: true, encoding: .utf8)
        let report = try await engine.syncNow()
        XCTAssertEqual(report.applied, 0, "本地时间戳更高时远端旧记录不落盘")
        XCTAssertEqual(try Data(contentsOf: url), Data("local-current".utf8))
    }

    func testSyncEngineWithLocalNoopIsHarmless() async throws {
        let engine = SyncEngine(
            sync: LocalNoopSyncService(),
            source: SnapshotSyncSource(entries: [.init(namespace: .theme, fileName: "test_sync_e.json")]),
            clock: LamportClock(),
            deviceID: "test-device",
            ledgerStore: SyncLedgerStore(fileName: "test_ledger_e.json")
        )
        let url = AppGroup.fileURL("test_sync_e.json")
        defer { try? FileManager.default.removeItem(at: url) }
        try "noop".write(to: url, atomically: true, encoding: .utf8)

        let report = try await engine.syncNow()
        XCTAssertEqual(report.pushed, 1, "Noop push 语义：无云端数据、无冲突")
        XCTAssertEqual(report.pulled, 0)
        XCTAssertEqual(report.applied, 0)
        XCTAssertEqual(report.conflicts, 0)
    }

    func testSyncEngineServerConflictWinApplied() async throws {
        let serverPayload = try JSONEncoder().encode(LingxiSettings())
        let serverWin = SyncChange(
            namespace: .settings, key: "main",
            ciphertext: serverPayload,
            lamportTS: 100, deviceID: "device-b"
        )
        let mock = MockSyncService(
            pullResult: SyncPage(changes: [], nextCursor: 0, hasMore: false),
            conflicts: [SyncConflict(namespace: .settings, key: "main", serverRecord: serverWin)]
        )
        let (engine, url) = makeEngineFixture(mock, testFile: "test_sync_f.json", ledgerFile: "test_ledger_f.json")
        defer { try? FileManager.default.removeItem(at: url) }

        try "local-old".write(to: url, atomically: true, encoding: .utf8)
        let report = try await engine.syncNow()

        XCTAssertEqual(report.conflicts, 1)
        XCTAssertEqual(report.applied, 1, "服务端 LWW 胜出记录视为远端最新并落盘")
        XCTAssertEqual(try Data(contentsOf: url), serverPayload)
    }

    func testCompositeAndLexiconSyncSource() async throws {
        let lexicon = UserLexicon()
        _ = lexicon.importTSV("ling xi yun\t灵犀云同步测试词\t5\t1\n")
        defer { lexicon.forget(word: "灵犀云同步测试词", py: "ling'xi'yun") }

        let mock = MockSyncService()
        let composite = CompositeSyncSource(sources: [
            SnapshotSyncSource(entries: [.init(namespace: .settings, fileName: "test_comp_settings.json")]),
            UserLexiconSyncSource()
        ])
        let settingsURL = AppGroup.fileURL("test_comp_settings.json")
        defer { try? FileManager.default.removeItem(at: settingsURL) }
        try "{\"inputScheme\":\"xiaohe\"}".write(to: settingsURL, atomically: true, encoding: .utf8)

        let engine = SyncEngine(
            sync: mock,
            source: composite,
            clock: LamportClock(),
            deviceID: "test-dev",
            ledgerStore: SyncLedgerStore(fileName: "test_ledger_composite.json")
        )
        let report = try await engine.syncNow()
        XCTAssertEqual(report.pushed, 2, "设置快照与个人词库应在同一轮事务中一并推送")
        let pushedNamespaces = Set(mock.pushedBatches.flatMap { $0.map(\.namespace) })
        XCTAssertTrue(pushedNamespaces.contains(.settings))
        XCTAssertTrue(pushedNamespaces.contains(.lexicon))
    }

    func testSnapshotSyncSourceRefusesRawCiphertextEnvelope() throws {
        let tempFile = "test_snapshot_e2ee_guard_\(UUID().uuidString).json"
        let url = AppGroup.fileURL(tempFile)
        defer { try? FileManager.default.removeItem(at: url) }

        let initial = Data(#"{"safe":true}"#.utf8)
        try initial.write(to: url, options: .atomic)
        let source = SnapshotSyncSource(entries: [.init(namespace: .settings, fileName: tempFile)])
        let fakeLXE1 = SyncChange(
            namespace: .settings,
            key: "main",
            ciphertext: Data("LXE1".utf8) + Data(repeating: 0xAB, count: 40),
            lamportTS: 99,
            deviceID: "remote"
        )
        let fakeLXE2 = SyncChange(
            namespace: .settings,
            key: "main",
            ciphertext: Data("LXE2".utf8) + Data(repeating: 0xCD, count: 40),
            lamportTS: 100,
            deviceID: "remote"
        )
        XCTAssertEqual(source.apply([fakeLXE1, fakeLXE2]), 0, "原始 LXE1/LXE2 密文绝不能直接覆写本地明文配置")
        XCTAssertEqual(try Data(contentsOf: url), initial)
    }

    func testLANSyncFramingRoundTripAndRejectsTruncated() {
        let payload = Data("{\"hello\":\"lingxi\"}".utf8)
        let framed = LANSyncService.wrapFramed(payload)
        XCTAssertEqual(framed.count, 4 + payload.count)
        XCTAssertEqual(LANSyncService.unwrapFramed(framed), payload)
        XCTAssertNil(LANSyncService.unwrapFramed(Data(framed.dropLast(1))))
        XCTAssertNil(LANSyncService.unwrapFramed(Data([0, 0, 0, 0])))
    }

    func testSyncEngineStopsWhenRemoteCursorStalls() async throws {
        let mock = MockSyncService(
            pullResult: SyncPage(changes: [], nextCursor: 0, hasMore: true)
        )
        let (engine, url) = makeEngineFixture(mock, testFile: "test_sync_stall.json", ledgerFile: "test_ledger_stall.json")
        defer { try? FileManager.default.removeItem(at: url) }

        let report = try await engine.syncNow()
        XCTAssertEqual(report.pulled, 0)
        XCTAssertEqual(mock.pullCalls.count, 1, "Stalled remote cursor with hasMore=true must break immediately")
    }

    func testSyncEngineDoesNotAdvanceCursorOnUndecryptablePage() async throws {
        let ledgerFile = "test_ledger_undecryptable.json"
        let mock = MockSyncService(
            pullResult: SyncPage(changes: [], nextCursor: 42, hasMore: true, undecryptable: 2)
        )
        let (engine, url) = makeEngineFixture(mock, testFile: "test_sync_undecryptable.json", ledgerFile: ledgerFile)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: AppGroup.fileURL(ledgerFile))
        }

        let report = try await engine.syncNow()
        XCTAssertEqual(report.pulled, 0)
        XCTAssertEqual(mock.pullCalls.count, 1, "Undecryptable page must stop pagination immediately")
        let savedLedger = SyncLedgerStore(fileName: ledgerFile).load()
        XCTAssertEqual(savedLedger.cursors[SyncNamespace.settings.rawValue] ?? 0, 0, "Cursor must not advance past undecryptable records")
    }

    func testChinaDirectHTTPParserRejectsTruncatedAndSanitizesCRLF() {
        let reqData = ChinaDirectIPv4Transport.buildHTTP11Request(
            host: "example.com\r\nX-Injected: evil",
            method: "POST\r\n",
            path: "/api/v1/health\r\nEvil: 1",
            headers: ["X-Test\r\nBad": "ok\r\nInjected: yes"],
            body: Data("{}".utf8)
        )
        let reqText = String(data: reqData, encoding: .utf8) ?? ""
        XCTAssertFalse(reqText.contains("X-Injected:"))
        XCTAssertFalse(reqText.contains("\r\nEvil:"))
        XCTAssertFalse(reqText.contains("\r\nInjected:"))

        let truncatedCL = Data("HTTP/1.1 200 OK\r\nContent-Length: 20\r\n\r\n{\"a\":1}".utf8)
        XCTAssertNil(ChinaDirectIPv4Transport.parseHTTPResponse(truncatedCL))

        let validCL = Data("HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\n{\"a\":1}".utf8)
        let parsedCL = ChinaDirectIPv4Transport.parseHTTPResponse(validCL)
        XCTAssertEqual(parsedCL?.statusCode, 200)
        XCTAssertEqual(parsedCL?.data, Data("{\"a\":1}".utf8))

        let truncatedChunked = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n".utf8)
        XCTAssertNil(ChinaDirectIPv4Transport.parseHTTPResponse(truncatedChunked))

        let validChunked = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n".utf8)
        let parsedChunked = ChinaDirectIPv4Transport.parseHTTPResponse(validChunked)
        XCTAssertEqual(parsedChunked?.statusCode, 200)
        XCTAssertEqual(parsedChunked?.data, Data("hello".utf8))
    }

    func testLANSyncServiceConcurrentBufferSafetyAndExplicitPairCode() throws {
        let lan = LANSyncService(pairCode: "111111")
        let change = SyncChange(
            namespace: .settings,
            key: "k_lan",
            ciphertext: Data("payload".utf8),
            lamportTS: 42,
            deviceID: "dev-lan"
        )
        let frame = try lan.encodeEncryptedFrame([change], pairCode: "654321")
        XCTAssertThrowsError(try lan.decodeEncryptedFrame(frame, pairCode: "111111"))
        let decoded = try lan.decodeEncryptedFrame(frame, pairCode: "654321")
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.first?.key, "k_lan")

        DispatchQueue.concurrentPerform(iterations: 24) { idx in
            let item = SyncChange(
                namespace: .phrases,
                key: "p_\(idx % 6)",
                ciphertext: Data("v_\(idx)".utf8),
                lamportTS: UInt64(idx + 1),
                deviceID: "dev-\(idx % 3)"
            )
            _ = lan.applyToLocalBuffer([item])
        }
        XCTAssertEqual(lan.pairCode, "111111", "Explicit pairCode frame calls must not mutate default pairCode")
    }
}
