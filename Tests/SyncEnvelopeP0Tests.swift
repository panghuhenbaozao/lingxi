import CryptoKit
import Foundation
import XCTest

/// P0-2：同步主密钥 fail-closed、LXE2 封装、显式历史 LXE1 迁移与恢复密钥往返。
final class SyncEnvelopeP0Tests: PrivacyIsolatedTestCase {
    private let salt = "0123456789abcdef0123456789abcdef"
    private let userID = "p0-2-user"
    private let masterSecret = Data((0..<32).map { UInt8(($0 * 7 + 3) & 0xFF) })

    private func makeCipher(master: Data?) -> SyncEnvelopeCipher {
        SyncEnvelopeCipher(masterSecret: master, e2eeSalt: salt, userID: userID)
    }

    private func legacyKeyMaterial() -> Data {
        Data((salt + "|" + userID).utf8)
    }

    private func legacyPayload(_ plaintext: Data) throws -> Data {
        let key = SyncCrypto.deriveSyncKey(from: legacyKeyMaterial())
        return SyncEnvelopeCipher.legacyMagicHeader + (try SyncCrypto.seal(plaintext, key: key))
    }

    private func makeTestingClient(
        session: URLSession,
        apiKey: String? = nil,
        masterSecret: Data? = nil
    ) -> CloudBackendClient {
        var cfg = CloudBackendConfig()
        cfg.serverBaseURL = "https://127.0.0.1:9"
        cfg.userID = userID
        cfg.email = "p02@lingxi.test"
        cfg.e2eeSalt = salt
        cfg.isLocalOnlyAccount = false
        let auth = AuthSession(
            userID: userID,
            accessToken: "p0-2-access",
            refreshToken: "p0-2-refresh",
            accessExpiry: Date().addingTimeInterval(3600)
        )
        return CloudBackendClient(
            urlSession: session,
            configuration: cfg,
            apiKey: apiKey,
            authSession: auth,
            masterSecret: masterSecret
        )
    }

    // MARK: 1. 无主密钥 fail closed，绝不回退 LXE1 或服务端可见材料

    func testSealWithoutMasterSecretThrowsAndNeverFallsBackToLXE1() {
        let cipher = makeCipher(master: nil)
        XCTAssertFalse(cipher.hasMasterSecret)
        XCTAssertNil(cipher.masterSecret)
        for plain in [Data("secret value".utf8), Data("LXE1payload".utf8), Data("LXE2payload".utf8), Data()] {
            do {
                let sealed = try cipher.seal(plain)
                XCTFail("无客户端主密钥时不得封装上传，实际得到 \(sealed.count) 字节")
            } catch let error as CloudBackendError {
                guard case .badRequest(let message) = error else {
                    XCTFail("应抛出 badRequest，实际为 \(error)")
                    return
                }
                XCTAssertEqual(message, SyncEnvelopeCipher.missingMasterSecretMessage)
                XCTAssertTrue(message.contains("同步主密钥"))
            } catch {
                XCTFail("非预期错误：\(error)")
            }
        }
        XCTAssertNil(makeCipher(master: Data()).sealOrNil(Data("x".utf8)), "空主密钥同样视为未配置")
    }

    func testPushWithoutMasterSecretThrowsBeforeAnyNetworkUpload() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); PrivacySpyURLProtocol.reset() }
        PrivacySpyURLProtocol.reset()
        try setIncognito(false)
        // 同时提供 e2eeSalt/userID 与 API Key：旧实现会借此回退派生 LXE1，P0-2 必须拒绝。
        let client = makeTestingClient(
            session: session,
            apiKey: "lx_live_legacy_fallback_should_not_be_used",
            masterSecret: nil
        )
        XCTAssertFalse(client.isSyncKeyConfigured)
        XCTAssertEqual(client.syncKeyStatus, .notConfigured)

        let change = SyncChange(
            namespace: .settings,
            key: "main",
            ciphertext: Data("{\"word\":\"sensitive\"}".utf8),
            lamportTS: 1,
            deviceID: "test-device",
            tombstone: false
        )
        do {
            _ = try await client.push([change])
            XCTFail("无主密钥时 push 必须 fail closed")
        } catch let error as CloudBackendError {
            guard case .badRequest(let message) = error else {
                XCTFail("应抛出 badRequest，实际为 \(error)")
                return
            }
            XCTAssertEqual(message, SyncEnvelopeCipher.missingMasterSecretMessage)
        }
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 0, "fail closed 必须在任何出网请求前抛错")
        XCTAssertThrowsError(try client.sealPayloadStrictly(change.ciphertext))
    }

    func testPureTombstonePushWithoutMasterSecretKeepsLegacyBehavior() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); PrivacySpyURLProtocol.reset() }
        PrivacySpyURLProtocol.reset()
        try setIncognito(false)
        PrivacySpyURLProtocol.respond(status: 200, body: "{\"accepted\":1,\"conflicts\":[]}") {}
        let client = makeTestingClient(session: session, masterSecret: nil)
        let tombstone = SyncChange(
            namespace: .settings,
            key: "main",
            ciphertext: Data([0x01, 0x02]),
            lamportTS: 2,
            deviceID: "test-device",
            tombstone: true
        )
        let conflicts = try await client.push([tombstone])
        XCTAssertTrue(conflicts.isEmpty)
        XCTAssertEqual(PrivacySpyURLProtocol.capturedRequests.filter { $0.url?.path == "/api/v1/sync/push" }.count, 1)
    }

    // MARK: 2. LXE2 往返与魔数头明文不透传

    func testLXE2RoundtripWithClientMasterSecret() throws {
        let cipher = makeCipher(master: masterSecret)
        XCTAssertTrue(cipher.hasMasterSecret)
        let plain = Data("{\"lexicon\":\"灵犀输入法 P0-2 内容保密\"}".utf8)
        let sealed = try cipher.seal(plain)
        XCTAssertTrue(sealed.starts(with: SyncEnvelopeCipher.v2MagicHeader))
        XCTAssertFalse(sealed.dropFirst(4).starts(with: plain), "密文体不得包含明文")
        XCTAssertEqual(cipher.open(sealed), plain)

        // 不同主密钥、不同账号盐或不同用户 ID 均无法解密
        let wrongKey = makeCipher(master: Data(repeating: 0xAB, count: 32))
        XCTAssertNil(wrongKey.open(sealed))
        let wrongSalt = SyncEnvelopeCipher(masterSecret: masterSecret, e2eeSalt: "other-salt", userID: userID)
        XCTAssertNil(wrongSalt.open(sealed))
        let wrongUser = SyncEnvelopeCipher(masterSecret: masterSecret, e2eeSalt: salt, userID: "other-user")
        XCTAssertNil(wrongUser.open(sealed))

        // 篡改密文必须认证失败
        var tampered = sealed
        tampered[tampered.count - 1] ^= 0xFF
        XCTAssertNil(cipher.open(tampered))
    }

    func testPlaintextStartingWithMagicHeadersIsAlwaysSealed() throws {
        let cipher = makeCipher(master: masterSecret)
        let samples: [Data] = [
            Data("LXE1".utf8),
            Data("LXE2".utf8),
            Data("LXE1not-really-legacy".utf8),
            Data("LXE2not-really-v2-so-do-not-passthrough".utf8),
            Data([0x00]),
            Data()
        ]
        for sample in samples {
            let sealed = try cipher.seal(sample)
            XCTAssertNotEqual(sealed, sample, "明文即使以 LXE1/LXE2 开头也不得原样透传")
            XCTAssertTrue(sealed.starts(with: SyncEnvelopeCipher.v2MagicHeader))
            XCTAssertGreaterThan(sealed.count, SyncEnvelopeCipher.v2MagicHeader.count)
            XCTAssertEqual(cipher.open(sealed), sample)
        }
    }

    // MARK: 3. 正常打开拒绝 LXE1 / 无头明文 / 未知格式

    func testNormalOpenRejectsHeaderlessLegacyAndUnknownPayloads() throws {
        let cipher = makeCipher(master: masterSecret)
        let legacy = try legacyPayload(Data("legacy plaintext".utf8))
        let headerless = Data("{\"plain\":\"uploaded by old buggy client\"}".utf8)
        let unknown = Data("LXE3".utf8) + Data(repeating: 0x11, count: 32)
        let empty = Data()
        XCTAssertNil(cipher.open(legacy), "正常读取不得用旧服务端可见材料解密 LXE1")
        XCTAssertNil(cipher.open(headerless), "无头明文不得当明文接受")
        XCTAssertNil(cipher.open(unknown))
        XCTAssertNil(cipher.open(empty))
        XCTAssertNil(cipher.open(SyncEnvelopeCipher.v2MagicHeader), "仅魔数头无密文必须返回 nil")

        // 没有主密钥时，即使载荷是合法 LXE2 也必须失败
        let sealed = try cipher.seal(Data("hello".utf8))
        XCTAssertNil(makeCipher(master: nil).open(sealed))
    }

    // MARK: 4. 显式历史 LXE1 迁移路径

    func testLegacyMigrationAPIisDisabledByDefault() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); PrivacySpyURLProtocol.reset() }
        PrivacySpyURLProtocol.reset()
        try setIncognito(false)
        let client = makeTestingClient(session: session, masterSecret: masterSecret)
        do {
            _ = try await client.migrateLegacyLXE1Records(namespaces: [.settings])
            XCTFail("未显式开启 allowLegacyRead 时迁移必须拒绝")
        } catch let error as CloudBackendError {
            guard case .badRequest(let message) = error else {
                XCTFail("应抛出 badRequest，实际为 \(error)")
                return
            }
            XCTAssertTrue(message.contains("allowLegacyRead"))
        }
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 0, "默认关闭的迁移不得发起读取请求")
    }

    func testExplicitLegacyMigrationPlanReadsLXE1AndResealsAsLXE2() throws {
        let cipher = makeCipher(master: masterSecret)
        let legacyPlain = Data("legacy record payload".utf8)
        let legacyRecord = SyncLegacyMigration.RawRecord(
            namespace: .settings,
            key: "main",
            ciphertext: try legacyPayload(legacyPlain),
            lamportTS: 41,
            deviceID: "old-device",
            tombstone: false,
            schemaVersion: 2
        )
        let alreadyV2 = SyncLegacyMigration.RawRecord(
            namespace: .settings,
            key: "theme/main",
            ciphertext: try cipher.seal(Data("v2".utf8)),
            lamportTS: 7,
            deviceID: "new-device",
            tombstone: false,
            schemaVersion: 1
        )
        let tombstone = SyncLegacyMigration.RawRecord(
            namespace: .settings,
            key: "deleted/main",
            ciphertext: try legacyPayload(Data()),
            lamportTS: 8,
            deviceID: "old-device",
            tombstone: true,
            schemaVersion: 1
        )
        let headerless = SyncLegacyMigration.RawRecord(
            namespace: .settings,
            key: "plain/main",
            ciphertext: Data("headerless plaintext".utf8),
            lamportTS: 9,
            deviceID: "old-device",
            tombstone: false,
            schemaVersion: 1
        )
        let corrupted = SyncLegacyMigration.RawRecord(
            namespace: .settings,
            key: "broken/main",
            ciphertext: SyncEnvelopeCipher.legacyMagicHeader + Data(repeating: 0x5A, count: 24),
            lamportTS: 10,
            deviceID: "old-device",
            tombstone: false,
            schemaVersion: 1
        )

        let plan = try SyncLegacyMigration.makeMigrationPlan(
            records: [legacyRecord, alreadyV2, tombstone, headerless, corrupted],
            cipher: cipher,
            legacyKeyMaterial: legacyKeyMaterial(),
            deviceID: "migration-device"
        )
        XCTAssertEqual(plan.scanned, 5)
        XCTAssertEqual(plan.migrated, 1)
        XCTAssertEqual(plan.skippedNonLegacy, 2)
        XCTAssertEqual(plan.failed, 2, "无头明文与损坏 LXE1 只能失败，绝不猜测迁移")
        let migrated = try XCTUnwrap(plan.changes.first)
        XCTAssertEqual(migrated.namespace, .settings)
        XCTAssertEqual(migrated.key, "main")
        XCTAssertFalse(migrated.tombstone)
        XCTAssertEqual(migrated.lamportTS, 42, "迁移记录必须抬高 Lamport 以覆盖旧记录")
        XCTAssertEqual(migrated.deviceID, "migration-device")
        XCTAssertEqual(migrated.schemaVersion, 2)
        XCTAssertTrue(migrated.ciphertext.starts(with: SyncEnvelopeCipher.v2MagicHeader))
        XCTAssertEqual(cipher.open(migrated.ciphertext), legacyPlain)
        // 旧派生材料不能解开重封装后的 LXE2
        XCTAssertNil(cipher.openLegacyLXE1(migrated.ciphertext, legacyKeyMaterial: legacyKeyMaterial()))
        // openLegacyLXE1 只读处理 LXE1，不接受 LXE2 头
        XCTAssertNil(cipher.openLegacyLXE1(alreadyV2.ciphertext, legacyKeyMaterial: legacyKeyMaterial()))

        XCTAssertThrowsError(try SyncLegacyMigration.makeMigrationPlan(
            records: [legacyRecord],
            cipher: makeCipher(master: nil),
            legacyKeyMaterial: legacyKeyMaterial(),
            deviceID: "migration-device"
        ))
    }

    func testExplicitLegacyMigrationEndpointReadsThenResealsAsLXE2() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); PrivacySpyURLProtocol.reset() }
        PrivacySpyURLProtocol.reset()
        try setIncognito(false)
        let legacyPlain = Data("legacy endpoint payload".utf8)
        let legacyB64 = try legacyPayload(legacyPlain).base64EncodedString()
        let pullBody = """
        {"changes":[{"namespace":"settings","key":"main","ciphertext":"\(legacyB64)","lamportTS":5,"deviceID":"old-device","tombstone":false,"schemaVersion":1}],"nextCursor":12,"hasMore":false}
        """
        PrivacySpyURLProtocol.respond(status: 200, body: pullBody) {}
        let client = makeTestingClient(session: session, masterSecret: masterSecret)
        let report = try await client.migrateLegacyLXE1Records(allowLegacyRead: true, namespaces: [.settings])
        XCTAssertEqual(report.scanned, 1)
        XCTAssertEqual(report.migrated, 1)
        XCTAssertEqual(report.failed, 0)
        let requests = PrivacySpyURLProtocol.capturedRequests
        XCTAssertEqual(requests.filter { $0.url?.path == "/api/v1/sync/pull" }.count, 1)
        XCTAssertEqual(requests.filter { $0.url?.path == "/api/v1/sync/push" }.count, 1)
    }

    // MARK: 5. 恢复密钥往返与客户端主密钥管理

    func testRecoveryKeyRoundtripAndValidation() throws {
        let secret = SyncMasterKey.generateMasterSecret()
        XCTAssertEqual(secret.count, 32)
        XCTAssertNotEqual(secret, SyncMasterKey.generateMasterSecret())

        let recoveryKey = SyncMasterKey.encodeRecoveryKey(secret)
        XCTAssertTrue(recoveryKey.hasPrefix("LXS1-"))
        XCTAssertEqual(SyncMasterKey.decodeRecoveryKey(recoveryKey), secret)

        // 忽略大小写、空格、换行与连字符
        let messy = recoveryKey.lowercased().replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "lxs1", with: "lxs1\n")
        XCTAssertEqual(SyncMasterKey.decodeRecoveryKey(messy), secret)

        // 非法输入必须拒绝
        XCTAssertNil(SyncMasterKey.decodeRecoveryKey(""))
        XCTAssertNil(SyncMasterKey.decodeRecoveryKey("LXS2-AAAA-BBBB"))
        XCTAssertNil(SyncMasterKey.decodeRecoveryKey("LXS1-AAAA"))
        XCTAssertNil(SyncMasterKey.decodeRecoveryKey("LXS1-" + String(repeating: "0", count: 51) + "8"))
        XCTAssertNil(SyncMasterKey.decodeRecoveryKey(String(repeating: "!", count: 80)))
        XCTAssertThrowsError(try SyncMasterKey.decodeRecoveryKeyThrowing("not-a-key"))
    }

    func testGenerateImportExportRecoveryKeyOnClient() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); PrivacySpyURLProtocol.reset() }
        PrivacySpyURLProtocol.reset()
        try setIncognito(false)
        let client = makeTestingClient(session: session, masterSecret: nil)
        XCTAssertFalse(client.isSyncKeyConfigured)

        let recoveryKey = try await client.generateRandomSyncMasterKey()
        XCTAssertTrue(client.isSyncKeyConfigured)
        XCTAssertEqual(client.exportSyncRecoveryKey(), recoveryKey)
        let generatedSecret = try XCTUnwrap(SyncMasterKey.decodeRecoveryKey(recoveryKey))
        let sealed = try client.sealPayloadStrictly(Data("generated".utf8))
        XCTAssertTrue(sealed.starts(with: SyncEnvelopeCipher.v2MagicHeader))
        XCTAssertEqual(client.openPayloadIfNeeded(sealed), Data("generated".utf8))

        // 在另一台“设备”上导入恢复密钥应用相同的密钥封装
        let other = makeTestingClient(session: session, masterSecret: nil)
        try await other.importSyncMasterKey(recoveryKey: recoveryKey)
        XCTAssertTrue(other.isSyncKeyConfigured)
        XCTAssertEqual(other.exportSyncRecoveryKey(), recoveryKey)
        XCTAssertEqual(other.openPayloadIfNeeded(sealed), Data("generated".utf8))
        let sealedOther = try other.sealPayloadStrictly(Data("from other".utf8))
        XCTAssertEqual(client.openPayloadIfNeeded(sealedOther), Data("from other".utf8))

        // 导入非法恢复密钥必须失败且不覆盖现有主密钥
        do {
            try await client.importSyncMasterKey(recoveryKey: "LXS1-BROKEN")
            XCTFail("非法恢复密钥应被拒绝")
        } catch let error as CloudBackendError {
            guard case .badRequest = error else {
                XCTFail("应抛出 badRequest，实际为 \(error)")
                return
            }
        }
        XCTAssertEqual(client.exportSyncRecoveryKey(), recoveryKey)
        XCTAssertEqual(other.openPayloadIfNeeded(try client.sealPayloadStrictly(Data("still".utf8))), Data("still".utf8))

        // 新导入的随机密钥与当前密钥不同：旧密文不能被新密钥解出
        let freshSecret = SyncMasterKey.generateMasterSecret()
        let freshKey = SyncMasterKey.encodeRecoveryKey(freshSecret)
        try await client.importSyncMasterKey(recoveryKey: freshKey)
        XCTAssertEqual(client.exportSyncRecoveryKey(), freshKey)
        XCTAssertNil(client.openPayloadIfNeeded(sealed))
    }

    func testSignOutPreservesIndependentSyncMasterKeyForSameAccount() async throws {
        let previousCfg = CloudBackendConfig.load()
        defer {
            CloudCredentialStore.clearAll()
            previousCfg.save()
        }
        CloudCredentialStore.clearAll()
        let secret = SyncMasterKey.generateMasterSecret()
        CloudCredentialStore.saveE2EEMasterSecret(secret)
        var cfg = CloudBackendConfig()
        cfg.userID = "acct-preserve-key"
        cfg.email = "preserve@lingxi.test"
        cfg.e2eeSalt = salt
        cfg.syncKeySource = CloudCredentialStore.SyncMasterKeySource.randomRecoveryKey.rawValue
        cfg.syncKeyOwnerUserID = "acct-preserve-key"
        cfg.save()

        let client = CloudBackendClient(timeout: 1)
        await client.signOut()

        XCTAssertEqual(CloudCredentialStore.loadE2EEMasterSecret(), secret, "随机主密钥只有本机一份，普通登出不得销毁")
        let after = CloudBackendConfig.load()
        XCTAssertEqual(after.syncKeySource, CloudCredentialStore.SyncMasterKeySource.randomRecoveryKey.rawValue)
        XCTAssertEqual(after.syncKeyOwnerUserID, "acct-preserve-key")
        XCTAssertEqual(after.userID, "")
        XCTAssertNil(CloudCredentialStore.loadSession())
    }
}

private extension SyncEnvelopeCipher {
    /// 测试辅助：把 seal 的抛出归约为 nil，便于直接断言空主密钥同样被拒绝。
    func sealOrNil(_ plaintext: Data) -> Data? {
        try? seal(plaintext)
    }
}
