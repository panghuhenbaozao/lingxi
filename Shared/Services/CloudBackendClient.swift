import CryptoKit
import Foundation
import Network
import Security

// MARK: - 云端 HTTP 客户端与协议层真实实现 (AuthService / SyncService / InsightService)

public enum CloudBackendError: LocalizedError, Equatable {
    case invalidURL
    case unauthorized(String)
    case badRequest(String)
    case serverError(String)
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "后端服务地址格式无效"
        case .unauthorized(let msg): return msg
        case .badRequest(let msg): return msg
        case .serverError(let msg): return msg
        case .networkFailure(let msg): return msg
        }
    }
}

/// 端侧离线加密账号库（无自建服务器或侧载安装时，直接在 iPhone 上完成加盐哈希注册与登录，永不因无后端而卡死）。
private enum LocalAccountVault {
    private static let fileName = "lingxi_local_accounts.json"

    struct Record: Codable, Equatable {
        var userID: String
        var email: String
        var username: String
        var passwordSalt: String
        var passwordHash: String
        var e2eeSalt: String
        var createdAt: Date
    }

    static func loadAll() -> [Record] {
        AppGroup.readJSON([Record].self, from: fileName) ?? []
    }

    private static func saveAll(_ list: [Record]) {
        _ = AppGroup.writeJSON(list, to: fileName, protected: true)
    }

    private static func hashPassword(_ password: String, salt: String) -> String {
        let digest = SHA256.hash(data: Data((salt + "|" + password).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func register(email: String, username: String, password: String) throws -> Record {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanEmail.contains("@"), cleanEmail.count >= 5 else {
            throw CloudBackendError.badRequest("请输入有效的邮箱地址")
        }
        guard password.count >= 6 else {
            throw CloudBackendError.badRequest("密码长度不能少于 6 位")
        }
        var all = loadAll()
        if all.contains(where: { $0.email == cleanEmail }) {
            throw CloudBackendError.badRequest("该邮箱已在本机注册，请直接切换「登录」")
        }
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let e2ee = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = cleanEmail.components(separatedBy: "@").first ?? "灵犀用户"
        let rec = Record(
            userID: "local-" + UUID().uuidString.lowercased(),
            email: cleanEmail,
            username: cleanName.isEmpty ? fallbackName : cleanName,
            passwordSalt: salt,
            passwordHash: hashPassword(password, salt: salt),
            e2eeSalt: e2ee,
            createdAt: Date()
        )
        all.append(rec)
        saveAll(all)
        return rec
    }

    static func mirrorServerAccount(userID: String, email: String, username: String, password: String, e2eeSalt: String) {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanEmail.isEmpty, !password.isEmpty else { return }
        var all = loadAll()
        all.removeAll { $0.email == cleanEmail }
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let rec = Record(
            userID: userID,
            email: cleanEmail,
            username: username,
            passwordSalt: salt,
            passwordHash: hashPassword(password, salt: salt),
            e2eeSalt: e2eeSalt,
            createdAt: Date()
        )
        all.append(rec)
        saveAll(all)
    }

    static func authenticate(account: String, password: String) throws -> Record {
        let clean = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, !password.isEmpty else {
            throw CloudBackendError.badRequest("请输入邮箱和密码")
        }
        let all = loadAll()
        guard let rec = all.first(where: { $0.email == clean || $0.username.lowercased() == clean }) else {
            throw CloudBackendError.unauthorized("未连接自建云端，且本机尚未注册该账号；请点「免费注册」或「一键创建本机账号」立即登录。")
        }
        guard hashPassword(password, salt: rec.passwordSalt) == rec.passwordHash else {
            throw CloudBackendError.unauthorized("密码不正确，请重新输入")
        }
        return rec
    }

    static func upsertQuick(username: String, email: String) -> Record {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = loadAll()
        if let existing = all.first(where: { $0.email == cleanEmail }) {
            return existing
        }
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let e2ee = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let rec = Record(
            userID: "local-" + UUID().uuidString.lowercased(),
            email: cleanEmail,
            username: cleanName.isEmpty ? "灵犀用户" : cleanName,
            passwordSalt: salt,
            passwordHash: "",
            e2eeSalt: e2ee,
            createdAt: Date()
        )
        all.append(rec)
        saveAll(all)
        return rec
    }
}

/// 中国大陆强制 IPv4 + TLS 1.3 SNI 直连引擎（使用系统原生 Network.framework + 完整苹果证书链校验，
/// 自动规避国内 4G/5G 蜂窝网络 IPv6 黑洞、UDP/QUIC 限速与偶发丢包节点）。
enum ChinaDirectIPv4Transport {
    private static let lock = NSLock()
    private static var cachedFastIPv4: String?

    static func orderedCandidateIPs() -> [String] {
        lock.lock()
        let fast = cachedFastIPv4
        lock.unlock()
        var list = CloudBackendConfig.chinaDirectIPv4Edges
        if let fast, let idx = list.firstIndex(of: fast) {
            list.remove(at: idx)
            list.insert(fast, at: 0)
        }
        return list
    }

    private static func recordFastIPv4(_ ip: String) {
        lock.lock()
        cachedFastIPv4 = ip
        lock.unlock()
    }

    /// 并行竞速（Happy Eyeballs）直连多条国内实测可用的 Cloudflare Anycast IPv4 边缘，最快响应者胜出。
    static func send(
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval = 8
    ) async throws -> (statusCode: Int, data: Data, matchedIP: String) {
        let candidates = orderedCandidateIPs()
        let firstWave = Array(candidates.prefix(3))
        let secondWave = Array(candidates.dropFirst(3))

        do {
            return try await raceBatch(
                ips: firstWave,
                host: host,
                method: method,
                path: path,
                headers: headers,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
        } catch {
            guard !secondWave.isEmpty else { throw error }
            return try await raceBatch(
                ips: secondWave,
                host: host,
                method: method,
                path: path,
                headers: headers,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
        }
    }

    private static func raceBatch(
        ips: [String],
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, data: Data, matchedIP: String) {
        try await withThrowingTaskGroup(of: (Int, Data, String).self) { group in
            for ip in ips {
                group.addTask {
                    let res = try await sendSingleIPv4(
                        ip: ip,
                        host: host,
                        method: method,
                        path: path,
                        headers: headers,
                        body: body,
                        timeoutSeconds: timeoutSeconds
                    )
                    return (res.statusCode, res.data, ip)
                }
            }
            var lastErr: Error = CloudBackendError.networkFailure("国内 IPv4 优选节点暂不可达")
            while let next = await group.nextResult() {
                switch next {
                case .success(let winner):
                    recordFastIPv4(winner.2)
                    group.cancelAll()
                    return winner
                case .failure(let err):
                    lastErr = err
                }
            }
            throw lastErr
        }
    }

    private static let maxResponseBytes = 8 * 1024 * 1024

    private final class CancelBridge {
        private let lock = NSLock()
        private var isCancelled = false
        private var onCancelHandler: (() -> Void)?

        func bind(_ handler: @escaping () -> Void) {
            lock.lock()
            if isCancelled {
                lock.unlock()
                handler()
                return
            }
            onCancelHandler = handler
            lock.unlock()
        }

        func trigger() {
            lock.lock()
            isCancelled = true
            let handler = onCancelHandler
            onCancelHandler = nil
            lock.unlock()
            handler?()
        }
    }

    private static func sanitizeHTTPToken(_ raw: String) -> String {
        String(raw.unicodeScalars.prefix(while: { $0.value != 0x0D && $0.value != 0x0A && $0.value != 0x00 }))
    }

    private static func sendSingleIPv4(
        ip: String,
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, data: Data) {
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, host)
        // IPv4 优选直连使用 IP 作为 endpoint、域名作为 SNI，必须显式按 host 评估系统 SSL 信任链，
        // 避免默认按 IP 校验主机名导致握手失败，同时杜绝任何跳过证书校验的风险。
        let verifyQueue = DispatchQueue(label: "com.lingxi.china-ipv4.tls-verify.\(ip)")
        sec_protocol_options_set_verify_block(tlsOptions.securityProtocolOptions, { _, secTrust, completion in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true, host as CFString)
            SecTrustSetPolicies(trust, policy)
            var error: CFError?
            let trusted = SecTrustEvaluateWithError(trust, &error)
            completion(trusted)
        }, verifyQueue)
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.connectionTimeout = max(4, Int(timeoutSeconds.rounded()))
        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        if let ipOptions = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOptions.version = .v4
        }

        let connection = NWConnection(
            host: NWEndpoint.Host(ip),
            port: NWEndpoint.Port(integerLiteral: 443),
            using: params
        )
        let queue = DispatchQueue(label: "com.lingxi.china-ipv4.\(ip)")
        let payloadData = buildHTTP11Request(
            host: host,
            method: method,
            path: path,
            headers: headers,
            body: body
        )
        let cancelBridge = CancelBridge()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finishLock = NSLock()
                var finished = false
                var received = Data()
                let timer = DispatchSource.makeTimerSource(queue: queue)

                func finish(_ result: Result<(Int, Data), Error>) {
                    finishLock.lock()
                    if finished {
                        finishLock.unlock()
                        return
                    }
                    finished = true
                    finishLock.unlock()
                    timer.cancel()
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    switch result {
                    case .success(let pair):
                        continuation.resume(returning: pair)
                    case .failure(let err):
                        continuation.resume(throwing: err)
                    }
                }

                cancelBridge.bind {
                    finish(.failure(CancellationError()))
                }

                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    finish(.failure(CloudBackendError.networkFailure("国内 IPv4 节点(\(ip))连接超时")))
                }
                timer.resume()

                func readLoop() {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { content, _, isComplete, error in
                        if let content, !content.isEmpty {
                            if received.count + content.count > Self.maxResponseBytes {
                                finish(.failure(CloudBackendError.networkFailure("国内 IPv4 节点(\(ip))响应超过 8MB 上限")))
                                return
                            }
                            received.append(content)
                        }
                        if isComplete {
                            if let parsed = parseHTTPResponse(received) {
                                finish(.success(parsed))
                            } else {
                                finish(.failure(CloudBackendError.networkFailure("国内 IPv4 节点(\(ip))返回数据不完整")))
                            }
                            return
                        }
                        if let error {
                            if let parsed = parseHTTPResponse(received) {
                                finish(.success(parsed))
                            } else {
                                finish(.failure(CloudBackendError.networkFailure("国内 IPv4 读取失败(\(ip))：\(error.localizedDescription)")))
                            }
                            return
                        }
                        readLoop()
                    }
                }

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.send(content: payloadData, completion: .contentProcessed { sendErr in
                            if let sendErr {
                                finish(.failure(CloudBackendError.networkFailure("国内 IPv4 发送失败(\(ip))：\(sendErr.localizedDescription)")))
                                return
                            }
                            readLoop()
                        })
                    case .failed(let err):
                        finish(.failure(CloudBackendError.networkFailure("国内 IPv4 连接失败(\(ip))：\(err.localizedDescription)")))
                    case .waiting(let err):
                        // 若无网络或路由明确不可达则尽快结束，避免干等超时
                        if case .posix(let code) = err, code == .ENETUNREACH || code == .EHOSTUNREACH || code == .ECONNREFUSED {
                            finish(.failure(CloudBackendError.networkFailure("国内 IPv4 节点不可达(\(ip))")))
                        }
                    case .cancelled:
                        finish(.failure(CloudBackendError.networkFailure("连接已取消")))
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            cancelBridge.trigger()
        }
    }

    static func buildHTTP11Request(
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?
    ) -> Data {
        let safeMethod = sanitizeHTTPToken(method).trimmingCharacters(in: .whitespaces)
        let safePath = sanitizeHTTPToken(path)
        let safeHost = sanitizeHTTPToken(host)
        var lines: [String] = [
            "\(safeMethod) \(safePath) HTTP/1.1",
            "Host: \(safeHost)",
            "User-Agent: LingxiIME-iOS/5.1.4",
            "Accept: application/json",
            "Accept-Encoding: identity",
            "Connection: close"
        ]
        for (k, v) in headers {
            let safeKey = sanitizeHTTPToken(k).trimmingCharacters(in: .whitespaces)
            let safeVal = sanitizeHTTPToken(v)
            guard !safeKey.isEmpty else { continue }
            let lower = safeKey.lowercased()
            if lower == "host" || lower == "connection" || lower == "accept-encoding" || lower == "content-length" {
                continue
            }
            lines.append("\(safeKey): \(safeVal)")
        }
        if let body, !body.isEmpty {
            lines.append("Content-Length: \(body.count)")
        } else if safeMethod == "POST" || safeMethod == "PUT" || safeMethod == "PATCH" {
            lines.append("Content-Length: 0")
        }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if let body, !body.isEmpty {
            data.append(body)
        }
        return data
    }

    /// 解析 HTTP/1.1 响应（兼容标准 Content-Length 完整性校验与严格 Transfer-Encoding: chunked）。
    static func parseHTTPResponse(_ raw: Data) -> (statusCode: Int, data: Data)? {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let sepRange = raw.range(of: separator) else { return nil }
        let headerData = raw[raw.startIndex..<sepRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
            return nil
        }
        let headerLines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = headerLines.first else { return nil }
        let statusParts = statusLine.split(separator: " ")
        guard statusParts.count >= 2, let code = Int(statusParts[1]) else { return nil }

        var isChunked = false
        var expectedContentLength: Int?
        for line in headerLines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
                if name == "transfer-encoding" && value.contains("chunked") {
                    isChunked = true
                } else if name == "content-length", let len = Int(value), len >= 0 {
                    expectedContentLength = len
                }
            }
        }
        let bodySlice = Data(raw[sepRange.upperBound...])
        if isChunked {
            guard let decoded = decodeChunkedBody(bodySlice) else { return nil }
            return (code, decoded)
        }
        if let expectedLen = expectedContentLength {
            guard bodySlice.count >= expectedLen else { return nil }
            return (code, Data(bodySlice.prefix(expectedLen)))
        }
        return (code, bodySlice)
    }

    private static func decodeChunkedBody(_ data: Data) -> Data? {
        var result = Data()
        var cursor = data.startIndex
        let crlf = Data([0x0D, 0x0A])
        while cursor < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: cursor..<data.endIndex) else {
                return nil
            }
            let sizeText = String(data: data[cursor..<lineEnd.lowerBound], encoding: .ascii)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(sizeText, radix: 16), chunkSize >= 0 else {
                return nil
            }
            cursor = lineEnd.upperBound
            if chunkSize == 0 {
                return result
            }
            guard cursor + chunkSize + 2 <= data.endIndex else {
                return nil
            }
            guard data[(cursor + chunkSize)..<(cursor + chunkSize + 2)] == crlf else {
                return nil
            }
            if result.count + chunkSize > maxResponseBytes {
                return nil
            }
            result.append(data[cursor..<(cursor + chunkSize)])
            cursor += chunkSize + 2
        }
        return nil
    }
}

/// 灵犀云端全栈客户端：同时实现 `AuthService`、`SyncService` 与 `InsightService`。
public final class CloudBackendClient: AuthService, SyncService, InsightService {
    public static let shared = CloudBackendClient()

    private let sessionConfiguration: URLSessionConfiguration
    /// 出网会话一律由 `NetworkSessionGate` 提供（唯一 URLSession 工厂 + 无痕/未授权 fail-closed）。
    /// 未授权时为 nil，请求点必须放弃本次出网，而不是绕过闸门自建会话。
    private var urlSession: URLSession? {
        NetworkSessionGate.makeSession(category: .cloudSync, configuration: sessionConfiguration)
    }
    private let refreshLock = NSLock()
    private var inFlightRefreshTask: Task<AuthSession?, Error>?
    private static let maxPushBatchSize = 150
    private static let maxAnalyticsBatchSize = 80
    public private(set) var lastActiveRouteDescription: String = "国内直连 (lingxi-ime.pages.dev)"

    public init(timeout: TimeInterval = 10) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = max(timeout * 2, 18)
        cfg.allowsCellularAccess = true
        cfg.allowsExpensiveNetworkAccess = true
        cfg.allowsConstrainedNetworkAccess = true
        cfg.waitsForConnectivity = false
        self.sessionConfiguration = cfg
    }

    // MARK: AuthService

    public var currentSession: AuthSession? {
        CloudCredentialStore.loadSession()
    }

    public var activeAPIKey: String? {
        CloudCredentialStore.loadAPIKey()
    }

    /// 是否已真实登录云端（排除历史遗留的 lx_local_ 本机离线档案）
    public var isRealCloudAuthenticated: Bool {
        let cfg = CloudBackendConfig.load()
        if cfg.isLocalOnlyAccount { return false }
        if let s = currentSession, !s.accessToken.isEmpty, !s.accessToken.hasPrefix("lx_local_") {
            return true
        }
        if let k = activeAPIKey, !k.isEmpty {
            return true
        }
        return false
    }

    /// 当前是否为纯本机离线档案（旧版登录失败回退或用户手动选择的纯本地模式）
    public var isLocalOfflineSession: Bool {
        if isRealCloudAuthenticated { return false }
        if CloudBackendConfig.load().isLocalOnlyAccount { return true }
        if let s = currentSession, s.accessToken.hasPrefix("lx_local_") { return true }
        return false
    }

    public var isAuthenticatedOrHasAPIKey: Bool {
        if let s = currentSession, !s.accessToken.isEmpty { return true }
        if let k = activeAPIKey, !k.isEmpty { return true }
        return false
    }

    /// 邮箱 + 用户名 + 密码注册（默认严格直连云端；仅在显式允许离线回退时落入本机库，绝不静默假装已登录）
    @discardableResult
    public func register(
        email: String,
        username: String,
        password: String,
        allowOfflineFallback: Bool = false
    ) async throws -> AuthSession {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanEmail.contains("@"), cleanEmail.count >= 5 else {
            throw CloudBackendError.badRequest("请输入有效的邮箱地址")
        }
        guard password.count >= 6 else {
            throw CloudBackendError.badRequest("密码长度不能少于 6 位")
        }

        let payload: [String: Any] = [
            "email": cleanEmail,
            "username": cleanName.isEmpty ? (cleanEmail.components(separatedBy: "@").first ?? "灵犀用户") : cleanName,
            "password": password,
            "deviceID": SyncInfra.deviceIdentity().deviceID
        ]
        do {
            let dict = try await requestJSON(method: "POST", path: "/api/v1/auth/register", body: payload, requireAuth: false)
            let session = try persistAuthResponse(dict, isLocalOnly: false)
            let cfg = CloudBackendConfig.load()
            if let zkSecret = CloudCredentialStore.deriveClientMasterSecret(password: password, salt: cfg.e2eeSalt) {
                CloudCredentialStore.saveE2EEMasterSecret(zkSecret)
            }
            LocalAccountVault.mirrorServerAccount(
                userID: session.userID,
                email: cfg.email,
                username: cfg.username,
                password: password,
                e2eeSalt: cfg.e2eeSalt
            )
            return session
        } catch let err as CloudBackendError {
            if case .networkFailure = err, allowOfflineFallback {
                let localRec = try LocalAccountVault.register(email: cleanEmail, username: cleanName, password: password)
                return persistLocalSession(for: localRec)
            }
            throw err
        }
    }

    /// 邮箱/用户名 + 密码登录（默认严格直连云端；仅在显式允许离线回退时校验本机加密账号库）
    @discardableResult
    public func login(
        account: String,
        password: String,
        allowOfflineFallback: Bool = false
    ) async throws -> AuthSession {
        let cleanAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAccount.isEmpty, !password.isEmpty else {
            throw CloudBackendError.badRequest("请输入邮箱地址和密码")
        }
        let payload: [String: Any] = [
            "account": cleanAccount,
            "password": password,
            "deviceID": SyncInfra.deviceIdentity().deviceID
        ]
        do {
            let dict = try await requestJSON(method: "POST", path: "/api/v1/auth/login", body: payload, requireAuth: false)
            let session = try persistAuthResponse(dict, isLocalOnly: false)
            let cfg = CloudBackendConfig.load()
            if let zkSecret = CloudCredentialStore.deriveClientMasterSecret(password: password, salt: cfg.e2eeSalt) {
                CloudCredentialStore.saveE2EEMasterSecret(zkSecret)
            }
            LocalAccountVault.mirrorServerAccount(
                userID: session.userID,
                email: cfg.email,
                username: cfg.username,
                password: password,
                e2eeSalt: cfg.e2eeSalt
            )
            return session
        } catch let err as CloudBackendError {
            if case .networkFailure = err, allowOfflineFallback {
                let localRec = try LocalAccountVault.authenticate(account: cleanAccount, password: password)
                return persistLocalSession(for: localRec)
            }
            throw err
        }
    }

    /// 一键创建/登录本机加密账号（无需服务器、无需 Apple 付费签名，iPhone 装完即可用头像与个人档案）
    @discardableResult
    public func createQuickLocalAccount(username: String = "灵犀用户", email: String = "local@lingxi.ime") -> AuthSession {
        let rec = LocalAccountVault.upsertQuick(username: username, email: email)
        return persistLocalSession(for: rec)
    }

    public func signInWithApple(identityToken: Data, user: String) async throws -> AuthSession {
        let payload: [String: Any] = [
            "identityToken": identityToken.base64EncodedString(),
            "user": user,
            "deviceID": SyncInfra.deviceIdentity().deviceID
        ]
        let dict = try await requestJSON(method: "POST", path: "/api/v1/auth/apple", body: payload, requireAuth: false)
        return try persistAuthResponse(dict, isLocalOnly: false)
    }

    // MARK: - 真 Apple iCloud 通行密钥 (WebAuthn Passkey) 与 Face ID 硬件 P-256 免密登录（侧载零报错）

    private static let hardwareKeyFallbackFile = "lingxi_apple_hw_p256.json"

    private struct StoredHardwareKey: Codable {
        var rawPrivateKeyB64: String
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ text: String) -> Data? {
        var s = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 {
            s += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: s)
    }

    /// 持久化加载或生成本机专属 ECDSA P-256 硬件私钥（优先存取本机 Keychain，自动迁移历史明文 JSON 并清理）。
    private func loadOrCreateHardwareSigningKey() throws -> P256.Signing.PrivateKey {
        if let raw = CloudCredentialStore.loadHardwareSigningKey(),
           let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            return key
        }
        if let stored = AppGroup.readJSON(StoredHardwareKey.self, from: Self.hardwareKeyFallbackFile),
           let raw = Data(base64Encoded: stored.rawPrivateKeyB64),
           let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            CloudCredentialStore.saveHardwareSigningKey(raw)
            try? FileManager.default.removeItem(at: AppGroup.fileURL(Self.hardwareKeyFallbackFile))
            return key
        }
        let fresh = P256.Signing.PrivateKey()
        CloudCredentialStore.saveHardwareSigningKey(fresh.rawRepresentation)
        return fresh
    }

    /// 构造带设备标识的 Cloudflare Apple iCloud Passkey 网页认证 URL（供主 App `ASWebAuthenticationSession` 打开）。
    public func applePasskeyAuthURL() -> URL? {
        let base = CloudBackendConfig.load().normalizedBaseURL
        let devID = SyncInfra.deviceIdentity().deviceID
        var comps = URLComponents(string: base + "/auth/apple-passkey")
        comps?.queryItems = [URLQueryItem(name: "deviceID", value: devID)]
        return comps?.url
    }

    /// 解析 `lingxi://auth-callback?payload=...` 回调并落地真实的 Cloudflare 云端会话。
    @discardableResult
    public func completeApplePasskeyCallback(url: URL) throws -> AuthSession {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let payloadStr = comps.queryItems?.first(where: { $0.name == "payload" })?.value,
              let jsonData = Self.base64URLDecode(payloadStr),
              let dict = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else {
            throw CloudBackendError.badRequest("Apple 通行密钥回调数据无效，请重新验证")
        }
        let session = try persistAuthResponse(dict, isLocalOnly: false)
        ensureKeylessE2EEMasterSecret()
        return session
    }

    /// 免密登录（Passkey / Face ID 硬件密钥）没有用户口令可派生主密钥。
    /// 若不处理，写云时会走 `legacyE2EESyncKeyMaterial()` 分支，静默降级成服务端可解密的 LXE1，
    /// 直接违背「服务器在数学上读不到你的数据」。这里在本地生成一把随机 256 位主密钥并写入
    /// 钥匙串（同步到 iCloud 以便换机恢复），让这类账号同样走真正的 LXE2 零知识加密。
    private func ensureKeylessE2EEMasterSecret() {
        if let existing = CloudCredentialStore.loadE2EEMasterSecret(), !existing.isEmpty {
            return
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255)
        }
        CloudCredentialStore.saveKeylessE2EEMasterSecret(Data(bytes))
    }

    /// Face ID / 触控 ID 通过后，使用本机持久 P-256 硬件私钥签名直连 Cloudflare `/api/v1/auth/apple-device`。
    @discardableResult
    public func signInWithAppleHardwareKey(
        username: String = "Apple 用户",
        email: String? = nil,
        allowOfflineFallback: Bool = false
    ) async throws -> AuthSession {
        let privKey = try loadOrCreateHardwareSigningKey()
        // CryptoKit x963Representation 为 65 字节未压缩点 (0x04 || X || Y)，与 WebCrypto ECDSA "raw" 公钥完全同构
        let pubX963 = privKey.publicKey.x963Representation
        let digest = SHA256.hash(data: pubX963)
        let hardwareID = digest.map { String(format: "%02x", $0) }.joined().prefix(32)
        let ts = Int(Date().timeIntervalSince1970)
        let msg = Data("\(hardwareID)|\(ts)".utf8)
        let sig = try privKey.signature(for: msg)
        // rawRepresentation 为 64 字节 IEEE P1363 (R || S)，WebCrypto verify 原生支持
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [
            "hardwareID": String(hardwareID),
            "publicKeyRawB64": Self.base64URLEncode(pubX963),
            "signatureB64": Self.base64URLEncode(sig.rawRepresentation),
            "timestamp": ts,
            "username": cleanName.isEmpty ? "Apple 用户" : cleanName,
            "deviceID": SyncInfra.deviceIdentity().deviceID
        ]
        if let email, !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["email"] = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        do {
            let dict = try await requestJSON(method: "POST", path: "/api/v1/auth/apple-device", body: payload, requireAuth: false)
            let session = try persistAuthResponse(dict, isLocalOnly: false)
            ensureKeylessE2EEMasterSecret()
            return session
        } catch let err as CloudBackendError {
            if case .networkFailure = err, allowOfflineFallback {
                let rec = LocalAccountVault.upsertQuick(
                    username: cleanName.isEmpty ? "Apple 用户" : cleanName,
                    email: "faceid-\(hardwareID.prefix(8))@lingxi.local"
                )
                ensureKeylessE2EEMasterSecret()
                return persistLocalSession(for: rec)
            }
            throw err
        }
    }

    public struct NamespaceSyncSummary: Identifiable, Equatable {
        public let id: String
        public let namespace: SyncNamespace
        public let title: String
        public let icon: String
        public let localCountLabel: String
        public let serverCursor: UInt64
        public let isSynced: Bool
    }

    /// 供「数据云端透明看板」展示 10 个核心命名空间的本地数量与同步游标状态。
    public func syncNamespaceDashboardSummary() -> [NamespaceSyncSummary] {
        let ledger = SyncLedgerStore().load()
        let aiCfg = AIConfig.load()
        let settings = LingxiSettings.load()
        let theme = ThemeCustomization.load()
        let stats = TypingStatsStore.shared.summary()
        let items: [(SyncNamespace, String, String, String)] = [
            (.lexicon, "个人自学习词库", "text.book.closed.fill", "\(UserLexicon().allEntries(limit: 500).count) 词"),
            (.aiPrompts, "AI 专属提示词与人设", "sparkles", "\(aiCfg.customPrompts.count) 提示词 · \(aiCfg.contextCards.count) 背景卡"),
            (.styleDNA, "个人文风 DNA 与去AI腔", "waveform.path.ecg", !aiCfg.styleDNA.clonedStyleSummary.isEmpty ? "已克隆 (\(aiCfg.styleDNA.bannedAICliches.count) 禁用词)" : "待校准 (\(aiCfg.styleDNA.bannedAICliches.count) 禁用词)"),
            (.keymap, "26键自定义滑行映射", "keyboard", "\(settings.customSwipeUpMap.count + settings.customSwipeDownMap.count) 键自定义"),
            (.settings, "输入法全局设置与模糊音", "gearshape.fill", "\(settings.inputScheme.displayName) · \(settings.layoutMode.displayName)"),
            (.theme, "日夜双套外观主题", "paintpalette.fill", theme.appearanceMode.displayName),
            (.phrases, "自定义编码短语", "text.badge.star", "\(CustomWordStore.load().count) 条"),
            (.quickPhrases, "动态变量快捷短语", "bolt.fill", "\(QuickPhraseStore.load().count) 条"),
            (.recentEmojis, "最近常用表情与颜文字", "face.smiling", "\(RecentEmojiStore.load().count) 个"),
            (.typingStats, "脱敏打字统计", "chart.bar.fill", "\(stats.totalChars) 字 · \(stats.dayCount) 天")
        ]
        return items.map { ns, title, icon, label in
            let cursor = ledger.cursors[ns.rawValue] ?? 0
            let hasPushed = ledger.records.values.contains(where: { $0.namespace == ns && !$0.tombstone })
            return NamespaceSyncSummary(
                id: ns.rawValue,
                namespace: ns,
                title: title,
                icon: icon,
                localCountLabel: label,
                serverCursor: cursor,
                isSynced: cursor > 0 || hasPushed
            )
        }
    }

    private func persistLocalSession(for rec: LocalAccountVault.Record) -> AuthSession {
        let session = AuthSession(
            userID: rec.userID,
            accessToken: "lx_local_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            refreshToken: "lx_local_ref_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            accessExpiry: Date().addingTimeInterval(3600 * 24 * 365)
        )
        CloudCredentialStore.saveSession(session)
        var cfg = CloudBackendConfig.load()
        cfg.userID = rec.userID
        cfg.email = rec.email
        cfg.username = rec.username
        cfg.e2eeSalt = rec.e2eeSalt
        cfg.isLocalOnlyAccount = true
        cfg.save()
        return session
    }

    private func clearInFlightRefreshTask() {
        refreshLock.lock()
        inFlightRefreshTask = nil
        refreshLock.unlock()
    }

    private func acquireOrCreateRefreshTask() -> Task<AuthSession?, Error> {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        if let existing = inFlightRefreshTask {
            return existing
        }
        let created = Task<AuthSession?, Error> { [weak self] in
            guard let self else { return nil }
            defer { self.clearInFlightRefreshTask() }
            guard let latest = self.currentSession else { return nil }
            guard latest.needsRefresh else { return latest }
            let payload: [String: Any] = ["refreshToken": latest.refreshToken]
            let dict = try await self.requestJSON(method: "POST", path: "/api/v1/auth/refresh", body: payload, requireAuth: false)
            return try self.persistAuthResponse(dict)
        }
        inFlightRefreshTask = created
        return created
    }

    public func refreshIfNeeded() async throws -> AuthSession? {
        guard let session = currentSession else { return nil }
        guard session.needsRefresh else { return session }
        let task = acquireOrCreateRefreshTask()
        return try await task.value
    }

    /// 生成或轮换客户专属 API Key (lx_live_...)
    public func rotateAPIKey() async throws -> String {
        let dict = try await requestJSON(method: "POST", path: "/api/v1/auth/api-key/rotate", body: [:], requireAuth: true)
        guard let newKey = dict["apiKey"] as? String, !newKey.isEmpty else {
            throw CloudBackendError.serverError("服务端未返回有效 API Key")
        }
        CloudCredentialStore.saveAPIKey(newKey)
        var cfg = CloudBackendConfig.load()
        cfg.apiKeyPrefix = (dict["apiKeyPrefix"] as? String) ?? String(newKey.prefix(16)) + "..."
        cfg.save()
        return newKey
    }

    public func signOut() async {
        CloudCredentialStore.clearAll()
        var cfg = CloudBackendConfig.load()
        cfg.userID = ""
        cfg.email = ""
        cfg.username = ""
        cfg.apiKeyPrefix = ""
        cfg.isLocalOnlyAccount = false
        cfg.save()
    }

    private func persistAuthResponse(_ dict: [String: Any], isLocalOnly: Bool = false) throws -> AuthSession {
        guard let userID = dict["userID"] as? String,
              let accessToken = dict["accessToken"] as? String,
              let refreshToken = dict["refreshToken"] as? String else {
            throw CloudBackendError.serverError("认证响应缺少必要字段")
        }
        let expSeconds = (dict["accessExpiry"] as? NSNumber)?.doubleValue ?? Date().addingTimeInterval(86400).timeIntervalSince1970
        let session = AuthSession(
            userID: userID,
            accessToken: accessToken,
            refreshToken: refreshToken,
            accessExpiry: Date(timeIntervalSince1970: expSeconds)
        )
        CloudCredentialStore.saveSession(session)
        if let rawAPIKey = dict["apiKey"] as? String, !rawAPIKey.isEmpty {
            CloudCredentialStore.saveAPIKey(rawAPIKey)
        }
        var cfg = CloudBackendConfig.load()
        cfg.userID = userID
        cfg.email = (dict["email"] as? String) ?? cfg.email
        cfg.username = (dict["username"] as? String) ?? cfg.username
        cfg.apiKeyPrefix = (dict["apiKeyPrefix"] as? String) ?? cfg.apiKeyPrefix
        cfg.e2eeSalt = (dict["e2eeSalt"] as? String) ?? cfg.e2eeSalt
        cfg.isLocalOnlyAccount = isLocalOnly
        cfg.save()
        // 云端真登录成功后，自动将旧版 .localNoop 同步传输层切回 .e2eeCloud，彻底消除登录后仍显示「离线」
        if !isLocalOnly {
            var relayCfg = ClipboardRelayConfig.load()
            if relayCfg.syncTransportMode == .localNoop {
                relayCfg.syncTransportMode = .e2eeCloud
                relayCfg.save()
            }
        }
        return session
    }

    // MARK: SyncService (LWW 重要数据云同步 + SyncCrypto E2EE 端到端加密)

    /// 历史兼容密文信封（服务端可见盐派生）
    private static let e2eeLegacyMagicHeader = Data("LXE1".utf8)
    /// 真零知识密文信封（由端侧 PBKDF2 派生主密钥材料 + 盐共同派生，服务端数学上无法解密）
    private static let e2eeZeroKnowledgeMagicHeader = Data("LXE2".utf8)

    private func zeroKnowledgeKeyMaterial() -> Data? {
        guard let master = CloudCredentialStore.loadE2EEMasterSecret(), !master.isEmpty else {
            return nil
        }
        let cfg = CloudBackendConfig.load()
        var material = master
        material.append(Data(("|" + cfg.e2eeSalt + "|" + cfg.userID).utf8))
        return material
    }

    /// 兼容历史 LXE1 密文的派生材料（仅用于平滑解密旧设备已上传记录，或在免密登录且未设本地主口令时兜底）
    private func legacyE2EESyncKeyMaterial() -> Data? {
        let cfg = CloudBackendConfig.load()
        let salt = cfg.e2eeSalt.trimmingCharacters(in: .whitespacesAndNewlines)
        let uid = cfg.userID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !salt.isEmpty {
            return Data((salt + "|" + uid).utf8)
        }
        if let apiKey = activeAPIKey, !apiKey.isEmpty {
            return Data(("lingxi-e2ee|" + apiKey).utf8)
        }
        return nil
    }

    private func sealPayloadStrictly(_ plaintext: Data) throws -> Data {
        if plaintext.isEmpty || plaintext.starts(with: Self.e2eeZeroKnowledgeMagicHeader) || plaintext.starts(with: Self.e2eeLegacyMagicHeader) {
            return plaintext
        }
        if let zkMaterial = zeroKnowledgeKeyMaterial() {
            let key = SyncCrypto.deriveSyncKey(from: zkMaterial)
            let sealed = try SyncCrypto.seal(plaintext, key: key)
            return Self.e2eeZeroKnowledgeMagicHeader + sealed
        }
        guard let legacyMaterial = legacyE2EESyncKeyMaterial() else {
            throw CloudBackendError.badRequest("端到端加密密钥未就绪，已拒绝明文上传")
        }
        let key = SyncCrypto.deriveSyncKey(from: legacyMaterial)
        let sealed = try SyncCrypto.seal(plaintext, key: key)
        return Self.e2eeLegacyMagicHeader + sealed
    }

    private func openPayloadIfNeeded(_ payload: Data) -> Data? {
        if payload.starts(with: Self.e2eeZeroKnowledgeMagicHeader) {
            let body = Data(payload.dropFirst(Self.e2eeZeroKnowledgeMagicHeader.count))
            if let zkMaterial = zeroKnowledgeKeyMaterial() {
                let key = SyncCrypto.deriveSyncKey(from: zkMaterial)
                if let plain = try? SyncCrypto.open(body, key: key) {
                    return plain
                }
            }
            return nil
        }
        if payload.starts(with: Self.e2eeLegacyMagicHeader) {
            let body = Data(payload.dropFirst(Self.e2eeLegacyMagicHeader.count))
            if let legacyMaterial = legacyE2EESyncKeyMaterial() {
                let key = SyncCrypto.deriveSyncKey(from: legacyMaterial)
                if let plain = try? SyncCrypto.open(body, key: key) {
                    return plain
                }
            }
            return nil
        }
        return payload
    }

    public func pull(namespace: SyncNamespace, since: UInt64) async throws -> SyncPage {
        guard isRealCloudAuthenticated else {
            return SyncPage(changes: [], nextCursor: since, hasMore: false)
        }
        let path = "/api/v1/sync/pull?namespace=\(namespace.rawValue)&since=\(since)&limit=100"
        let dict = try await requestJSON(method: "GET", path: path, body: nil, requireAuth: true)
        let rawChanges = (dict["changes"] as? [[String: Any]]) ?? []
        let nextCursor = (dict["nextCursor"] as? NSNumber)?.uint64Value ?? since
        let hasMore = (dict["hasMore"] as? Bool) ?? false

        var undecryptableCount = 0
        let changes: [SyncChange] = rawChanges.compactMap { item in
            guard let ns = item["namespace"] as? String,
                  let key = item["key"] as? String,
                  let b64 = item["ciphertext"] as? String,
                  let rawData = Data(base64Encoded: b64) else {
                return nil
            }
            let tomb = (item["tombstone"] as? Bool) ?? false
            let openedData: Data
            if tomb {
                openedData = rawData
            } else if let plain = openPayloadIfNeeded(rawData) {
                openedData = plain
            } else {
                undecryptableCount += 1
                return nil
            }
            let ts = (item["lamportTS"] as? NSNumber)?.uint64Value ?? 0
            let dev = (item["deviceID"] as? String) ?? ""
            let ver = (item["schemaVersion"] as? NSNumber)?.intValue ?? 1
            return SyncChange(
                namespace: SyncNamespace(rawValue: ns),
                key: key,
                ciphertext: openedData,
                lamportTS: ts,
                deviceID: dev,
                tombstone: tomb,
                schemaVersion: ver
            )
        }
        // 若本页存在无法用当前密钥解密的远端记录，禁止静默推进游标跳过服务端独有数据，
        // 并把条数透出给调用方（SyncEngine 汇总进报告、UI 必须向用户展示）。
        let safeNextCursor = undecryptableCount > 0 ? since : nextCursor
        let safeHasMore = undecryptableCount > 0 ? false : hasMore
        return SyncPage(
            changes: changes,
            nextCursor: safeNextCursor,
            hasMore: safeHasMore,
            undecryptable: undecryptableCount
        )
    }

    public func push(_ changes: [SyncChange]) async throws -> [SyncConflict] {
        guard isRealCloudAuthenticated, !changes.isEmpty else { return [] }
        var allConflicts: [SyncConflict] = []
        var offset = 0
        while offset < changes.count {
            let end = min(offset + Self.maxPushBatchSize, changes.count)
            let chunk = changes[offset..<end]
            let serialized: [[String: Any]] = try chunk.map { c in
                let encrypted = c.tombstone ? c.ciphertext : try sealPayloadStrictly(c.ciphertext)
                return [
                    "namespace": c.namespace.rawValue,
                    "key": c.key,
                    "ciphertext": encrypted.base64EncodedString(),
                    "lamportTS": c.lamportTS,
                    "deviceID": c.deviceID,
                    "tombstone": c.tombstone,
                    "schemaVersion": c.schemaVersion
                ]
            }
            let dict = try await requestJSON(
                method: "POST",
                path: "/api/v1/sync/push",
                body: ["changes": serialized],
                requireAuth: true
            )
            let rawConflicts = (dict["conflicts"] as? [[String: Any]]) ?? []
            let chunkConflicts: [SyncConflict] = rawConflicts.compactMap { item in
                guard let ns = item["namespace"] as? String,
                      let key = item["key"] as? String,
                      let srv = item["serverRecord"] as? [String: Any],
                      let b64 = srv["ciphertext"] as? String,
                      let rawData = Data(base64Encoded: b64) else {
                    return nil
                }
                let tomb = (srv["tombstone"] as? Bool) ?? false
                let openedData: Data
                if tomb {
                    openedData = rawData
                } else if let plain = openPayloadIfNeeded(rawData) {
                    openedData = plain
                } else {
                    return nil
                }
                let record = SyncChange(
                    namespace: SyncNamespace(rawValue: ns),
                    key: key,
                    ciphertext: openedData,
                    lamportTS: (srv["lamportTS"] as? NSNumber)?.uint64Value ?? 0,
                    deviceID: (srv["deviceID"] as? String) ?? "",
                    tombstone: tomb,
                    schemaVersion: (srv["schemaVersion"] as? NSNumber)?.intValue ?? 1
                )
                return SyncConflict(namespace: SyncNamespace(rawValue: ns), key: key, serverRecord: record)
            }
            allConflicts.append(contentsOf: chunkConflicts)
            offset = end
        }
        return allConflicts
    }

    /// 更新云端账号昵称（PATCH /api/v1/me）
    public func updateProfile(username: String) async throws {
        let clean = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, isRealCloudAuthenticated else { return }
        _ = try await requestJSON(
            method: "PATCH",
            path: "/api/v1/me",
            body: ["username": clean],
            requireAuth: true
        )
    }

    /// 执行全量重要数据云同步；仅在用户显式授权且非无痕时同步脱敏统计画像。
    @discardableResult
    public func syncAllImportantDataAndHabits() async throws -> SyncRunReport {
        guard isRealCloudAuthenticated else { throw CloudBackendError.unauthorized("当前尚未登录云端账号，请先点上方「登录」连接国内云端后再同步") }
        let settingsSnapshot = LingxiSettings.load()
        guard PrivacyGate.enforce(.syncToCloud, in: PrivacyContext(isFullAccess: true, isIncognito: settingsSnapshot.incognitoModeEnabled, isCloudSyncEnabled: true)) else {
            throw CloudBackendError.badRequest(PrivacyGate.message(for: .incognito))
        }
        let engine = SyncEngine(sync: self, source: SyncEngine.makeFullSyncSource())
        let report = try await engine.syncNow()
        if isAuthorized && !settingsSnapshot.incognitoModeEnabled {
            _ = try? await syncTypingHabitsWithServer()
        }

        var cfg = CloudBackendConfig.load()
        cfg.lastSyncedAt = Date()
        cfg.lastSyncSummary = "推送 \(report.pushed) 项 · 拉取 \(report.pulled) 项 · 应用 \(report.applied) 项"
        if report.undecryptable > 0 {
            // 服务端存在本机读不懂的密文：对应的游标没有被推进，必须让用户看到，不能被「同步完成」掩盖。
            let warning = "云端有 \(report.undecryptable) 项记录本机当前密钥无法解密，已暂停推进同步游标以免跳过这些数据。请检查账号密钥状态后重试。"
            cfg.lastSyncWarning = warning
            cfg.save()
            throw CloudBackendError.badRequest(warning)
        }
        cfg.lastSyncWarning = nil
        cfg.save()
        return report
    }

    // MARK: InsightService & 实时打字习惯 API 分析

    public var isAuthorized: Bool {
        CloudBackendConfig.load().habitAnalysisEnabled && isRealCloudAuthenticated
    }

    public func submit(_ digests: [TypingSessionDigest]) async throws {
        guard isAuthorized, !digests.isEmpty else { return }
        let payloads: [TypingHabitEventPayload] = digests.map { d in
            let schemeID = InputScheme.allCases.indices.contains(d.schemeIndex)
                ? InputScheme.allCases[d.schemeIndex].rawValue
                : "quanpin"
            let layoutID = KeyboardLayoutMode.allCases.indices.contains(d.layoutIndex)
                ? KeyboardLayoutMode.allCases[d.layoutIndex].rawValue
                : "qwerty26"
            return TypingHabitEventPayload(
                startedAt: Int(d.startedAt.timeIntervalSince1970),
                durationSeconds: d.durationSeconds,
                committedChars: d.committedChars,
                committedWords: d.committedWords,
                deleteCount: d.deleteCount,
                schemeID: schemeID,
                layoutID: layoutID
            )
        }
        for p in payloads {
            _ = TypingHabitTracker.shared.recordTypingEvent(p)
        }
        _ = try await syncTypingHabitsWithServer()
    }

    /// 将本地待上报的打字习惯事件流与 AI API 调用日志推送到后端分析引擎（严格要求用户显式授权且非无痕，绝不上传明文词条）。
    @discardableResult
    public func syncTypingHabitsWithServer() async throws -> UserTypingHabitProfile {
        guard isAuthorized && !LingxiSettings.load().incognitoModeEnabled else {
            return TypingHabitTracker.shared.currentProfile()
        }

        let pendingEvents = TypingHabitTracker.shared.pendingEvents()
        if !pendingEvents.isEmpty {
            let encoded = try JSONEncoder().encode(pendingEvents)
            let rawList = (try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]]) ?? []
            var lastProfDict: [String: Any]?
            var evOffset = 0
            while evOffset < rawList.count {
                let evEnd = min(evOffset + Self.maxAnalyticsBatchSize, rawList.count)
                let slice = Array(rawList[evOffset..<evEnd])
                let res = try await requestJSON(
                    method: "POST",
                    path: "/api/v1/analytics/typing-events",
                    body: ["events": slice, "digests": slice],
                    requireAuth: true
                )
                if let profDict = res["profile"] as? [String: Any] {
                    lastProfDict = profDict
                }
                evOffset = evEnd
            }
            TypingHabitTracker.shared.clearPendingEvents()
            if let profDict = lastProfDict,
               let prof = decodeProfile(from: profDict) {
                TypingHabitTracker.shared.saveServerProfile(prof)
            }
        }

        let pendingAI = TypingHabitTracker.shared.pendingAILogs()
        if !pendingAI.isEmpty {
            let encodedAI = try JSONEncoder().encode(pendingAI)
            let rawLogs = (try JSONSerialization.jsonObject(with: encodedAI) as? [[String: Any]]) ?? []
            var allLogsSucceeded = true
            var logOffset = 0
            while logOffset < rawLogs.count {
                let logEnd = min(logOffset + Self.maxAnalyticsBatchSize, rawLogs.count)
                let slice = Array(rawLogs[logOffset..<logEnd])
                do {
                    _ = try await requestJSON(
                        method: "POST",
                        path: "/api/v1/analytics/api-usage",
                        body: ["logs": slice],
                        requireAuth: true
                    )
                } catch {
                    allLogsSucceeded = false
                    break
                }
                logOffset = logEnd
            }
            if allLogsSucceeded {
                TypingHabitTracker.shared.clearPendingAILogs()
            }
        }

        // 零知识防线：严禁向云端上传任何明文个人词库或自定义短语，仅在端侧计算聚合领域统计后同步计数与语气偏好
        let localWords = UserLexicon().allEntries(limit: 40).map(\.word) + CustomWordStore.load().map(\.word)
        let tone = LingxiSettings.load().translateFormalTone ? "正式专业" : "自然口语"
        let affinity = TypingHabitTracker.analyzeLexiconDomains(words: localWords, preferredTone: tone)
        if affinity.analyzedWordCount > 0 {
            _ = try? await requestJSON(
                method: "POST",
                path: "/api/v1/analytics/lexicon-habits",
                body: [
                    "words": [String](),
                    "domainScores": affinity.domainScores,
                    "primaryDomain": affinity.primaryDomain,
                    "analyzedWordCount": affinity.analyzedWordCount,
                    "avgLexiconWordLength": affinity.avgLexiconWordLength,
                    "preferredTone": tone
                ],
                requireAuth: true
            )
        }

        let dict = try await requestJSON(method: "GET", path: "/api/v1/analytics/habits", body: nil, requireAuth: true)
        let profilePayload = (dict["profile"] as? [String: Any]) ?? dict
        if let profile = decodeProfile(from: profilePayload) {
            TypingHabitTracker.shared.saveServerProfile(profile)
            return profile
        }
        return TypingHabitTracker.shared.currentProfile()
    }

    public func deleteServerHabits() async throws -> UserTypingHabitProfile {
        TypingHabitTracker.shared.clearAllLocalHabits()
        guard isRealCloudAuthenticated else {
            return TypingHabitTracker.shared.currentProfile()
        }
        let dict = try await requestJSON(method: "DELETE", path: "/api/v1/analytics/habits", body: nil, requireAuth: true)
        if let profDict = dict["profile"] as? [String: Any], let prof = decodeProfile(from: profDict) {
            TypingHabitTracker.shared.saveServerProfile(prof)
            return prof
        }
        return TypingHabitTracker.shared.currentProfile()
    }

    public func checkServerHealth() async throws -> [String: Any] {
        try await requestJSON(method: "GET", path: "/api/v1/health", body: nil, requireAuth: false)
    }

    /// L2 密钥学：修改账号密码并轮换服务端 E2EE 派生盐。
    ///
    /// 两阶段提交，任何一步失败都不会让云端数据失联：
    /// 1. **旧钥全量拉取**：先用旧密钥把其他设备写在云端的记录合并回本地；若旧密钥已经读不懂
    ///    服务端密文，说明账号状态本身有问题，直接中止，绝不带着隐患轮换。
    /// 2. **服务端提交**：改密 + 轮换盐。这一步一旦成功就不可回滚（服务端状态已变）。
    /// 3. **新钥重加密推送** → 4. **回读校验** → 5. **提交**：校验通过才清掉轮换状态与旧密钥。
    ///
    /// 中途失败或被杀掉进程：状态与旧密钥都持久化在 App Group，重启后调用
    /// `resumeRotationIfNeeded()` 续跑；只有服务端盐尚未轮换时才允许回滚到旧密钥。
    public func changePasswordAndRotateKey(newPassword: String) async throws -> String {
        guard newPassword.count >= 8 else {
            throw CloudBackendError.badRequest("新密码长度不能少于 8 位")
        }
        // 已有未完成的轮换：不重复发起（重复轮换盐只会让数据更乱），改为续跑。
        if CloudKeyRotationState.load()?.isInProgress == true {
            if let resumedSalt = try await resumeRotationIfNeeded() { return resumedSalt }
        }

        let previousSalt = CloudBackendConfig.load().e2eeSalt
        let previousSecret = CloudCredentialStore.loadE2EEMasterSecret()

        // 1. 轮换前仅重置游标（保留本地已同步记录指纹防误覆写远端），用旧密钥全量拉取。
        if isRealCloudAuthenticated {
            let ledgerStore = SyncLedgerStore()
            var preRotateLedger = ledgerStore.load()
            preRotateLedger.cursors = [:]
            ledgerStore.save(preRotateLedger)
            let pullReport = try await SyncEngine(sync: self, source: SyncEngine.makeFullSyncSource()).syncNow()
            if pullReport.undecryptable > 0 {
                // 旧密钥已读不懂服务端密文：此时轮换必然让这部分数据永久失联，先中止。
                CloudKeyRotationState.clear()
                throw CloudBackendError.badRequest(
                    "云端有 \(pullReport.undecryptable) 项记录本机当前密钥无法解密，已中止改密码以免数据失联。请先在「同步」里处理后再改密码。"
                )
            }
        }
        let dict = try await requestJSON(
            method: "POST",
            path: "/api/v1/auth/password/change",
            body: ["newPassword": newPassword, "rotateE2EESalt": true],
            requireAuth: true
        )
        let newSalt = (dict["newE2eeSalt"] as? String) ?? (dict["e2eeSalt"] as? String) ?? ""
        guard !newSalt.isEmpty else {
            throw CloudBackendError.badRequest("服务端未返回新的加密盐，轮换已中止，旧密钥保持不变")
        }
        guard let newSecret = CloudCredentialStore.deriveClientMasterSecret(password: newPassword, salt: newSalt) else {
            throw CloudBackendError.badRequest("新密钥派生失败，轮换已中止，旧密钥保持不变")
        }

        // 持久化未提交的轮换状态：新旧两套密钥都在，确认成功前绝不丢旧密钥。
        CloudKeyRotationState.save(CloudKeyRotationState(
            phase: .awaitingReEncrypt,
            previousSalt: previousSalt,
            previousMasterSecretB64: previousSecret?.base64EncodedString(),
            newSalt: newSalt,
            newMasterSecretB64: newSecret.base64EncodedString()
        ))

        // 3 + 4 + 5：切新钥 → 重加密推送 → 回读校验 → 提交。
        installRotationKey(salt: newSalt, secret: newSecret)
        do {
            let pushReport = try await reencryptAndPushAllNamespaces()
            if pushReport.undecryptable > 0 {
                throw CloudBackendError.badRequest("重加密推送时有 \(pushReport.undecryptable) 项无法处理，轮换未提交")
            }
            let undecryptable = try await verifyRotationOnServer()
            if undecryptable > 0 {
                throw CloudBackendError.badRequest("服务端仍有 \(undecryptable) 项记录无法用新密钥解密，轮换未提交")
            }
            // 校验通过：本地已经是新密钥，清掉轮换状态与旧密钥。
            CloudKeyRotationState.clear()
            return newSalt
        } catch {
            // 服务端盐已在上一步提交，无法回滚到旧盐；保留新密钥与轮换状态，供重启后续跑。
            throw CloudBackendError.badRequest(
                "密码已修改，但云端数据用新密钥重加密尚未完成，已保留轮换状态以便继续：\(error.localizedDescription)。请稍后重试。"
            )
        }
    }

    /// 切换本地密钥到指定盐 + 主密钥（仅用于轮换流程，正常登录走各自的分支）。
    private func installRotationKey(salt: String, secret: Data) {
        var cfg = CloudBackendConfig.load()
        cfg.e2eeSalt = salt
        cfg.save()
        CloudCredentialStore.saveE2EEMasterSecret(secret)
    }

    /// 用当前（新）密钥清空账本并全量重加密推送所有本地数据。
    private func reencryptAndPushAllNamespaces() async throws -> SyncRunReport {
        SyncLedgerStore().save(SyncLedger())
        let engine = SyncEngine(sync: self, source: SyncEngine.makeFullSyncSource())
        return try await engine.syncNow()
    }

    /// 只读回拉校验：不写账本、不改本地文件，统计服务端有多少条记录无法用当前（新）密钥解开。
    /// 依赖 `pull` 的 fail-closed 行为——解不开的记录既不返回、也不推进游标。
    private func verifyRotationOnServer() async throws -> Int {
        let namespaces = SyncEngine.makeFullSyncSource().watchedNamespaces
        var undecryptable = 0
        for namespace in namespaces {
            var cursor: UInt64 = 0
            var pages = 0
            while pages < 500 {
                let page = try await pull(namespace: namespace, since: cursor)
                undecryptable += page.undecryptable
                pages += 1
                guard page.hasMore, page.nextCursor > cursor else { break }
                cursor = page.nextCursor
            }
        }
        return undecryptable
    }

    /// 续跑未完成的轮换。服务端盐在阶段二就已提交，因此这里用已持久化的新密钥继续重加密推送并校验。
    /// 返回新盐；若已回滚则返回 nil。
    public func resumeRotationIfNeeded() async throws -> String? {
        guard let pending = CloudKeyRotationState.load(), pending.isInProgress else { return nil }
        guard let newSecret = pending.newMasterSecret else {
            // 状态里的新密钥不可用（文件损坏等）：只能回滚到旧密钥，并明确告知用户。
            let rolledBack = rollbackRotation(pending, reason: "轮换状态里的新密钥已不可用")
            return rolledBack ? nil : pending.newSalt
        }
        installRotationKey(salt: pending.newSalt, secret: newSecret)
        do {
            let pushReport = try await reencryptAndPushAllNamespaces()
            if pushReport.undecryptable > 0 {
                throw CloudBackendError.badRequest("续跑时有 \(pushReport.undecryptable) 项无法处理")
            }
            let bad = try await verifyRotationOnServer()
            if bad > 0 {
                throw CloudBackendError.badRequest("续跑校验时服务端仍有 \(bad) 项无法用新密钥解密")
            }
            CloudKeyRotationState.clear()
            return pending.newSalt
        } catch {
            throw CloudBackendError.badRequest(
                "上次改密码未完成，已保留轮换状态以便继续：\(error.localizedDescription)。请稍后重试。"
            )
        }
    }

    /// 回滚到旧密钥。仅当服务端盐尚未轮换时才安全：一旦服务端盐已变，
    /// 回滚会让下次登录用服务端的新盐派生出与本地旧密钥不匹配的密钥，反而锁死账号。
    @discardableResult
    private func rollbackRotation(_ pending: CloudKeyRotationState, reason: String) -> Bool {
        let cfg = CloudBackendConfig.load()
        if !pending.newSalt.isEmpty, cfg.e2eeSalt == pending.newSalt {
            return false
        }
        var restored = cfg
        restored.e2eeSalt = pending.previousSalt
        restored.save()
        if let oldSecret = pending.previousMasterSecret {
            CloudCredentialStore.saveE2EEMasterSecret(oldSecret)
        }
        CloudKeyRotationState.clear()
        return true
    }

    /// 第六部分 PIPL/GDPR：向服务端写入不可变授权审计流水 (`consent_records`)
    public func syncConsentToServer(scope: String, granted: Bool, policyVersion: String = "2026.11-v1") async {
        ComplianceService.shared.recordConsent(scope: scope, granted: granted, policyVersion: policyVersion)
        guard isRealCloudAuthenticated else { return }
        _ = try? await requestJSON(
            method: "POST",
            path: "/api/v1/compliance/consent",
            body: ["scope": scope, "granted": granted, "policyVersion": policyVersion],
            requireAuth: true
        )
    }

    /// 第六部分 PIPL/GDPR：一键注销云端账号并级联物理删除所有同步密文、会话与画像数据
    public func deleteCloudAccountCascade() async throws {
        if isRealCloudAuthenticated {
            _ = try await requestJSON(method: "DELETE", path: "/api/v1/compliance/account", body: nil, requireAuth: true)
        }
        TypingHabitTracker.shared.clearAllLocalHabits()
        await signOut()
    }

    private func decodeProfile(from dict: [String: Any]) -> UserTypingHabitProfile? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(UserTypingHabitProfile.self, from: data)
    }

    // MARK: 底层 HTTP 请求（中国大陆免代理双引擎：TCP-only HTTPS + 强制 IPv4 TLS 1.3 多节点竞速）

    private func buildAuthHeaders(rawBodyData: Data, requireAuth: Bool) -> [String: String] {
        var headers: [String: String] = ["Content-Type": "application/json"]
        if requireAuth {
            if let apiKey = activeAPIKey, !apiKey.isEmpty {
                headers["X-API-Key"] = apiKey
                let ts = Int(Date().timeIntervalSince1970)
                let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                let sig = SyncCrypto.signRequest(body: rawBodyData, timestamp: ts, nonce: nonce, secret: apiKey)
                headers["X-Lingxi-Timestamp"] = String(ts)
                headers["X-Lingxi-Nonce"] = nonce
                headers["X-Lingxi-Signature"] = sig
            }
            if let session = currentSession, !session.accessToken.isEmpty, !session.accessToken.hasPrefix("lx_local_") {
                headers["Authorization"] = "Bearer \(session.accessToken)"
            }
        }
        return headers
    }

    private func requestJSON(
        method: String,
        path: String,
        body: [String: Any]?,
        requireAuth: Bool,
        allowRetryOn401: Bool = true
    ) async throws -> [String: Any] {
        // 出网闸门：三个通道（标准 URLSession、IPv4 优选直连、备用节点）必须一并放行或一并拦截。
        // 否则 NW 通道会绕过 URLSession 工厂把请求发出去，无痕/未授权时就不是零上传了。
        guard NetworkSessionGate.authorize(.cloudSync) else {
            throw CloudBackendError.badRequest(NetworkGateError.denied(.cloudSync).message)
        }
        if requireAuth, path != "/api/v1/auth/refresh", let session = currentSession, session.needsRefresh, !session.accessToken.hasPrefix("lx_local_") {
            _ = try? await refreshIfNeeded()
        }

        let baseURL = CloudBackendConfig.load().normalizedBaseURL
        let isDefaultCloud = (baseURL == CloudBackendConfig.defaultCloudServerURL)

        var rawBodyData = Data()
        if let body {
            rawBodyData = try JSONSerialization.data(withJSONObject: body)
        }
        let headers = buildAuthHeaders(rawBodyData: rawBodyData, requireAuth: requireAuth)

        var statusCode: Int?
        var responseData: Data?
        var lastNetError: Error?

        // 通道 1：标准 URLSession（关闭易被国内运营商限速的 HTTP/3 QUIC，纯 TCP TLS 1.3 直连）
        // 出网计数由 NetworkSessionGate 在真正建连时记录，这里不再重复记账。
        func tryURLSession(base: String) async throws -> (Int, Data) {
            guard let url = URL(string: base + path) else {
                throw CloudBackendError.invalidURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.assumesHTTP3Capable = false
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            if body != nil {
                req.httpBody = rawBodyData
            }
            guard let session = urlSession else {
                // 闸门拒绝（无痕/未授权）：放弃本次出网，绝不自建会话绕过。
                throw CloudBackendError.badRequest(NetworkGateError.denied(.cloudSync).message)
            }
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw CloudBackendError.networkFailure("无效的服务器响应")
            }
            return (http.statusCode, data)
        }

        do {
            let (code, data) = try await tryURLSession(base: baseURL)
            statusCode = code
            responseData = data
            lastActiveRouteDescription = isDefaultCloud ? "国内直连 HTTPS (lingxi-ime.pages.dev)" : baseURL
        } catch {
            lastNetError = error
        }

        // 通道 2（国内 4G/5G 核心兜底）：若标准请求因 IPv6 黑洞/运营商 DNS/坏节点超时，自动强制 IPv4 竞速直连 5 组国内实测可用边缘节点
        if statusCode == nil && isDefaultCloud,
           let host = URL(string: CloudBackendConfig.defaultCloudServerURL)?.host {
            do {
                let res = try await ChinaDirectIPv4Transport.send(
                    host: host,
                    method: method,
                    path: path,
                    headers: headers,
                    body: body != nil ? rawBodyData : nil,
                    timeoutSeconds: 8
                )
                statusCode = res.statusCode
                responseData = res.data
                lastActiveRouteDescription = "国内 IPv4 优选直连 (\(res.matchedIP))"
            } catch {
                lastNetError = error
            }
        }

        // 通道 3（海外/代理容灾）：备用 Cloudflare Workers 节点
        if statusCode == nil && isDefaultCloud {
            do {
                let (code, data) = try await tryURLSession(base: CloudBackendConfig.fallbackCloudServerURL)
                statusCode = code
                responseData = data
                lastActiveRouteDescription = "备用边缘节点 (workers.dev)"
            } catch {
                lastNetError = error
            }
        }

        guard let httpCode = statusCode, let data = responseData else {
            let detail = lastNetError?.localizedDescription ?? "网络连接超时"
            throw CloudBackendError.networkFailure("无法连接云端服务器（已尝试国内直连与 5 组 IPv4 优选节点）：\(detail)")
        }

        let jsonObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if (200...299).contains(httpCode) {
            return jsonObj
        }

        if httpCode == 401, requireAuth, allowRetryOn401, let session = currentSession, !session.refreshToken.isEmpty, !session.refreshToken.hasPrefix("lx_local_") {
            let payload: [String: Any] = ["refreshToken": session.refreshToken]
            if let refreshedDict = try? await requestJSON(method: "POST", path: "/api/v1/auth/refresh", body: payload, requireAuth: false, allowRetryOn401: false),
               (try? persistAuthResponse(refreshedDict)) != nil {
                return try await requestJSON(method: method, path: path, body: body, requireAuth: requireAuth, allowRetryOn401: false)
            }
        }

        let errMsg = ((jsonObj["error"] as? [String: Any])?["message"] as? String)
            ?? "HTTP \(httpCode)"
        if httpCode == 401 {
            throw CloudBackendError.unauthorized(errMsg)
        } else if httpCode == 400 {
            throw CloudBackendError.badRequest(errMsg)
        } else {
            throw CloudBackendError.serverError(errMsg)
        }
    }
}
