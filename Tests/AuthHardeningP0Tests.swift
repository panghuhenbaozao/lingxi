import Foundation
import XCTest

/// P0-6 / P0-7 Swift 客户端认证加固回归：
/// PKCE S256、回调仅接受一次性授权码 + state、兑换响应绑定校验、硬件密钥挑战消息。
final class AuthHardeningP0Tests: PrivacyIsolatedTestCase {
    private let validState = String(repeating: "A", count: 43)
    private let validCode = String(repeating: "B", count: 43)
    private let validDeviceID = "ios-test-device-01"

    private func pending(
        state: String? = nil,
        codeVerifier: String? = nil,
        createdAt: Date = Date()
    ) -> AuthHardening.PendingPasskeyAuth {
        AuthHardening.PendingPasskeyAuth(
            state: state ?? validState,
            codeVerifier: codeVerifier ?? AuthHardening.makeCodeVerifier(),
            deviceID: validDeviceID,
            baseURL: CloudBackendConfig.defaultCloudServerURL,
            createdAt: createdAt
        )
    }

    private func assertBadRequest(
        _ expression: @autoclosure () throws -> Any,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), message, file: file, line: line) { error in
            guard let backendError = error as? CloudBackendError, case .badRequest = backendError else {
                return XCTFail("期望 badRequest，实际：\(error)", file: file, line: line)
            }
        }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        CloudCredentialStore.clearAll()
    }

    override func tearDownWithError() throws {
        CloudCredentialStore.clearAll()
        try super.tearDownWithError()
    }

    // MARK: - PKCE (RFC 7636 附录 B 已知向量)

    func testPKCEKnownVectorAndRandomFormats() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(
            AuthHardening.codeChallenge(for: verifier),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
        for _ in 0..<8 {
            let state = AuthHardening.makeState()
            let generatedVerifier = AuthHardening.makeCodeVerifier()
            XCTAssertEqual(state.count, 43)
            XCTAssertEqual(generatedVerifier.count, 43)
            XCTAssertTrue(AuthHardening.isValidState(state))
            XCTAssertTrue(AuthHardening.isValidCodeVerifier(generatedVerifier))
            XCTAssertTrue(AuthHardening.isValidAuthCode(AuthHardening.codeChallenge(for: generatedVerifier)))
            XCTAssertFalse(state.contains("="))
            XCTAssertFalse(generatedVerifier.contains("="))
        }
        XCTAssertNotEqual(AuthHardening.makeState(), AuthHardening.makeState())
        XCTAssertNotEqual(AuthHardening.makeCodeVerifier(), AuthHardening.makeCodeVerifier())
        XCTAssertEqual(AuthHardening.codeChallenge(for: verifier).count, 43)
    }

    func testRegexValidatorsMatchBackendContract() {
        XCTAssertTrue(AuthHardening.isValidState(validState))
        XCTAssertFalse(AuthHardening.isValidState(String(repeating: "A", count: 31)))
        XCTAssertFalse(AuthHardening.isValidState(String(repeating: "A", count: 65)))
        XCTAssertFalse(AuthHardening.isValidState(validState + "!"))
        XCTAssertFalse(AuthHardening.isValidState(""))
        XCTAssertTrue(AuthHardening.isValidAuthCode(validCode))
        XCTAssertFalse(AuthHardening.isValidAuthCode(String(repeating: "B", count: 42)))
        XCTAssertFalse(AuthHardening.isValidAuthCode(validCode + "="))
        XCTAssertTrue(AuthHardening.isValidCodeVerifier("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"))
        XCTAssertTrue(AuthHardening.isValidCodeVerifier(String(repeating: "a", count: 128)))
        XCTAssertFalse(AuthHardening.isValidCodeVerifier(String(repeating: "a", count: 129)))
        XCTAssertFalse(AuthHardening.isValidCodeVerifier(String(repeating: "a", count: 42)))
        XCTAssertFalse(AuthHardening.isValidCodeVerifier(validState + "/"))
        XCTAssertTrue(AuthHardening.isValidDeviceID(validDeviceID))
        XCTAssertFalse(AuthHardening.isValidDeviceID(""))
        XCTAssertFalse(AuthHardening.isValidDeviceID(String(repeating: "d", count: 65)))
        XCTAssertFalse(AuthHardening.isValidDeviceID("device with space"))
        XCTAssertTrue(AuthHardening.isValidHardwareID(String(repeating: "a", count: 32)))
        XCTAssertFalse(AuthHardening.isValidHardwareID(String(repeating: "A", count: 32)))
    }

    // MARK: - 回调 URL 解析

    func testParsePasskeyCallbackAcceptsCodeAndStateOnly() throws {
        let url = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&state=\(validState)"))
        let callback = try AuthHardening.parsePasskeyCallbackURL(url, pending: pending())
        XCTAssertEqual(callback.code, validCode)
        XCTAssertEqual(callback.state, validState)

        let upperScheme = try XCTUnwrap(URL(string: "LINGXI://AUTH-CALLBACK/?state=\(validState)&code=\(validCode)"))
        let parsed = try AuthHardening.parsePasskeyCallbackURL(upperScheme, pending: pending())
        XCTAssertEqual(parsed, callback)
    }

    func testParsePasskeyCallbackRejectsPayloadAndMalformedParams() throws {
        let pendingAuth = pending()
        let payloadURL = try XCTUnwrap(URL(string: "lingxi://auth-callback?payload=eyJ1c2VySUQiOiJ4In0"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(payloadURL, pending: pendingAuth), "必须拒绝 payload 回调")

        let payloadWithCode = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&state=\(validState)&payload=eyJ1c2VySUQiOiJ4In0"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(payloadWithCode, pending: pendingAuth), "附带 payload 也必须拒绝")

        let extraKey = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&state=\(validState)&accessToken=t"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(extraKey, pending: pendingAuth), "未知参数必须拒绝")

        let duplicateCode = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&code=\(validCode)&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(duplicateCode, pending: pendingAuth), "重复参数必须拒绝")

        let duplicateState = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&state=\(validState)&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(duplicateState, pending: pendingAuth), "重复 state 必须拒绝")

        let emptyCode = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(emptyCode, pending: pendingAuth), "空 code 必须拒绝")

        let emptyState = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&state="))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(emptyState, pending: pendingAuth), "空 state 必须拒绝")

        let missingState = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(missingState, pending: pendingAuth), "缺少 state 必须拒绝")

        let noQuery = try XCTUnwrap(URL(string: "lingxi://auth-callback"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(noQuery, pending: pendingAuth), "缺少参数必须拒绝")

        let badCode = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=short&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(badCode, pending: pendingAuth), "code 格式无效必须拒绝")

        let badCodeChars = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(String(repeating: "B", count: 42))%2B&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(badCodeChars, pending: pendingAuth), "code 含非法字符必须拒绝")
    }

    func testParsePasskeyCallbackRejectsWrongURLShapeAndState() throws {
        let pendingAuth = pending()
        let wrongScheme = try XCTUnwrap(URL(string: "https://auth-callback?code=\(validCode)&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(wrongScheme, pending: pendingAuth), "错误 scheme 必须拒绝")

        let wrongHost = try XCTUnwrap(URL(string: "lingxi://other-host?code=\(validCode)&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(wrongHost, pending: pendingAuth), "错误 host 必须拒绝")

        let extraPath = try XCTUnwrap(URL(string: "lingxi://auth-callback/extra?code=\(validCode)&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(extraPath, pending: pendingAuth), "非空路径必须拒绝")

        let fragment = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&state=\(validState)#frag"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(fragment, pending: pendingAuth), "fragment 必须拒绝")

        let wrongState = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&state=\(String(repeating: "C", count: 43))"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(wrongState, pending: pendingAuth), "state 不匹配必须拒绝")

        let validURL = try XCTUnwrap(URL(string: "lingxi://auth-callback?code=\(validCode)&state=\(validState)"))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(validURL, pending: nil), "缺少 pending 必须拒绝")

        let expiredPending = pending(createdAt: Date().addingTimeInterval(-601))
        assertBadRequest(try AuthHardening.parsePasskeyCallbackURL(validURL, pending: expiredPending), "过期 pending 必须拒绝")

        let freshPending = pending(createdAt: Date().addingTimeInterval(-599))
        XCTAssertNoThrow(try AuthHardening.parsePasskeyCallbackURL(validURL, pending: freshPending))
    }

    // MARK: - 授权码兑换响应校验

    private func validExchangeResponse() -> [String: Any] {
        [
            "issuer": "lingxi-cloud",
            "audience": "lingxi-ios-app",
            "nonce": validState,
            "accountStatus": "active",
            "userID": "user-p0-7",
            "accessToken": "lxt.mock.token",
            "refreshToken": "lxr_mock_refresh",
            "accessExpiry": Int(Date().addingTimeInterval(3600).timeIntervalSince1970),
            "e2eeSalt": "0123456789abcdef0123456789abcdef"
        ]
    }

    func testValidateExchangeResponseRequiresBindingFields() throws {
        let pendingAuth = pending()
        XCTAssertNoThrow(try AuthHardening.validateExchangeResponse(validExchangeResponse(), pending: pendingAuth))

        var wrongIssuer = validExchangeResponse()
        wrongIssuer["issuer"] = "evil-cloud"
        XCTAssertThrowsError(try AuthHardening.validateExchangeResponse(wrongIssuer, pending: pendingAuth))

        var missingIssuer = validExchangeResponse()
        missingIssuer["issuer"] = nil
        XCTAssertThrowsError(try AuthHardening.validateExchangeResponse(missingIssuer, pending: pendingAuth))

        var wrongAudience = validExchangeResponse()
        wrongAudience["audience"] = "lingxi-web"
        XCTAssertThrowsError(try AuthHardening.validateExchangeResponse(wrongAudience, pending: pendingAuth))

        var wrongNonce = validExchangeResponse()
        wrongNonce["nonce"] = String(repeating: "C", count: 43)
        XCTAssertThrowsError(try AuthHardening.validateExchangeResponse(wrongNonce, pending: pendingAuth))

        var missingNonce = validExchangeResponse()
        missingNonce["nonce"] = nil
        XCTAssertThrowsError(try AuthHardening.validateExchangeResponse(missingNonce, pending: pendingAuth))

        var inactive = validExchangeResponse()
        inactive["accountStatus"] = "suspended"
        XCTAssertThrowsError(try AuthHardening.validateExchangeResponse(inactive, pending: pendingAuth))

        for key in ["userID", "accessToken", "refreshToken"] {
            var empties = validExchangeResponse()
            empties[key] = ""
            XCTAssertThrowsError(try AuthHardening.validateExchangeResponse(empties, pending: pendingAuth), "\(key) 为空必须拒绝")
            var missing = validExchangeResponse()
            missing[key] = nil
            XCTAssertThrowsError(try AuthHardening.validateExchangeResponse(missing, pending: pendingAuth), "缺少 \(key) 必须拒绝")
        }
    }

    // MARK: - Face ID 硬件密钥挑战消息

    func testHardwareChallengeMessageIsExactPipeSeparatedString() {
        let hardwareID = "0123456789abcdef0123456789abcdef"
        let nonce = "bm9uY2UtZXhhbXBsZQ"
        let message = AuthHardening.hardwareChallengeMessage(hardwareID: hardwareID, nonce: nonce, timestamp: 1_765_000_000)
        let expected = "lingxi-apple-device.v1|0123456789abcdef0123456789abcdef|bm9uY2UtZXhhbXBsZQ|1765000000"
        XCTAssertEqual(message, Data(expected.utf8))
        XCTAssertEqual(String(data: message, encoding: .utf8), expected)
    }

    // MARK: - 待完成通行密钥登录上下文持久化

    func testPendingPasskeyAuthStoreRoundtripAndClear() throws {
        XCTAssertNil(CloudCredentialStore.loadPendingPasskeyAuth())
        let stored = pending()
        CloudCredentialStore.savePendingPasskeyAuth(stored)
        let loaded = try XCTUnwrap(CloudCredentialStore.loadPendingPasskeyAuth())
        XCTAssertEqual(loaded.state, stored.state)
        XCTAssertEqual(loaded.codeVerifier, stored.codeVerifier)
        XCTAssertEqual(loaded.deviceID, stored.deviceID)
        XCTAssertEqual(loaded.baseURL, stored.baseURL)
        XCTAssertEqual(loaded.createdAt.timeIntervalSince1970, stored.createdAt.timeIntervalSince1970, accuracy: 0.001)

        CloudCredentialStore.clearPendingPasskeyAuth()
        XCTAssertNil(CloudCredentialStore.loadPendingPasskeyAuth())

        CloudCredentialStore.savePendingPasskeyAuth(stored)
        XCTAssertNotNil(CloudCredentialStore.loadPendingPasskeyAuth())
        CloudCredentialStore.clearAll()
        XCTAssertNil(CloudCredentialStore.loadPendingPasskeyAuth())
    }

    func testPendingPasskeyAuthTTL() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        XCTAssertFalse(pending(createdAt: now).isExpired(now: now))
        XCTAssertFalse(pending(createdAt: now).isExpired(now: now.addingTimeInterval(600)))
        XCTAssertTrue(pending(createdAt: now).isExpired(now: now.addingTimeInterval(601)))
    }
}
