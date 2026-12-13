import Foundation
import XCTest

/// 出网闸门（`NetworkSessionGate`）与密码/密钥轮换状态的回归测试。
///
/// 核心不变量：**未授权（无痕 / 未配置）时一个字节都发不出去**，且这件事不依赖调用点自觉记账。
final class NetworkGateTests: XCTestCase {

    private func request(to urlString: String) throws -> URLRequest {
        URLRequest(url: try XCTUnwrap(URL(string: urlString)))
    }

    private func withIncognito(_ enabled: Bool, _ body: () -> Void) {
        let previous = LingxiSettings.load()
        var next = previous
        next.incognitoModeEnabled = enabled
        XCTAssertTrue(next.save())
        defer { _ = previous.save() }
        body()
    }

    private func withIncognitoAsync(_ enabled: Bool, _ body: () async throws -> Void) async throws {
        let previous = LingxiSettings.load()
        var next = previous
        next.incognitoModeEnabled = enabled
        XCTAssertTrue(next.save())
        defer { _ = previous.save() }
        try await body()
    }

    override func setUp() {
        super.setUp()
        NetworkSessionGate.invalidateCachedSessions()
    }

    override func tearDown() {
        NetworkSessionGate.invalidateCachedSessions()
        super.tearDown()
    }

    /// 让 AI 配置处于「已配置」状态，避免断言被无关的未配置分支干扰。
    private func withConfiguredAI(_ body: () -> Void) {
        let previous = AIConfig.load(force: true)
        defer {
            _ = previous.save()
            AIConfig.invalidateCache()
        }
        var next = previous
        next.provider = .openAICompatible
        next.openAIAPIKey = "lingxi-test-key"
        next.geminiAPIKey = "lingxi-test-key"
        XCTAssertTrue(next.save())
        AIConfig.invalidateCache()
        body()
    }

    func testIncognitoBlocksCloudSyncAndRelayAtTheFactory() {
        NetworkAuditTracker.reset()
        defer { NetworkAuditTracker.reset() }

        withIncognito(true) {
            XCTAssertFalse(NetworkSessionGate.authorize(.cloudSync), "无痕模式下云同步必须被拦截")
            XCTAssertFalse(NetworkSessionGate.authorize(.relay), "无痕模式下跨屏接力必须被拦截")
            XCTAssertNil(NetworkSessionGate.makeSession(category: .cloudSync),
                         "无痕模式下工厂必须拒绝建连（fail-closed）")
            XCTAssertNil(NetworkSessionGate.makeSession(category: .relay))
        }
    }

    func testIncognitoBlocksEgressCallsWithClearError() async throws {
        try await withIncognitoAsync(true) {
            do {
                _ = try await NetworkSessionGate.data(
                    for: try request(to: "https://lingxi-ime.pages.dev/api/v1/health"),
                    category: .cloudSync
                )
                XCTFail("无痕模式下不得发出任何云同步请求")
            } catch let gateError as NetworkGateError {
                XCTAssertEqual(gateError, .denied(.cloudSync))
                XCTAssertFalse(gateError.message.isEmpty)
            }
        }
    }

    func testIncognitoBlocksStreamEgressCalls() async throws {
        try await withIncognitoAsync(true) {
            do {
                _ = try await NetworkSessionGate.bytes(
                    for: try request(to: "https://lingxi-ime.pages.dev/api/v1/relay/stream?code=123456"),
                    category: .relay
                )
                XCTFail("无痕模式下不得建立接力推流连接")
            } catch let gateError as NetworkGateError {
                XCTAssertEqual(gateError, .denied(.relay))
            }
        }
    }

    func testSecureFieldBlocksLoopbackButNotIncognito() {
        // 本机回环不离开设备，因此无痕下放行（语音输入本身要能工作）；
        // 但密码/安全输入框内必须拒绝。
        withIncognito(true) {
            XCTAssertTrue(NetworkSessionGate.authorize(.voiceLocal),
                          "本机回环不属于外网出网，无痕下应放行")
            XCTAssertFalse(NetworkSessionGate.authorize(.voiceLocal, isSecureField: true),
                           "密码框内必须拒绝本机回环")
        }
    }

    func testUserInitiatedAIStillAllowedInIncognitoWhenConfigured() {
        withConfiguredAI {
            withIncognito(true) {
                XCTAssertTrue(NetworkSessionGate.authorize(.ai),
                              "用户主动发起的 AI 请求在无痕下仍应放行（与 PrivacyGate 既有裁决一致）")
            }
        }
    }

    func testCloudSyncAllowedWhenNotIncognito() {
        withIncognito(false) {
            XCTAssertTrue(NetworkSessionGate.authorize(.cloudSync))
            XCTAssertNotNil(NetworkSessionGate.makeSession(category: .cloudSync))
        }
    }

    func testGateCountsOnlyAuthorizedEgress() {
        NetworkAuditTracker.reset()
        defer { NetworkAuditTracker.reset() }

        withIncognito(true) {
            _ = NetworkSessionGate.makeSession(category: .cloudSync)
            _ = NetworkSessionGate.makeSession(category: .relay)
        }
        XCTAssertEqual(NetworkAuditTracker.snapshot().totalExternalCount, 0,
                       "被拦截的出网不得计入外网计数（计数必须与实际发出的请求一致）")

        withIncognito(false) {
            _ = NetworkSessionGate.makeSession(category: .cloudSync)
        }
        XCTAssertEqual(NetworkAuditTracker.snapshot().totalExternalCount, 1,
                       "放行的出网必须计入外网计数")
    }

    func testCachedSessionInvalidatedWhenAuthorizationChanges() {
        NetworkAuditTracker.reset()
        defer {
            NetworkSessionGate.invalidateCachedSessions()
            NetworkAuditTracker.reset()
        }

        withIncognito(false) {
            let first = NetworkSessionGate.makeSession(category: .cloudSync)
            XCTAssertNotNil(first)
            // 授权状态未变时应复用同一个会话（复用 HTTP/2 与 TLS）。
            XCTAssertEqual(NetworkSessionGate.makeSession(category: .cloudSync)?.configuration,
                           first?.configuration)

            // 切到无痕后，缓存里那个会话绝不能再被交出去。
            withIncognito(true) {
                XCTAssertNil(NetworkSessionGate.makeSession(category: .cloudSync),
                             "授权变化后不得复用改变量之前建好的会话")
            }
        }
    }

    // MARK: - 密码 / 密钥轮换状态

    func testRotationStateRoundTripsAndTracksInProgress() throws {
        let secret = Data((0..<32).map { _ in UInt8(200) })
        let state = CloudKeyRotationState(
            phase: .awaitingReEncrypt,
            previousSalt: "old-salt",
            previousMasterSecretB64: secret.base64EncodedString(),
            newSalt: "new-salt",
            newMasterSecretB64: Data((0..<32).map { _ in UInt8(7) }).base64EncodedString()
        )
        XCTAssertTrue(state.isInProgress)
        XCTAssertEqual(state.previousSalt, "old-salt")
        XCTAssertEqual(state.newSalt, "new-salt")
        XCTAssertEqual(state.previousMasterSecret, secret, "旧密钥必须能完整还原（确认成功前不丢）")
        XCTAssertEqual(state.newMasterSecret?.count, 32)

        XCTAssertTrue(CloudKeyRotationState.save(state))
        defer { CloudKeyRotationState.clear() }

        let loaded = try XCTUnwrap(CloudKeyRotationState.load())
        XCTAssertEqual(loaded, state)
        XCTAssertTrue(loaded.isInProgress)
    }

    func testCompletedOrFailedPhaseIsNotInProgress() {
        let completed = CloudKeyRotationState(phase: .completed, previousSalt: "a",
                                              previousMasterSecretB64: nil, newSalt: "b",
                                              newMasterSecretB64: nil)
        let failed = CloudKeyRotationState(phase: .failed, previousSalt: "a",
                                           previousMasterSecretB64: nil, newSalt: "b",
                                           newMasterSecretB64: nil)
        XCTAssertFalse(completed.isInProgress)
        XCTAssertFalse(failed.isInProgress)
    }

    func testRotationStateFileIsClearedOnCommit() {
        XCTAssertTrue(CloudKeyRotationState.save(
            CloudKeyRotationState(phase: .awaitingVerify, previousSalt: "a",
                                  previousMasterSecretB64: nil, newSalt: "b",
                                  newMasterSecretB64: nil)
        ))
        XCTAssertNotNil(CloudKeyRotationState.load())

        CloudKeyRotationState.clear()
        XCTAssertNil(CloudKeyRotationState.load(), "提交后状态文件必须被清空，旧密钥才不再需要")
    }
}
