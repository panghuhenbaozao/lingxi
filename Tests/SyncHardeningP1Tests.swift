import CryptoKit
import Foundation
import XCTest

/// P1-2 / P1-3 同步加固回归：
/// - pull 对结构损坏记录计数并冻结游标，push 冲突不再静默丢弃；
/// - SyncEngine 本地应用拒绝空/原始密文/格式不符的非墓碑写入，墓碑只删除；
/// - LamportClock 跨进程文件锁单调递增、持久化失败 fail closed；
/// - LingxiSettings 文件指纹缓存校验与跨进程锁内读改写（mutate）。
final class SyncHardeningP1Tests: PrivacyIsolatedTestCase {
    private let salt = "0123456789abcdef0123456789abcdef"
    private let userID = "p1-hardening-user"
    private let masterSecret = Data((0..<32).map { UInt8(($0 * 5 + 1) & 0xFF) })

    private func makeCipher(master: Data?) -> SyncEnvelopeCipher {
        SyncEnvelopeCipher(masterSecret: master, e2eeSalt: salt, userID: userID)
    }

    private func makeTestingClient(session: URLSession, masterSecret: Data?) -> CloudBackendClient {
        var cfg = CloudBackendConfig()
        cfg.serverBaseURL = "https://127.0.0.1:9"
        cfg.userID = userID
        cfg.email = "p1@lingxi.test"
        cfg.e2eeSalt = salt
        cfg.isLocalOnlyAccount = false
        let auth = AuthSession(
            userID: userID,
            accessToken: "p1-access",
            refreshToken: "p1-refresh",
            accessExpiry: Date().addingTimeInterval(3600)
        )
        return CloudBackendClient(
            urlSession: session,
            configuration: cfg,
            apiKey: nil,
            authSession: auth,
            masterSecret: masterSecret
        )
    }

    private final class MockSyncService: SyncService {
        var pullResult: SyncPage
        var pullCalls = 0

        init(pullResult: SyncPage) {
            self.pullResult = pullResult
        }

        func pull(namespace: SyncNamespace, since: UInt64) async throws -> SyncPage {
            pullCalls += 1
            return pullResult
        }

        func push(_ changes: [SyncChange]) async throws -> [SyncConflict] { [] }
    }

    // MARK: - 1. Pull 结构损坏记录计数并冻结游标

    func testPullCountsMalformedRecordsAndFreezesCursor() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); PrivacySpyURLProtocol.reset() }
        PrivacySpyURLProtocol.reset()
        try setIncognito(false)

        let cipher = makeCipher(master: masterSecret)
        let validPlain = Data("{\"ok\":true}".utf8)
        let validB64 = try cipher.seal(validPlain).base64EncodedString()
        let body = """
        {"changes":[
          {"namespace":"settings","key":"main","ciphertext":"\(validB64)","lamportTS":7,"deviceID":"dev-a","tombstone":false,"schemaVersion":1},
          {"namespace":"settings","key":"bad-b64","ciphertext":"!!!not-base64!!!","lamportTS":8,"deviceID":"dev-a","tombstone":false,"schemaVersion":1},
          {"namespace":"settings","lamportTS":9,"deviceID":"dev-a","tombstone":false,"schemaVersion":1}
        ],"nextCursor":120,"hasMore":true}
        """
        PrivacySpyURLProtocol.respond(status: 200, body: body) {}

        let client = makeTestingClient(session: session, masterSecret: masterSecret)
        let page = try await client.pull(namespace: .settings, since: 5)

        XCTAssertEqual(page.changes.count, 1)
        XCTAssertEqual(page.changes.first?.key, "main")
        XCTAssertEqual(page.changes.first?.ciphertext, validPlain)
        XCTAssertEqual(page.malformed, 2)
        XCTAssertEqual(page.nextCursor, 5, "malformed records must freeze cursor")
        XCTAssertFalse(page.hasMore)
        XCTAssertTrue(page.requiresCursorFreeze)
    }

    func testSyncEngineDoesNotAdvanceCursorOnMalformedPage() async throws {
        let ledgerFile = "test_ledger_malformed_\(UUID().uuidString).json"
        let mock = MockSyncService(
            pullResult: SyncPage(changes: [], nextCursor: 42, hasMore: true, malformed: 1)
        )
        let engine = SyncEngine(
            sync: mock,
            source: SnapshotSyncSource(entries: [.init(namespace: .settings, fileName: "test_sync_malformed.json")]),
            clock: LamportClock(),
            deviceID: "test-device",
            ledgerStore: SyncLedgerStore(fileName: ledgerFile)
        )
        _ = try await engine.syncNow()
        XCTAssertEqual(mock.pullCalls, 1, "malformed page must stop pagination immediately")
        let saved = SyncLedgerStore(fileName: ledgerFile).load()
        XCTAssertEqual(saved.cursors[SyncNamespace.settings.rawValue] ?? 0, 0)
    }

    // MARK: - 2. Push 冲突解析不再静默丢弃

    func testPushMalformedOrUndecryptableConflictThrowsTypedError() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); PrivacySpyURLProtocol.reset() }
        PrivacySpyURLProtocol.reset()
        try setIncognito(false)
        let client = makeTestingClient(session: session, masterSecret: masterSecret)
        let change = SyncChange(
            namespace: .settings,
            key: "main",
            ciphertext: Data("{\"v\":1}".utf8),
            lamportTS: 1,
            deviceID: "dev-a"
        )
        let badCiphertexts = [
            "!!!not-base64!!!",
            Data("plaintext-not-lxe2".utf8).base64EncodedString()
        ]
        for bad in badCiphertexts {
            PrivacySpyURLProtocol.respond(
                status: 200,
                body: "{\"accepted\":0,\"conflicts\":[{\"namespace\":\"settings\",\"key\":\"main\",\"serverRecord\":{\"namespace\":\"settings\",\"key\":\"main\",\"ciphertext\":\"\(bad)\",\"lamportTS\":9,\"deviceID\":\"dev-b\",\"tombstone\":false,\"schemaVersion\":1}}]}"
            ) {}
            do {
                _ = try await client.push([change])
                XCTFail("malformed conflict must throw")
            } catch let error as CloudBackendError {
                guard case .malformedSyncRecord = error else {
                    XCTFail("expected malformedSyncRecord, got \(error)")
                    return
                }
            }
        }
    }

    func testPushValidEncryptedConflictStillDecodes() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); PrivacySpyURLProtocol.reset() }
        PrivacySpyURLProtocol.reset()
        try setIncognito(false)
        let serverPlain = Data("{\"winner\":true}".utf8)
        let sealedB64 = try makeCipher(master: masterSecret).seal(serverPlain).base64EncodedString()
        PrivacySpyURLProtocol.respond(
            status: 200,
            body: "{\"accepted\":0,\"conflicts\":[{\"namespace\":\"settings\",\"key\":\"main\",\"serverRecord\":{\"namespace\":\"settings\",\"key\":\"main\",\"ciphertext\":\"\(sealedB64)\",\"lamportTS\":9,\"deviceID\":\"dev-b\",\"tombstone\":false,\"schemaVersion\":1}}]}"
        ) {}
        let client = makeTestingClient(session: session, masterSecret: masterSecret)
        let change = SyncChange(
            namespace: .settings,
            key: "main",
            ciphertext: Data("{\"v\":1}".utf8),
            lamportTS: 1,
            deviceID: "dev-a"
        )
        let conflicts = try await client.push([change])
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(conflicts.first?.serverRecord.ciphertext, serverPlain)
    }

    // MARK: - 3. 本地应用格式校验与墓碑

    func testSnapshotApplyRejectsInvalidPayloadsAndTombstoneDeletesOnly() throws {
        let fileName = "lingxi_settings.json"
        let source = SnapshotSyncSource(entries: [.init(namespace: .settings, fileName: fileName)])
        let url = AppGroup.fileURL(fileName)
        let initial = Data("{\"inputScheme\":\"xiaohe\"}".utf8)
        try initial.write(to: url, options: [.atomic])

        let invalidChanges = [
            SyncChange(namespace: .settings, key: "main", ciphertext: Data(), lamportTS: 1, deviceID: "r"),
            SyncChange(namespace: .settings, key: "main", ciphertext: Data("not-json-plaintext".utf8), lamportTS: 2, deviceID: "r"),
            SyncChange(namespace: .settings, key: "main", ciphertext: Data("LXE2".utf8) + Data(repeating: 0xAB, count: 16), lamportTS: 3, deviceID: "r"),
            SyncChange(namespace: SyncNamespace(rawValue: "unknown_ns"), key: "main", ciphertext: initial, lamportTS: 4, deviceID: "r"),
            SyncChange(namespace: .settings, key: "other", ciphertext: initial, lamportTS: 5, deviceID: "r")
        ]
        XCTAssertEqual(source.apply(invalidChanges), 0)
        XCTAssertEqual(try Data(contentsOf: url), initial)

        let valid = SyncChange(
            namespace: .settings,
            key: "main",
            ciphertext: Data("{\"inputScheme\":\"wubi86\"}".utf8),
            lamportTS: 6,
            deviceID: "r"
        )
        XCTAssertEqual(source.apply([valid]), 1)
        XCTAssertEqual(try Data(contentsOf: url), valid.ciphertext)

        let tombstone = SyncChange(
            namespace: .settings,
            key: "main",
            ciphertext: Data("LXE2should-not-write".utf8),
            lamportTS: 7,
            deviceID: "r",
            tombstone: true
        )
        XCTAssertEqual(source.apply([tombstone]), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "tombstone must delete only")
    }

    // MARK: - 4. LamportClock 跨进程单调与持久化失败

    func testLamportPersistFailureDoesNotAdvanceInMemoryClock() {
        let failing = LamportClock(initial: 5, persistChecked: { _ in false })
        XCTAssertEqual(failing.tick(), 5)
        XCTAssertEqual(failing.observe(remote: 99), 5)
        XCTAssertEqual(failing.value, 5)

        let succeeding = LamportClock(initial: 5, persistChecked: { _ in true })
        XCTAssertEqual(succeeding.tick(), 6)
        XCTAssertEqual(succeeding.observe(remote: 10), 11)
        XCTAssertEqual(succeeding.observe(remote: 3), 12)
        XCTAssertEqual(succeeding.value, 12)
    }

    func testLamportCrossProcessFileClockIsMonotonicAndConcurrentSafe() {
        let clockA = LamportClock(initial: 0, crossProcessLamportFile: true)
        let clockB = LamportClock(initial: 0, crossProcessLamportFile: true)
        XCTAssertEqual(clockA.tick(), 1)
        XCTAssertEqual(clockB.tick(), 2, "second process must read persisted max before incrementing")
        XCTAssertEqual(clockA.observe(remote: 10), 11)
        XCTAssertEqual(clockB.tick(), 12)

        let lock = NSLock()
        var results: [UInt64] = []
        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            let local = LamportClock(initial: 0, crossProcessLamportFile: true)
            var localResults: [UInt64] = []
            for index in 0..<25 {
                if index % 5 == 0 {
                    localResults.append(local.observe(remote: 0))
                } else {
                    localResults.append(local.tick())
                }
            }
            lock.lock()
            results.append(contentsOf: localResults)
            lock.unlock()
        }
        XCTAssertEqual(results.count, 50)
        XCTAssertEqual(Set(results).count, results.count, "concurrent clocks must never reuse a Lamport value")
        let persisted = SyncInfra.restoreLamportCounter()
        XCTAssertEqual(persisted, results.max() ?? 0, "persisted counter must equal the highest issued value")
        XCTAssertGreaterThan(persisted, 12)
    }

    func testLamportPersistenceFailureFailsClosed() {
        let originalDirectory = AppGroup.testingDataDirectory
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-missing-\(UUID().uuidString)", isDirectory: true)
        AppGroup.testingDataDirectory = missing
        defer { AppGroup.testingDataDirectory = originalDirectory }

        let clock = LamportClock(initial: 7, crossProcessLamportFile: true)
        XCTAssertEqual(clock.tick(), 7)
        XCTAssertEqual(clock.observe(remote: 100), 7)
        XCTAssertEqual(clock.value, 7)
        XCTAssertFalse(SyncInfra.persistLamportCounter(50))
    }

    func testPersistLamportCounterNeverMovesBackward() {
        XCTAssertTrue(SyncInfra.persistLamportCounter(10))
        XCTAssertTrue(SyncInfra.persistLamportCounter(3))
        XCTAssertEqual(SyncInfra.restoreLamportCounter(), 10)
    }

    // MARK: - 5. LingxiSettings 缓存指纹与跨进程读改写

    func testSettingsLoadDetectsExternalFileChangeWithoutInvalidateCache() throws {
        var initial = LingxiSettings()
        initial.inputScheme = .xiaohe
        XCTAssertTrue(initial.save(notify: false))
        XCTAssertEqual(LingxiSettings.load().inputScheme, .xiaohe)

        var external = initial
        external.inputScheme = .wubi86
        external.translateTargetLang = "日本語テスト"
        XCTAssertTrue(AppGroup.writeJSON(external, to: "lingxi_settings.json"))

        let reloaded = LingxiSettings.load()
        XCTAssertEqual(reloaded.inputScheme, .wubi86, "cache must check file stamp instead of trusting 6s window")
        XCTAssertEqual(reloaded.translateTargetLang, "日本語テスト")
    }

    func testConcurrentSettingsMutatePreservesBothWritersFields() {
        var base = LingxiSettings()
        base.inputScheme = .quanpin
        base.translateTargetLang = "英文"
        XCTAssertTrue(base.save(notify: false))

        let lock = NSLock()
        var results: [Bool] = []
        let group = DispatchGroup()
        for index in 0..<2 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let ok: Bool
                if index == 0 {
                    ok = LingxiSettings.mutate(notify: false) { $0.inputScheme = .xiaohe }
                } else {
                    ok = LingxiSettings.mutate(notify: false) {
                        $0.incognitoModeEnabled = true
                        $0.translateTargetLang = "中文"
                    }
                }
                lock.lock()
                results.append(ok)
                lock.unlock()
                group.leave()
            }
        }
        let waitResult = group.wait(timeout: .now() + 10)
        switch waitResult {
        case .success:
            break
        case .timedOut:
            XCTFail("concurrent mutate timed out")
            return
        }
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { $0 })

        let final = LingxiSettings.load(force: true)
        XCTAssertEqual(final.inputScheme, .xiaohe)
        XCTAssertTrue(final.incognitoModeEnabled)
        XCTAssertEqual(final.translateTargetLang, "中文")
    }
}
