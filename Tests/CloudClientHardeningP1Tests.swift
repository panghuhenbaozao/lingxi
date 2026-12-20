import Foundation
import XCTest

/// P1-5 / P1-9：云端传输幂等键、非幂等重试保护、数据导出与本地加密账号库加固回归测试。
final class CloudClientHardeningP1Tests: PrivacyIsolatedTestCase {
    private func makeClient(
        session: URLSession,
        auth: AuthSession?,
        apiKey: String? = nil,
        localOnly: Bool = false
    ) -> CloudBackendClient {
        var cfg = CloudBackendConfig()
        cfg.serverBaseURL = "https://127.0.0.1:9"
        cfg.userID = auth?.userID ?? ""
        cfg.email = "p1@lingxi.test"
        cfg.isLocalOnlyAccount = localOnly
        return CloudBackendClient(urlSession: session, configuration: cfg, apiKey: apiKey, authSession: auth)
    }

    private func resetSpy() {
        PrivacySpyURLProtocol.reset()
        NetworkAuditTracker.reset()
    }

    private func makeSession() -> AuthSession {
        AuthSession(userID: "u1", accessToken: "old-access", refreshToken: "old-refresh",
                    accessExpiry: Date().addingTimeInterval(3600))
    }

    /// 当前请求仍按调用 startLoading 时捕获的状态响应；随后把静态响应切换为 nextBody。
    private final class OneShotResponseSwitch {
        private let lock = NSLock()
        private var switched = false
        private let nextBody: String

        init(nextBody: String) { self.nextBody = nextBody }

        func fire() {
            lock.lock()
            defer { lock.unlock() }
            guard !switched else { return }
            switched = true
            PrivacySpyURLProtocol.respond(status: 200, body: nextBody) {}
        }
    }

    // MARK: - P1-5 transport / idempotency

    func testIdempotencyKeyStableAcross401RefreshRetryForProtectedPOST() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetSpy() }
        resetSpy()
        try setIncognito(false)
        let refreshBody = """
        {"userID":"u1","accessToken":"new-access","refreshToken":"new-refresh","accessExpiry":\(Date().addingTimeInterval(3600).timeIntervalSince1970)}
        """
        let switcher = OneShotResponseSwitch(nextBody: refreshBody)
        PrivacySpyURLProtocol.respond(status: 401, body: "{\"error\":{\"message\":\"expired\"}}") {
            switcher.fire()
        }
        let client = makeClient(session: session, auth: makeSession())
        let result = try await client.requestJSON(
            method: "POST",
            path: "/api/v1/analytics/typing-events",
            body: ["events": []],
            requireAuth: true
        )
        XCTAssertFalse(result.isEmpty)
        let requests = PrivacySpyURLProtocol.capturedRequests
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/api/v1/analytics/typing-events",
            "/api/v1/auth/refresh",
            "/api/v1/analytics/typing-events"
        ])
        let firstKey = try XCTUnwrap(requests[0].value(forHTTPHeaderField: "Idempotency-Key"))
        let replayKey = try XCTUnwrap(requests[2].value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertEqual(firstKey, replayKey, "401 刷新后的重放必须复用同一 Idempotency-Key")
        XCTAssertNotNil(firstKey.range(of: "^[a-f0-9]{32}$", options: .regularExpression))
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Idempotency-Key"), "refresh 路由不携带幂等键")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer new-access")
    }

    func testNoIdempotencyKeyForReadOnlyLogoutAndLocalOnlyFlows() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetSpy() }
        try setIncognito(false)
        let client = makeClient(session: session, auth: makeSession())

        resetSpy()
        PrivacySpyURLProtocol.respond(status: 200, body: "{}") {}
        _ = try await client.requestJSON(method: "GET", path: "/api/v1/analytics/habits", body: nil, requireAuth: true)
        _ = try await client.requestJSON(method: "POST", path: "/api/v1/auth/logout", body: [:],
                                         requireAuth: true, allowRetryOn401: false, skipRefresh: true)
        let captured = PrivacySpyURLProtocol.capturedRequests
        XCTAssertEqual(captured.count, 2)
        XCTAssertNil(captured[0].value(forHTTPHeaderField: "Idempotency-Key"), "GET 不携带幂等键")
        XCTAssertNil(captured[1].value(forHTTPHeaderField: "Idempotency-Key"), "logout 不携带幂等键")

        // 非幂等且无幂等键的请求收到 401 时不得自动刷新或重放
        resetSpy()
        PrivacySpyURLProtocol.respond(status: 401, body: "{\"error\":{\"message\":\"unauthorized\"}}") {}
        do {
            _ = try await client.requestJSON(method: "PATCH", path: "/api/v1/me", body: ["username": "x"], requireAuth: true)
            XCTFail("应抛出 unauthorized")
        } catch let error as CloudBackendError {
            guard case .unauthorized = error else { XCTFail("应为 unauthorized：\(error)"); return }
        }
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 1, "无幂等键的非幂等请求不得自动刷新重放")

        // 纯本机离线档案：导出直接返回空且零出网；请求不携带 Idempotency-Key
        resetSpy()
        let localAuth = AuthSession(userID: "local-u", accessToken: "lx_local_abc",
                                    refreshToken: "lx_local_ref_abc", accessExpiry: Date().addingTimeInterval(3600))
        let localClient = makeClient(session: session, auth: localAuth, localOnly: true)
        XCTAssertFalse(localClient.isRealCloudAuthenticated)
        let emptyExport = try await localClient.exportCloudAccountData()
        XCTAssertTrue(emptyExport.isEmpty)
        XCTAssertEqual(PrivacySpyURLProtocol.capturedCount, 0)
        PrivacySpyURLProtocol.respond(status: 200, body: "{}") {}
        _ = try await localClient.requestJSON(method: "POST", path: "/api/v1/analytics/typing-events",
                                              body: ["events": []], requireAuth: true)
        let localRequest = try XCTUnwrap(PrivacySpyURLProtocol.capturedRequests.last)
        XCTAssertNil(localRequest.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertNil(localRequest.value(forHTTPHeaderField: "Authorization"))
    }

    func testIdempotencyConflict409SurfacesServerMessage() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetSpy() }
        resetSpy()
        try setIncognito(false)
        PrivacySpyURLProtocol.respond(
            status: 409,
            body: "{\"error\":{\"code\":\"IDEMPOTENCY_CONFLICT\",\"message\":\"幂等键内容冲突\"}}"
        ) {}
        let client = makeClient(session: session, auth: makeSession())
        do {
            _ = try await client.requestJSON(method: "POST", path: "/api/v1/compliance/consent",
                                             body: ["scope": "typing_analytics", "granted": false], requireAuth: true)
            XCTFail("409 应抛出错误")
        } catch let error as CloudBackendError {
            guard case .serverError(let message) = error else { XCTFail("应为 serverError：\(error)"); return }
            XCTAssertEqual(message, "幂等键内容冲突")
        }
        let request = try XCTUnwrap(PrivacySpyURLProtocol.capturedRequests.first)
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testCloudIdempotencyPolicyPureHelpers() {
        XCTAssertTrue(CloudIdempotency.isIdempotentMethod("GET"))
        XCTAssertTrue(CloudIdempotency.isIdempotentMethod("get"))
        XCTAssertFalse(CloudIdempotency.isIdempotentMethod("POST"))
        XCTAssertFalse(CloudIdempotency.isIdempotentMethod("DELETE"))
        for path in CloudIdempotency.protectedMutationPaths {
            XCTAssertTrue(CloudIdempotency.requiresIdempotencyKey(method: "POST", path: path, requireAuth: true))
            XCTAssertFalse(CloudIdempotency.requiresIdempotencyKey(method: "POST", path: path, requireAuth: false))
        }
        XCTAssertFalse(CloudIdempotency.requiresIdempotencyKey(method: "POST", path: "/api/v1/auth/logout", requireAuth: true))
        XCTAssertFalse(CloudIdempotency.requiresIdempotencyKey(method: "POST", path: "/api/v1/sync/push", requireAuth: true))
        let key = CloudIdempotency.generateKey()
        XCTAssertNotNil(key.range(of: "^[a-f0-9]{32}$", options: .regularExpression))
        XCTAssertEqual(
            CloudIdempotency.idempotencyKey(method: "POST", path: "/api/v1/compliance/consent",
                                            requireAuth: true, proposed: "reused-key-123456"),
            "reused-key-123456"
        )
        XCTAssertTrue(CloudIdempotency.isGuaranteedPreSendFailure(URLError(.cannotConnectToHost)))
        XCTAssertTrue(CloudIdempotency.isGuaranteedPreSendFailure(URLError(.notConnectedToInternet)))
        XCTAssertFalse(CloudIdempotency.isGuaranteedPreSendFailure(URLError(.timedOut)))
        XCTAssertFalse(CloudIdempotency.isGuaranteedPreSendFailure(URLError(.networkConnectionLost)))
        XCTAssertTrue(CloudIdempotency.isGuaranteedPreSendFailure(
            ChinaDirectTransportError(message: "x", failedBeforeSendingRequest: true)))
        XCTAssertFalse(CloudIdempotency.isGuaranteedPreSendFailure(
            ChinaDirectTransportError(message: "x", failedBeforeSendingRequest: false)))
    }

    // MARK: - P1-9 export

    func testCloudExportFetchesComplianceEndpointForRealCloudSession() async throws {
        let session = PrivacySpyURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); resetSpy() }
        resetSpy()
        try setIncognito(false)
        PrivacySpyURLProtocol.respond(
            status: 200,
            body: "{\"format\":\"LINGXI-GDPR-PORTABLE-EXPORT\",\"account\":{\"userID\":\"u1\"}}"
        ) {}
        let client = makeClient(session: session, auth: makeSession())
        let data = try await client.exportCloudAccountData()
        XCTAssertEqual(data["format"] as? String, "LINGXI-GDPR-PORTABLE-EXPORT")
        let request = try XCTUnwrap(PrivacySpyURLProtocol.capturedRequests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/compliance/export")
        XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
    }

    // MARK: - P1-9 local vault

    func testLocalAccountVaultPBKDF2RegisterAuthenticateMigrateAndRemove() throws {
        LocalAccountVault.removeAll()
        defer { LocalAccountVault.removeAll() }
        let rec = try LocalAccountVault.register(email: "vault@lingxi.test", username: "Vault", password: "secret123")
        XCTAssertEqual(rec.hashAlgorithm, LocalAccountVault.pbkdf2Algorithm)
        XCTAssertEqual(rec.passwordHash.count, 64)
        XCTAssertEqual(rec.passwordHash, LocalAccountVault.pbkdf2Hash(password: "secret123", salt: rec.passwordSalt))
        XCTAssertNotEqual(rec.passwordHash, LocalAccountVault.legacySHA256Hash(password: "secret123", salt: rec.passwordSalt))
        XCTAssertTrue(LocalAccountVault.verifyPassword("secret123", record: rec))
        XCTAssertFalse(LocalAccountVault.verifyPassword("wrong-pass", record: rec))
        let authed = try LocalAccountVault.authenticate(account: "vault@lingxi.test", password: "secret123")
        XCTAssertEqual(authed.userID, rec.userID)
        XCTAssertThrowsError(try LocalAccountVault.authenticate(account: "vault@lingxi.test", password: "wrong-pass"))

        // 旧版单次 SHA-256 记录（无 hashAlgorithm 字段）验证后自动迁移为 PBKDF2 并更换随机盐
        let legacySalt = "legacy-salt"
        let legacy = LocalAccountVault.Record(
            userID: "local-legacy",
            email: "legacy@lingxi.test",
            username: "Legacy",
            passwordSalt: legacySalt,
            passwordHash: LocalAccountVault.legacySHA256Hash(password: "oldpass123", salt: legacySalt),
            e2eeSalt: "legacy-e2ee",
            createdAt: Date(),
            hashAlgorithm: nil
        )
        XCTAssertNil(legacy.hashAlgorithm)
        XCTAssertTrue(AppGroup.writeJSON([legacy], to: LocalAccountVault.fileName, protected: true))
        let migrated = try LocalAccountVault.authenticate(account: "legacy@lingxi.test", password: "oldpass123")
        XCTAssertEqual(migrated.hashAlgorithm, LocalAccountVault.pbkdf2Algorithm)
        XCTAssertNotEqual(migrated.passwordSalt, legacySalt)
        XCTAssertEqual(migrated.passwordHash, LocalAccountVault.pbkdf2Hash(password: "oldpass123", salt: migrated.passwordSalt))
        let persisted = LocalAccountVault.loadAll()
        XCTAssertEqual(persisted.count, 1)
        XCTAssertEqual(persisted.first?.hashAlgorithm, LocalAccountVault.pbkdf2Algorithm)
        XCTAssertEqual(persisted.first?.passwordHash, migrated.passwordHash)
        XCTAssertEqual(
            try LocalAccountVault.authenticate(account: "legacy@lingxi.test", password: "oldpass123").userID,
            "local-legacy"
        )

        let second = try LocalAccountVault.register(email: "second@lingxi.test", username: "Second", password: "secret456")
        XCTAssertEqual(LocalAccountVault.loadAll().count, 2)
        LocalAccountVault.remove(email: "LEGACY@LINGXI.TEST")
        XCTAssertEqual(LocalAccountVault.loadAll().map(\.email), [second.email])
        LocalAccountVault.removeAll()
        XCTAssertTrue(LocalAccountVault.loadAll().isEmpty)
    }

    // MARK: - P1-5 typing/AI payload eventID

    func testPendingHabitPayloadsGetStableEventIDs() throws {
        TypingHabitTracker.shared.clearAllLocalHabits()
        defer { TypingHabitTracker.shared.clearAllLocalHabits() }
        let legacyEvents = """
        [{"startedAt":1760000000,"durationSeconds":12,"committedChars":8,"committedWords":2,"deleteCount":0,"undoLearnCount":0,"glideWords":0,"typoCorrectedCount":0,"aiInvocations":0,"translateChars":0,"schemeID":"quanpin","layoutID":"qwerty26","activeHour":10,"deviceID":"legacy-dev","confusionCounts":{}}]
        """
        try Data(legacyEvents.utf8).write(to: AppGroup.fileURL("lingxi_habit_events_pending.json"))
        let first = TypingHabitTracker.shared.pendingEventsWithStableEventIDs()
        XCTAssertEqual(first.count, 1)
        let assigned = try XCTUnwrap(first.first?.eventID)
        XCTAssertEqual(assigned.count, 32)
        let second = TypingHabitTracker.shared.pendingEventsWithStableEventIDs()
        XCTAssertEqual(second.first?.eventID, assigned, "重复读取必须复用同一 eventID")
        let encoded = try JSONEncoder().encode(second)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(json.contains("\"eventID\":\"\(assigned)\""))
        let freshA = TypingHabitEventPayload(durationSeconds: 10, committedChars: 5, committedWords: 1)
        let freshB = TypingHabitEventPayload(durationSeconds: 10, committedChars: 5, committedWords: 1)
        XCTAssertNotNil(freshA.eventID)
        XCTAssertNotEqual(freshA.eventID, freshB.eventID)

        let legacyAI = """
        [{"feature":"polish","provider":"gemini","targetLang":"英文","formalTone":false,"inputChars":10,"outputChars":20,"latencyMs":100,"createdAt":1760000000}]
        """
        try Data(legacyAI.utf8).write(to: AppGroup.fileURL("lingxi_ai_usage_pending.json"))
        let aiFirst = TypingHabitTracker.shared.pendingAILogsWithStableEventIDs()
        let aiID = try XCTUnwrap(aiFirst.first?.eventID)
        XCTAssertEqual(TypingHabitTracker.shared.pendingAILogsWithStableEventIDs().first?.eventID, aiID)
    }
}
