import CryptoKit
import Foundation

// MARK: - P0-6 / P0-7 客户端认证加固原语
//
// 仅依赖 Foundation + CryptoKit，可安全编入键盘扩展与单元测试 Target：
// - PKCE (RFC 7636 S256) 状态 / 校验码生成与格式校验；
// - Apple 通行密钥回调（只允许短时一次性授权码 + state，彻底拒绝 payload 令牌）；
// - 授权码兑换响应绑定校验（issuer / audience / nonce / accountStatus）；
// - Face ID 硬件密钥挑战签名消息（与 Worker / Python 后端逐字节一致）。

public enum AuthHardening {
    /// 待完成通行密钥登录的最长保留时间（秒）
    public static let pendingPasskeyTTL: TimeInterval = 600

    private static let stateRegex = try? NSRegularExpression(pattern: "^[A-Za-z0-9_-]{32,64}$")
    private static let authCodeRegex = try? NSRegularExpression(pattern: "^[A-Za-z0-9_-]{43}$")
    private static let codeVerifierRegex = try? NSRegularExpression(pattern: "^[A-Za-z0-9._~-]{43,128}$")
    private static let deviceIDRegex = try? NSRegularExpression(pattern: "^[A-Za-z0-9._-]{1,64}$")
    private static let hardwareIDRegex = try? NSRegularExpression(pattern: "^[0-9a-f]{32}$")

    // MARK: 随机数与 PKCE

    /// 生成 32 字节系统安全随机数据。
    public static func randomBytes(count: Int = 32) -> Data {
        var rng = SystemRandomNumberGenerator()
        var data = Data(capacity: count)
        for _ in 0..<max(0, count) {
            data.append(UInt8.random(in: UInt8.min...UInt8.max, using: &rng))
        }
        return data
    }

    /// base64url（无 padding）。
    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 32 字节随机数的 base64url（无 padding），固定 43 字符，用作 PKCE code_verifier。
    public static func makeCodeVerifier() -> String {
        base64URLEncode(randomBytes(count: 32))
    }

    /// PKCE S256：base64url(SHA256(utf8(codeVerifier)))，固定 43 字符。
    public static func codeChallenge(for codeVerifier: String) -> String {
        let digest = SHA256.hash(data: Data(codeVerifier.utf8))
        return base64URLEncode(Data(digest))
    }

    /// 32 字节随机数的 base64url（无 padding），固定 43 字符，用作 OAuth state。
    public static func makeState() -> String {
        base64URLEncode(randomBytes(count: 32))
    }

    // MARK: 格式校验（与后端正则逐字节一致）

    private static func matchesFull(_ text: String, regex: NSRegularExpression?) -> Bool {
        guard let regex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: range)
        return matches.count == 1 && matches[0].range == range
    }

    public static func isValidState(_ state: String) -> Bool {
        matchesFull(state, regex: stateRegex)
    }

    public static func isValidAuthCode(_ code: String) -> Bool {
        matchesFull(code, regex: authCodeRegex)
    }

    public static func isValidCodeVerifier(_ verifier: String) -> Bool {
        matchesFull(verifier, regex: codeVerifierRegex)
    }

    public static func isValidDeviceID(_ deviceID: String) -> Bool {
        matchesFull(deviceID, regex: deviceIDRegex)
    }

    public static func isValidHardwareID(_ hardwareID: String) -> Bool {
        matchesFull(hardwareID, regex: hardwareIDRegex)
    }

    // MARK: 待完成通行密钥登录状态

    /// 本地持久化的待完成通行密钥登录上下文（state + PKCE verifier + deviceID + 服务端 baseURL）。
    public struct PendingPasskeyAuth: Codable, Equatable {
        public let state: String
        public let codeVerifier: String
        public let deviceID: String
        public let baseURL: String
        public let createdAt: Date

        public init(state: String, codeVerifier: String, deviceID: String, baseURL: String, createdAt: Date) {
            self.state = state
            self.codeVerifier = codeVerifier
            self.deviceID = deviceID
            self.baseURL = baseURL
            self.createdAt = createdAt
        }

        public func isExpired(now: Date = Date()) -> Bool {
            now.timeIntervalSince(createdAt) > AuthHardening.pendingPasskeyTTL
        }
    }

    /// 校验通过后的回调参数：只包含短时一次性授权码与 state，绝不含令牌。
    public struct PasskeyCallback: Equatable {
        public let code: String
        public let state: String

        public init(code: String, state: String) {
            self.code = code
            self.state = state
        }
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    private static func badRequest(_ message: String) -> CloudBackendError {
        CloudBackendError.badRequest(message)
    }

    // MARK: 回调 URL 解析（只接受 lingxi://auth-callback?code=...&state=...）

    /// 严格解析 Apple 通行密钥登录回调。
    /// - 仅允许 `lingxi://auth-callback` 且路径为空或 `/`，禁止 fragment / user / password / port；
    /// - 查询参数必须且只能是 `code` 与 `state` 各一个，拒绝 payload、未知、重复、空值参数；
    /// - 必须存在未过期的本地 pending 且 state 完全匹配。
    public static func parsePasskeyCallbackURL(
        _ url: URL,
        pending: PendingPasskeyAuth?,
        now: Date = Date()
    ) throws -> PasskeyCallback {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw badRequest("登录回调地址格式无效，已拒绝本次登录")
        }
        guard comps.scheme?.lowercased() == "lingxi", comps.host?.lowercased() == "auth-callback" else {
            throw badRequest("登录回调地址来源无效：仅接受 lingxi://auth-callback")
        }
        let path = comps.path
        guard path.isEmpty || path == "/" else {
            throw badRequest("登录回调地址路径无效，已拒绝本次登录")
        }
        guard comps.fragment == nil, comps.user == nil, comps.password == nil, comps.port == nil else {
            throw badRequest("登录回调地址包含不允许的参数，已拒绝本次登录")
        }
        guard let rawQuery = comps.percentEncodedQuery, !rawQuery.isEmpty else {
            throw badRequest("登录回调缺少必要参数，请重新发起 Apple 通行密钥登录")
        }

        // 手动拆分查询串，确保重复键、空段、缺少 "=" 等畸形参数一律拒绝。
        var items: [(name: String, value: String)] = []
        for segment in rawQuery.split(separator: "&", omittingEmptySubsequences: false) {
            guard !segment.isEmpty, let eq = segment.firstIndex(of: "=") else {
                throw badRequest("登录回调参数格式无效，已拒绝本次登录")
            }
            let rawName = String(segment[..<eq])
            let rawValue = String(segment[segment.index(after: eq)...])
            guard let name = rawName.removingPercentEncoding, let value = rawValue.removingPercentEncoding else {
                throw badRequest("登录回调参数编码无效，已拒绝本次登录")
            }
            items.append((name: name, value: value))
        }
        if items.contains(where: { $0.name == "payload" }) {
            throw badRequest("登录回调不再接受 payload 令牌，请重新发起 Apple 通行密钥登录")
        }
        guard items.count == 2, Set(items.map(\.name)) == Set(["code", "state"]) else {
            throw badRequest("登录回调参数无效：仅接受 code 与 state，已拒绝本次登录")
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty,
              let state = items.first(where: { $0.name == "state" })?.value, !state.isEmpty else {
            throw badRequest("登录回调参数不能为空，已拒绝本次登录")
        }
        guard isValidAuthCode(code) else {
            throw badRequest("登录授权码格式无效，已拒绝本次登录")
        }
        guard isValidState(state) else {
            throw badRequest("登录状态参数格式无效，已拒绝本次登录")
        }
        guard let pending else {
            throw badRequest("未找到待完成的 Apple 通行密钥登录请求，请重新发起登录")
        }
        guard !pending.isExpired(now: now) else {
            throw badRequest("Apple 通行密钥登录请求已过期，请重新发起登录")
        }
        guard constantTimeEquals(state, pending.state) else {
            throw badRequest("登录状态不匹配，已拒绝本次回调")
        }
        return PasskeyCallback(code: code, state: state)
    }

    // MARK: 授权码兑换响应校验

    /// 校验 `/api/v1/auth/passkey/exchange` 响应必须绑定本次登录的 issuer / audience / nonce / 账号状态。
    public static func validateExchangeResponse(_ dict: [String: Any], pending: PendingPasskeyAuth) throws {
        guard let issuer = dict["issuer"] as? String, issuer == "lingxi-cloud" else {
            throw CloudBackendError.serverError("登录响应校验失败：issuer 不是 lingxi-cloud")
        }
        guard let audience = dict["audience"] as? String, audience == "lingxi-ios-app" else {
            throw CloudBackendError.serverError("登录响应校验失败：audience 不匹配")
        }
        guard let nonce = dict["nonce"] as? String, constantTimeEquals(nonce, pending.state) else {
            throw CloudBackendError.serverError("登录响应校验失败：nonce 与登录状态不匹配")
        }
        guard let accountStatus = dict["accountStatus"] as? String, accountStatus == "active" else {
            throw CloudBackendError.serverError("登录响应校验失败：账号状态不可用")
        }
        guard let userID = dict["userID"] as? String, !userID.isEmpty,
              let accessToken = dict["accessToken"] as? String, !accessToken.isEmpty,
              let refreshToken = dict["refreshToken"] as? String, !refreshToken.isEmpty else {
            throw CloudBackendError.serverError("认证响应缺少必要字段")
        }
    }

    // MARK: Face ID / Apple 硬件密钥挑战消息

    /// 与后端逐字节一致的待签名消息：`lingxi-apple-device.v1|<hardwareID>|<nonce>|<timestamp>`。
    public static func hardwareChallengeMessage(hardwareID: String, nonce: String, timestamp: Int) -> Data {
        Data("lingxi-apple-device.v1|\(hardwareID)|\(nonce)|\(timestamp)".utf8)
    }
}
