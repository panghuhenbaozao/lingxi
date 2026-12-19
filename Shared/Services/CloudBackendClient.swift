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
    /// 服务端同步响应中的记录/冲突结构损坏或无法解密：必须显式暴露，绝不静默丢弃
    case malformedSyncRecord(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "后端服务地址格式无效"
        case .unauthorized(let msg): return msg
        case .badRequest(let msg): return msg
        case .serverError(let msg): return msg
        case .networkFailure(let msg): return msg
        case .malformedSyncRecord(let msg): return msg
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

    private let urlSession: URLSession
    private var testingConfiguration: CloudBackendConfig?
    private var testingAPIKey: String?
    private var testingAuthSession: AuthSession?
    /// 仅测试实例注入的客户端主密钥；nil 表示该测试实例未配置同步主密钥。
    private var testingMasterSecret: Data?
    private let refreshLock = NSLock()
    private var inFlightRefreshTask: Task<AuthSession?, Error>?
    private var inFlightRefreshRequiresSyncPrivacy = false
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
        self.urlSession = URLSession(configuration: cfg)
        self.testingMasterSecret = nil
    }

    /// 仅供单元测试注入带 `URLProtocol` 拦截器的 `URLSession`，以在生产网络路径上验证
    /// 隐私门禁拦截时确实零出网；运行时仍只走上面的公开初始化，行为不变。
    internal init(
        urlSession: URLSession,
        configuration: CloudBackendConfig,
        apiKey: String? = nil,
        authSession: AuthSession? = nil,
        masterSecret: Data? = nil
    ) {
        self.urlSession = urlSession
        self.testingConfiguration = configuration
        self.testingAPIKey = apiKey
        self.testingAuthSession = authSession
        self.testingMasterSecret = masterSecret
    }

    /// 同步入口统一在鉴权、加密及刷新 Token 前拒绝无痕操作。
    private func enforceSyncPrivacy() throws {
        guard PrivacyGate.enforce(.syncToCloud, in: PrivacyContext(
            isFullAccess: true,
            isIncognito: LingxiSettings.load().incognitoModeEnabled,
            isCloudSyncEnabled: true
        )) else {
            throw CloudBackendError.badRequest(PrivacyGate.message(for: .incognito))
        }
    }

    // MARK: AuthService

    public var currentSession: AuthSession? {
        // 配置注入的测试实例不读取真实 Keychain 或凭证回退文件。
        if testingConfiguration != nil { return testingAuthSession }
        return CloudCredentialStore.loadSession()
    }

    public var activeAPIKey: String? {
        if testingConfiguration != nil { return testingAPIKey }
        return CloudCredentialStore.loadAPIKey()
    }

    /// 是否已真实登录云端（排除历史遗留的 lx_local_ 本机离线档案）
    public var isRealCloudAuthenticated: Bool {
        let cfg = testingConfiguration ?? CloudBackendConfig.load()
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
            installPasswordDerivedMasterSecretIfPersisted(password: password, cfg: cfg)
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
            // 兼容既有密码账号：仅在未配置独立主密钥时用密码+服务端盐派生 PBKDF2 主密钥。
            // 若用户已在本机生成/导入随机恢复密钥，则不静默覆盖，避免破坏以该主密钥加密的云端数据。
            let existingSource = cfg.syncKeySource.flatMap { CloudCredentialStore.SyncMasterKeySource(rawValue: $0) }
            let hasIndependentKey = (existingSource == .randomRecoveryKey || existingSource == .importedRecoveryKey)
                && CloudCredentialStore.loadE2EEMasterSecret() != nil
            if !hasIndependentKey {
                installPasswordDerivedMasterSecretIfPersisted(password: password, cfg: cfg)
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
        try await signInWithApple(identityToken: identityToken, user: user, nonce: nil)
    }

    /// Apple 登录（P0-6）：携带原始 nonce（服务端校验 sha256(nonce) 与 identityToken 的 nonce claim 一致）。
    public func signInWithApple(identityToken: Data, user: String, nonce: String?) async throws -> AuthSession {
        var payload: [String: Any] = [
            "identityToken": identityToken.base64EncodedString(),
            "user": user,
            "deviceID": SyncInfra.deviceIdentity().deviceID
        ]
        if let nonce, !nonce.isEmpty {
            payload["nonce"] = nonce
        }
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

    /// 构造带 PKCE (S256) 与一次性 state 的 Cloudflare Apple iCloud Passkey 网页认证 URL（供主 App `ASWebAuthenticationSession` 打开）。
    /// 生成并持久化待完成的 state / codeVerifier / deviceID，回调只允许携带短时一次性授权码。
    public func applePasskeyAuthURL() -> URL? {
        let base = (testingConfiguration ?? CloudBackendConfig.load()).normalizedBaseURL
        guard !base.isEmpty,
              let baseComps = URLComponents(string: base),
              let scheme = baseComps.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = baseComps.host, !host.isEmpty,
              baseComps.query == nil, baseComps.fragment == nil else {
            return nil
        }
        let devID = SyncInfra.deviceIdentity().deviceID
        guard AuthHardening.isValidDeviceID(devID) else { return nil }
        let state = AuthHardening.makeState()
        let verifier = AuthHardening.makeCodeVerifier()
        let challenge = AuthHardening.codeChallenge(for: verifier)
        var comps = URLComponents(string: base + "/auth/apple-passkey")
        comps?.queryItems = [
            URLQueryItem(name: "deviceID", value: devID),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        guard let url = comps?.url else { return nil }
        let pending = AuthHardening.PendingPasskeyAuth(
            state: state,
            codeVerifier: verifier,
            deviceID: devID,
            baseURL: base,
            createdAt: Date()
        )
        CloudCredentialStore.savePendingPasskeyAuth(pending)
        return url
    }

    /// 解析 `lingxi://auth-callback?code=...&state=...` 一次性授权码回调并兑换真实云端会话。
    /// 伪造 payload、参数异常、state 不匹配或 pending 过期均在本地直接拒绝，绝不发起网络请求。
    @discardableResult
    public func completeApplePasskeyCallback(url: URL) async throws -> AuthSession {
        let pending = CloudCredentialStore.loadPendingPasskeyAuth()
        let callback = try AuthHardening.parsePasskeyCallbackURL(url, pending: pending)
        guard let pending else {
            throw CloudBackendError.badRequest("未找到待完成的 Apple 通行密钥登录请求，请重新发起登录")
        }
        guard AuthHardening.isValidCodeVerifier(pending.codeVerifier), AuthHardening.isValidDeviceID(pending.deviceID) else {
            throw CloudBackendError.badRequest("待完成的 Apple 通行密钥登录请求数据无效，请重新发起登录")
        }
        let payload: [String: Any] = [
            "code": callback.code,
            "state": callback.state,
            "deviceID": pending.deviceID,
            "codeVerifier": pending.codeVerifier
        ]
        let dict = try await requestJSON(
            method: "POST",
            path: "/api/v1/auth/passkey/exchange",
            body: payload,
            requireAuth: false,
            allowRetryOn401: false
        )
        try AuthHardening.validateExchangeResponse(dict, pending: pending)
        let session = try persistAuthResponse(dict, isLocalOnly: false)
        CloudCredentialStore.clearPendingPasskeyAuth()
        return session
    }

    /// Face ID / 触控 ID 通过后：先向 `/api/v1/auth/apple-device/challenge` 申请一次性挑战（含服务端 nonce），
    /// 再用本机持久 P-256 硬件私钥签名 `lingxi-apple-device.v1|<hardwareID>|<nonce>|<timestamp>` 并提交 `/api/v1/auth/apple-device`。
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
        let hardwareID = String(digest.map { String(format: "%02x", $0) }.joined().prefix(32))
        // rawRepresentation 为 64 字节 IEEE P1363 (R || S)，WebCrypto verify 原生支持
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceID = SyncInfra.deviceIdentity().deviceID
        do {
            let challenge = try await requestJSON(
                method: "POST",
                path: "/api/v1/auth/apple-device/challenge",
                body: ["hardwareID": hardwareID],
                requireAuth: false
            )
            guard let challengeID = challenge["challengeID"] as? String, !challengeID.isEmpty,
                  let nonce = challenge["nonce"] as? String, !nonce.isEmpty else {
                throw CloudBackendError.serverError("服务端未返回有效的硬件登录挑战")
            }
            let ts = Int(Date().timeIntervalSince1970)
            let msg = AuthHardening.hardwareChallengeMessage(hardwareID: hardwareID, nonce: nonce, timestamp: ts)
            let sig = try privKey.signature(for: msg)
            var payload: [String: Any] = [
                "hardwareID": hardwareID,
                "publicKeyRawB64": Self.base64URLEncode(pubX963),
                "signatureB64": Self.base64URLEncode(sig.rawRepresentation),
                "timestamp": ts,
                "challengeID": challengeID,
                "nonce": nonce,
                "username": cleanName.isEmpty ? "Apple 用户" : cleanName,
                "deviceID": deviceID
            ]
            if let email, !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                payload["email"] = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            let dict = try await requestJSON(method: "POST", path: "/api/v1/auth/apple-device", body: payload, requireAuth: false)
            return try persistAuthResponse(dict, isLocalOnly: false)
        } catch let err as CloudBackendError {
            if case .networkFailure = err, allowOfflineFallback {
                let rec = LocalAccountVault.upsertQuick(
                    username: cleanName.isEmpty ? "Apple 用户" : cleanName,
                    email: "faceid-\(hardwareID.prefix(8))@lingxi.local"
                )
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
        inFlightRefreshRequiresSyncPrivacy = false
        refreshLock.unlock()
    }

    private var refreshRequiresSyncPrivacy: Bool {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        return inFlightRefreshRequiresSyncPrivacy
    }

    private func acquireOrCreateRefreshTask(originatedFromSync: Bool) -> Task<AuthSession?, Error> {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        if originatedFromSync { inFlightRefreshRequiresSyncPrivacy = true }
        if let existing = inFlightRefreshTask {
            return existing
        }
        let created = Task<AuthSession?, Error> { [weak self] in
            guard let self else { return nil }
            defer { self.clearInFlightRefreshTask() }
            guard let latest = self.currentSession else { return nil }
            guard latest.needsRefresh else { return latest }
            let payload: [String: Any] = ["refreshToken": latest.refreshToken]
            let dict = try await self.requestJSON(method: "POST", path: "/api/v1/auth/refresh", body: payload, requireAuth: false, originatedFromSync: originatedFromSync)
            if self.refreshRequiresSyncPrivacy { try self.enforceSyncPrivacy() }
            return try self.persistAuthResponse(dict)
        }
        inFlightRefreshTask = created
        return created
    }

    public func refreshIfNeeded() async throws -> AuthSession? {
        try await refreshSessionIfNeeded(originatedFromSync: false)
    }

    private func refreshSessionIfNeeded(originatedFromSync: Bool) async throws -> AuthSession? {
        if originatedFromSync { try enforceSyncPrivacy() }
        guard let session = currentSession else { return nil }
        guard session.needsRefresh else { return session }
        let task = acquireOrCreateRefreshTask(originatedFromSync: originatedFromSync)
        let refreshed = try await task.value
        if originatedFromSync { try enforceSyncPrivacy() }
        return refreshed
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

    /// 登出：若持有真实云端 Bearer 会话，先尽力调用 `/api/v1/auth/logout` 撤销当前 sid 会话（不自动续期/重试），
    /// 无论网络成败都清理本机凭证与配置；纯本机 `lx_local_` 或未登录态绝不发起任何网络请求。
    public func signOut() async {
        await revokeCurrentCloudSessionIfNeeded(path: "/api/v1/auth/logout")
        clearLocalSignOutState()
    }

    /// 登出全部设备：尽力调用 `/api/v1/auth/logout-all` 撤销账号全部会话后清理本机凭证与配置。
    public func signOutAllDevices() async {
        await revokeCurrentCloudSessionIfNeeded(path: "/api/v1/auth/logout-all")
        clearLocalSignOutState()
    }

    private func revokeCurrentCloudSessionIfNeeded(path: String) async {
        guard let session = currentSession,
              !session.accessToken.isEmpty,
              !session.accessToken.hasPrefix("lx_local_") else { return }
        _ = try? await requestJSON(
            method: "POST",
            path: path,
            body: [:],
            requireAuth: true,
            allowRetryOn401: false,
            skipRefresh: true
        )
    }

    private func clearLocalSignOutState() {
        CloudCredentialStore.clearAll()
        var cfg = CloudBackendConfig.load()
        cfg.userID = ""
        cfg.email = ""
        cfg.username = ""
        cfg.apiKeyPrefix = ""
        cfg.e2eeSalt = ""
        cfg.syncKeySource = nil
        cfg.isLocalOnlyAccount = false
        cfg.save()
    }

    /// 兼容既有密码账号：用密码 + 服务端盐派生 PBKDF2 主密钥，仅在确认成功写入本机存储后才标记来源。
    private func installPasswordDerivedMasterSecretIfPersisted(password: String, cfg: CloudBackendConfig) {
        guard let zkSecret = CloudCredentialStore.deriveClientMasterSecret(password: password, salt: cfg.e2eeSalt) else { return }
        CloudCredentialStore.saveE2EEMasterSecret(zkSecret)
        guard CloudCredentialStore.loadE2EEMasterSecret() == zkSecret else { return }
        setSyncKeySource(.passwordDerived)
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
        if testingConfiguration != nil {
            testingAuthSession = session
            if let apiKey = dict["apiKey"] as? String { testingAPIKey = apiKey }
            return session
        }
        CloudCredentialStore.saveSession(session)
        if let rawAPIKey = dict["apiKey"] as? String, !rawAPIKey.isEmpty {
            CloudCredentialStore.saveAPIKey(rawAPIKey)
        }
        var cfg = CloudBackendConfig.load()
        // 切换账号时清除上一账号的客户端主密钥与盐，避免误用旧账号密钥加密/解密新账号数据（fail closed）。
        if !cfg.userID.isEmpty, cfg.userID != userID {
            CloudCredentialStore.saveE2EEMasterSecret(nil)
            cfg.syncKeySource = nil
            cfg.e2eeSalt = ""
        }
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

    // MARK: SyncService (LWW 重要数据云同步 + SyncCrypto E2EE 内容加密)
    //
    // 安全边界（P0-2）：
    // - 正常同步只接受 LXE2 信封，密钥来自客户端持有、从不上传服务端的同步主密钥（随机 256 位或兼容既有密码账号的 PBKDF2 派生材料）；
    //   缺少主密钥时上传路径直接抛错且不发任何网络请求（fail closed），绝不回退到服务端可见的 e2eeSalt/userID/API Key。
    // - 正常 pull 对 LXE1、无头明文、未知格式或密钥不匹配的载荷一律视为无法解密：计入 undecryptable 并冻结游标。
    // - 历史 LXE1 只允许通过显式 `migrateLegacyLXE1Records(allowLegacyRead: true)` 只读解密并重封装为 LXE2。
    // - 只保护同步内容机密性；命名空间、键名、Lamport 时钟、设备标识与时间戳等元数据仍对服务端可见。

    /// 当前账号绑定的同步信封编解码器。
    /// 生产实例从 Keychain/受保护回退读取客户端主密钥；测试实例只使用注入的配置与主密钥，不触碰真实凭证存储。
    private func currentSyncCipher() -> SyncEnvelopeCipher {
        if let cfg = testingConfiguration {
            return SyncEnvelopeCipher(masterSecret: testingMasterSecret, e2eeSalt: cfg.e2eeSalt, userID: cfg.userID)
        }
        let cfg = CloudBackendConfig.load()
        return SyncEnvelopeCipher(
            masterSecret: CloudCredentialStore.loadE2EEMasterSecret(),
            e2eeSalt: cfg.e2eeSalt,
            userID: cfg.userID
        )
    }

    /// 同步主密钥状态（用于 UI 展示与 fail-closed 判断）。
    public enum SyncKeyStatus: Equatable {
        /// 尚未配置客户端主密钥：同步上传被禁止
        case notConfigured
        /// 由登录密码经 PBKDF2 派生（兼容既有密码账号；登录时密码仍会提交给服务端）
        case passwordDerived
        /// 本机随机生成的 256 位主密钥（已向用户展示过一次恢复密钥）
        case randomRecoveryKey
        /// 由用户导入的恢复密钥
        case importedRecoveryKey
        /// 已有主密钥但无法确定来源（历史版本遗留）
        case configuredUnknownSource

        public var isConfigured: Bool {
            self != .notConfigured
        }
    }

    /// 当前是否已配置客户端同步主密钥。
    public var isSyncKeyConfigured: Bool {
        currentSyncCipher().hasMasterSecret
    }

    public var syncKeyStatus: SyncKeyStatus {
        guard isSyncKeyConfigured else { return .notConfigured }
        let sourceRaw = (testingConfiguration ?? CloudBackendConfig.load()).syncKeySource
        guard let sourceRaw,
              let source = CloudCredentialStore.SyncMasterKeySource(rawValue: sourceRaw) else {
            return .configuredUnknownSource
        }
        switch source {
        case .passwordDerived: return .passwordDerived
        case .randomRecoveryKey: return .randomRecoveryKey
        case .importedRecoveryKey: return .importedRecoveryKey
        }
    }

    /// 生成并保存 256 位随机客户端同步主密钥，返回恢复密钥（`LXS1-...`）供 UI 展示/复制。
    /// 主密钥只写入本机 Keychain/受保护回退，不上传服务端；调用方必须在 UI 中提醒用户离线保存恢复密钥。
    @discardableResult
    public func generateRandomSyncMasterKey() async throws -> String {
        try await hydrateAccountIdentityIfNeeded()
        let secret = SyncMasterKey.generateMasterSecret()
        if testingConfiguration != nil {
            testingMasterSecret = secret
            return SyncMasterKey.encodeRecoveryKey(secret)
        }
        CloudCredentialStore.saveE2EEMasterSecret(secret)
        guard CloudCredentialStore.loadE2EEMasterSecret() == secret else {
            throw CloudBackendError.badRequest("无法保存同步主密钥：本机安全存储不可用，请检查钥匙串权限后重试。")
        }
        setSyncKeySource(.randomRecoveryKey)
        return SyncMasterKey.encodeRecoveryKey(secret)
    }

    /// 导入恢复密钥并保存为客户端同步主密钥；格式无效时抛 `CloudBackendError.badRequest`。
    public func importSyncMasterKey(recoveryKey: String) async throws {
        let secret = try SyncMasterKey.decodeRecoveryKeyThrowing(recoveryKey)
        try await hydrateAccountIdentityIfNeeded()
        if testingConfiguration != nil {
            testingMasterSecret = secret
            return
        }
        CloudCredentialStore.saveE2EEMasterSecret(secret)
        guard CloudCredentialStore.loadE2EEMasterSecret() == secret else {
            throw CloudBackendError.badRequest("无法保存同步主密钥：本机安全存储不可用，请检查钥匙串权限后重试。")
        }
        setSyncKeySource(.importedRecoveryKey)
    }

    /// 导出当前本机同步主密钥对应的恢复密钥（无主密钥时返回 nil）。
    public func exportSyncRecoveryKey() -> String? {
        guard let secret = currentSyncCipher().masterSecret, !secret.isEmpty else { return nil }
        return SyncMasterKey.encodeRecoveryKey(secret)
    }

    private func setSyncKeySource(_ source: CloudCredentialStore.SyncMasterKeySource?) {
        // 测试注入实例不读写真实 App Group 配置。
        guard testingConfiguration == nil else { return }
        var cfg = CloudBackendConfig.load()
        cfg.syncKeySource = source?.rawValue
        cfg.save()
    }

    /// API Key 等仅携带凭证的会话可能还没有账号标识/e2eeSalt（LXE2 密钥材料绑定二者）。
    /// 在配置主密钥或同步前向 `/api/v1/me` 补齐，避免不同设备/登录方式派生出不一致的密钥。
    private func hydrateAccountIdentityIfNeeded() async throws {
        guard testingConfiguration == nil, isRealCloudAuthenticated else { return }
        let cfg = CloudBackendConfig.load()
        let hasBearerSession = currentSession.map { !$0.accessToken.isEmpty && !$0.accessToken.hasPrefix("lx_local_") } ?? false
        let apiKeyOnlySession = !hasBearerSession && !((activeAPIKey ?? "").isEmpty)
        let needsServerIdentity = cfg.userID.isEmpty || cfg.userID.hasPrefix("local-")
        let needsSalt = cfg.e2eeSalt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // API Key 会话没有登录响应可携带账号标识，可能是切换过 API Key 后残留旧账号的 userID/e2eeSalt；
        // 每次都向 /api/v1/me 确认当前凭证对应的账号，避免用错账号密钥加密/解密。
        if !apiKeyOnlySession && !needsServerIdentity && !needsSalt { return }
        let dict = try await requestJSON(method: "GET", path: "/api/v1/me", body: nil, requireAuth: true)
        // Cloudflare Worker 返回 { user: {...}, syncRecords, devices }；自建 Python 后端返回扁平用户对象。
        let user = (dict["user"] as? [String: Any]) ?? dict
        guard let uid = user["userID"] as? String, !uid.isEmpty else {
            throw CloudBackendError.serverError("无法获取账号同步标识（/api/v1/me），请稍后重试")
        }
        var updated = CloudBackendConfig.load()
        if apiKeyOnlySession || needsServerIdentity {
            if !updated.userID.isEmpty, updated.userID != uid {
                // 账号切换：清除上一账号的客户端主密钥与来源标记，fail closed 直到为新账号配置/导入密钥。
                CloudCredentialStore.saveE2EEMasterSecret(nil)
                updated.syncKeySource = nil
                updated.e2eeSalt = ""
            }
            updated.userID = uid
            if let email = user["email"] as? String, !email.isEmpty { updated.email = email }
            if let username = user["username"] as? String, !username.isEmpty { updated.username = username }
            if let prefix = user["apiKeyPrefix"] as? String, !prefix.isEmpty { updated.apiKeyPrefix = prefix }
            // 账号标识来自服务端时，盐也必须以服务端当前值为准（API Key 连接可能残留旧账号或本机档案盐）。
            if let salt = user["e2eeSalt"] as? String {
                updated.e2eeSalt = salt
            }
        } else if needsSalt, let salt = user["e2eeSalt"] as? String {
            updated.e2eeSalt = salt
        }
        updated.save()
    }

    /// 仅限显式 `migrateLegacyLXE1Records` 只读解密历史 LXE1 使用的旧派生材料。
    /// 正常 `sealPayloadStrictly` / `openPayloadIfNeeded` 永不调用；它由服务端可见的 e2eeSalt|userID
    /// （或旧 API Key）派生，因此只能用于一次性读取旧密文，绝不能用于任何上传/封装路径。
    private func legacyDecryptKeyMaterialForMigration() -> Data? {
        let cfg = testingConfiguration ?? CloudBackendConfig.load()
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

    /// 上传封装：非墓碑载荷一律使用当前客户端主密钥封装为 LXE2。
    /// 无主密钥时抛出可操作 `CloudBackendError.badRequest`，绝不回退 LXE1 / 服务端可见材料，也不透传魔数头。
    func sealPayloadStrictly(_ plaintext: Data) throws -> Data {
        try currentSyncCipher().seal(plaintext)
    }

    /// 正常读取：只接受当前客户端主密钥可解的 LXE2。
    /// LXE1、无头明文、未知格式或密钥不匹配均返回 nil，由 pull 计入 undecryptable 并禁止推进游标。
    func openPayloadIfNeeded(_ payload: Data) -> Data? {
        currentSyncCipher().open(payload)
    }

    /// 显式历史 LXE1 迁移（默认关闭）：
    /// - 只有显式传入 `allowLegacyRead: true` 才会用旧派生密钥**只读**解密 LXE1 记录；
    /// - 解出的明文立即用当前客户端主密钥重新封装为 LXE2，并以更高的 Lamport 时钟推送覆盖旧记录；
    /// - 无头明文、未知格式、解密失败或冲突记录不会被猜测迁移，只计入 failed；
    /// - 正常 pull 永远不会走这条路径。
    @discardableResult
    public func migrateLegacyLXE1Records(
        allowLegacyRead: Bool = false,
        namespaces: [SyncNamespace] = SyncNamespace.allCloudSyncNamespaces,
        maxPagesPerNamespace: Int = 100
    ) async throws -> LegacySyncMigrationReport {
        guard allowLegacyRead else {
            throw CloudBackendError.badRequest("历史 LXE1 迁移默认关闭：只有在明确确认需要迁移旧设备遗留密文时，才可显式传入 allowLegacyRead: true 执行只读解密并重新封装为 LXE2。")
        }
        try enforceSyncPrivacy()
        guard isRealCloudAuthenticated else {
            throw CloudBackendError.unauthorized("请先登录云端账号后再迁移历史同步记录")
        }
        let cipher = currentSyncCipher()
        guard cipher.hasMasterSecret else {
            throw CloudBackendError.badRequest(SyncEnvelopeCipher.missingMasterSecretMessage)
        }
        guard let legacyMaterial = legacyDecryptKeyMaterialForMigration() else {
            throw CloudBackendError.badRequest("缺少可用的历史 LXE1 派生材料（需要 e2eeSalt/userID 或 API Key），无法迁移旧密文。")
        }
        let deviceID = SyncInfra.deviceIdentity().deviceID
        var records: [SyncLegacyMigration.RawRecord] = []
        for ns in namespaces {
            var cursor: UInt64 = 0
            var pages = 0
            while pages < max(1, maxPagesPerNamespace) {
                pages += 1
                let path = "/api/v1/sync/pull?namespace=\(ns.rawValue)&since=\(cursor)&limit=100"
                let dict = try await requestJSON(method: "GET", path: path, body: nil, requireAuth: true)
                let rawChanges = (dict["changes"] as? [[String: Any]]) ?? []
                for item in rawChanges {
                    guard let nsName = item["namespace"] as? String,
                          let key = item["key"] as? String,
                          let b64 = item["ciphertext"] as? String,
                          let rawData = Data(base64Encoded: b64) else { continue }
                    records.append(SyncLegacyMigration.RawRecord(
                        namespace: SyncNamespace(rawValue: nsName),
                        key: key,
                        ciphertext: rawData,
                        lamportTS: (item["lamportTS"] as? NSNumber)?.uint64Value ?? 0,
                        deviceID: (item["deviceID"] as? String) ?? "",
                        tombstone: (item["tombstone"] as? Bool) ?? false,
                        schemaVersion: (item["schemaVersion"] as? NSNumber)?.intValue ?? 1
                    ))
                }
                let nextCursor = (dict["nextCursor"] as? NSNumber)?.uint64Value ?? cursor
                let hasMore = (dict["hasMore"] as? Bool) ?? false
                guard nextCursor > cursor else { break }
                cursor = nextCursor
                if !hasMore { break }
            }
        }
        let plan = try SyncLegacyMigration.makeMigrationPlan(
            records: records,
            cipher: cipher,
            legacyKeyMaterial: legacyMaterial,
            deviceID: deviceID
        )
        var migrated = 0
        var conflictCount = 0
        if !plan.changes.isEmpty {
            let result = try await pushChanges(plan.changes, alreadySealed: true)
            conflictCount = min(plan.changes.count, result.rawConflictCount)
            migrated = max(0, plan.changes.count - conflictCount)
        }
        return LegacySyncMigrationReport(
            scanned: plan.scanned,
            migrated: migrated,
            skippedNonLegacy: plan.skippedNonLegacy,
            failed: plan.failed + conflictCount
        )
    }

    public func pull(namespace: SyncNamespace, since: UInt64) async throws -> SyncPage {
        try enforceSyncPrivacy()
        guard namespace.isKnownCloudNamespace else {
            throw CloudBackendError.badRequest("未知同步命名空间，已拒绝拉取")
        }
        guard isRealCloudAuthenticated else {
            return SyncPage(changes: [], nextCursor: since, hasMore: false)
        }
        let path = "/api/v1/sync/pull?namespace=\(namespace.rawValue)&since=\(since)&limit=100"
        let dict = try await requestJSON(method: "GET", path: path, body: nil, requireAuth: true)
        let nextCursor = (dict["nextCursor"] as? NSNumber)?.uint64Value ?? since
        let hasMore = (dict["hasMore"] as? Bool) ?? false

        var undecryptableCount = 0
        var malformedCount = 0
        var changes: [SyncChange] = []
        let rawChangeValues: [Any]
        if let values = dict["changes"] as? [Any] {
            rawChangeValues = values
        } else if dict["changes"] == nil || (dict["changes"] as? NSNull) != nil {
            rawChangeValues = []
        } else {
            rawChangeValues = []
            malformedCount += 1
        }
        for value in rawChangeValues {
            guard let item = value as? [String: Any],
                  let parsed = SyncWireRecord.parse(item) else {
                malformedCount += 1
                continue
            }
            let openedData: Data
            if parsed.tombstone {
                openedData = parsed.rawCiphertext
            } else if let plain = openPayloadIfNeeded(parsed.rawCiphertext) {
                openedData = plain
            } else {
                undecryptableCount += 1
                continue
            }
            changes.append(SyncChange(
                namespace: parsed.namespace,
                key: parsed.key,
                ciphertext: openedData,
                lamportTS: parsed.lamportTS,
                deviceID: parsed.deviceID,
                tombstone: parsed.tombstone,
                schemaVersion: parsed.schemaVersion
            ))
        }
        // 结构损坏或无法解密都必须冻结游标，绝不静默推进游标跳过服务端记录。
        let blocked = undecryptableCount > 0 || malformedCount > 0
        return SyncPage(
            changes: changes,
            nextCursor: blocked ? since : nextCursor,
            hasMore: blocked ? false : hasMore,
            undecryptable: undecryptableCount,
            malformed: malformedCount
        )
    }

    public func push(_ changes: [SyncChange]) async throws -> [SyncConflict] {
        try enforceSyncPrivacy()
        guard isRealCloudAuthenticated, !changes.isEmpty else { return [] }
        return try await pushChanges(changes, alreadySealed: false).conflicts
    }

    /// 批量推送实现。
    /// - Parameter alreadySealed: true 时仅用于 `migrateLegacyLXE1Records`，其 `ciphertext` 已经是当前主密钥封装的 LXE2，
    ///   无需也无法被再次封装（再次封装会破坏迁移载荷）；普通 `push` 永远传 false。
    /// - Returns: 已解密的冲突列表，以及服务端返回的原始冲突条数（迁移时用于准确统计未被接受的记录）。
    private func pushChanges(_ changes: [SyncChange], alreadySealed: Bool) async throws -> (conflicts: [SyncConflict], rawConflictCount: Int) {
        for change in changes where !change.namespace.isKnownCloudNamespace || change.key.isEmpty {
            throw CloudBackendError.badRequest("同步记录命名空间或键无效，已拒绝上传")
        }
        if !alreadySealed, changes.contains(where: { !$0.tombstone }) {
            // fail closed 前置检查：缺少客户端主密钥时在发出任何网络请求前直接抛错、不上传任何内容。
            // 纯墓碑推送不含内容载荷，保持原行为（tombstone handling stays as-is）。
            guard currentSyncCipher().hasMasterSecret else {
                throw CloudBackendError.badRequest(SyncEnvelopeCipher.missingMasterSecretMessage)
            }
        }
        var allConflicts: [SyncConflict] = []
        var rawConflictCount = 0
        var offset = 0
        while offset < changes.count {
            try enforceSyncPrivacy()
            let end = min(offset + Self.maxPushBatchSize, changes.count)
            let chunk = changes[offset..<end]
            let serialized: [[String: Any]] = try chunk.map { c in
                let encrypted: Data
                if c.tombstone {
                    encrypted = c.ciphertext
                } else if alreadySealed {
                    encrypted = c.ciphertext
                } else {
                    encrypted = try sealPayloadStrictly(c.ciphertext)
                }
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
            let rawConflictItems: [Any]
            switch dict["conflicts"] {
            case nil:
                rawConflictItems = []
            case let items as [Any]:
                rawConflictItems = items
            default:
                throw CloudBackendError.malformedSyncRecord("同步冲突响应格式无效")
            }
            rawConflictCount += rawConflictItems.count
            for element in rawConflictItems {
                guard let item = element as? [String: Any],
                      let nsRaw = item["namespace"] as? String, !nsRaw.isEmpty,
                      let key = item["key"] as? String, !key.isEmpty,
                      let srv = item["serverRecord"] as? [String: Any] else {
                    throw CloudBackendError.malformedSyncRecord("同步冲突记录缺少必要字段")
                }
                let ns = SyncNamespace(rawValue: nsRaw)
                guard ns.isKnownCloudNamespace else {
                    throw CloudBackendError.malformedSyncRecord("同步冲突记录命名空间无效")
                }
                if let innerNs = srv["namespace"] as? String, innerNs != nsRaw {
                    throw CloudBackendError.malformedSyncRecord("同步冲突记录命名空间不一致")
                }
                if let innerKey = srv["key"] as? String, innerKey != key {
                    throw CloudBackendError.malformedSyncRecord("同步冲突记录键不一致")
                }
                var normalized = srv
                normalized["namespace"] = nsRaw
                normalized["key"] = key
                guard let parsed = SyncWireRecord.parse(normalized) else {
                    throw CloudBackendError.malformedSyncRecord("同步冲突记录结构或 base64 无效")
                }
                let openedData: Data
                if parsed.tombstone {
                    openedData = parsed.rawCiphertext
                } else if let plain = openPayloadIfNeeded(parsed.rawCiphertext) {
                    openedData = plain
                } else {
                    throw CloudBackendError.malformedSyncRecord("同步冲突记录无法用当前主密钥解密")
                }
                let record = SyncChange(
                    namespace: parsed.namespace,
                    key: parsed.key,
                    ciphertext: openedData,
                    lamportTS: parsed.lamportTS,
                    deviceID: parsed.deviceID,
                    tombstone: parsed.tombstone,
                    schemaVersion: parsed.schemaVersion
                )
                allConflicts.append(SyncConflict(namespace: parsed.namespace, key: parsed.key, serverRecord: record))
            }
            offset = end
        }
        return (allConflicts, rawConflictCount)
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
    /// 缺少客户端同步主密钥时 fail closed：在采集/上传任何数据前抛错，不发起网络请求。
    @discardableResult
    public func syncAllImportantDataAndHabits() async throws -> SyncRunReport {
        try enforceSyncPrivacy()
        guard isRealCloudAuthenticated else { throw CloudBackendError.unauthorized("当前尚未登录云端账号，请先点上方「登录」连接国内云端后再同步") }
        // 先检查主密钥：未配置时立即 fail closed，不发起任何网络请求。
        guard currentSyncCipher().hasMasterSecret else {
            throw CloudBackendError.badRequest(SyncEnvelopeCipher.missingMasterSecretMessage)
        }
        try await hydrateAccountIdentityIfNeeded()
        let settingsSnapshot = LingxiSettings.load()
        let engine = SyncEngine(sync: self, source: SyncEngine.makeFullSyncSource())
        let report = try await engine.syncNow()
        if isAuthorized && !settingsSnapshot.incognitoModeEnabled {
            _ = try? await syncTypingHabitsWithServer()
        }

        var cfg = CloudBackendConfig.load()
        cfg.lastSyncedAt = Date()
        cfg.lastSyncSummary = "推送 \(report.pushed) 项 · 拉取 \(report.pulled) 项 · 应用 \(report.applied) 项"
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

        // 内容保密防线：严禁向云端上传任何明文个人词库或自定义短语，仅在端侧计算聚合领域统计后同步计数与语气偏好
        // （同步元数据如命名空间、键名、时间戳、设备标识仍对服务端可见）。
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

    /// 修改账号密码并重新加密同步数据（P0-6）。
    /// - 必须验证当前密码；服务端成功后吊销全部会话并轮换 API Key，客户端保存新 API Key 后用新密码重新登录获取新 sid 会话。
    /// - 密码派生账号（兼容既有账号）：轮换服务端 e2eeSalt，用新密码+新盐经 PBKDF2 派生新主密钥并全量重加密。
    /// - 已配置独立随机/导入恢复密钥的账号：请求服务端 `rotateE2EESalt: false` 以保留原盐与原主密钥；
    ///   若自建 Python 后端仍强制换盐（返回的新盐不同），则按换盐处理：先在旧盐下全量拉取合并，
    ///   再切到新盐用同一主密钥全量重加密推送，其他设备需重新登录以获取新盐。
    public func changePasswordAndRotateKey(newPassword: String, currentPassword: String) async throws -> String {
        guard !currentPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudBackendError.badRequest("请输入当前密码以验证身份")
        }
        guard newPassword.count >= 8 else {
            throw CloudBackendError.badRequest("新密码长度不能少于 8 位")
        }
        let oldCfg = CloudBackendConfig.load()
        let oldSalt = oldCfg.e2eeSalt
        let existingSource = oldCfg.syncKeySource.flatMap {
            CloudCredentialStore.SyncMasterKeySource(rawValue: $0)
        }
        let keepsIndependentKey = (existingSource == .randomRecoveryKey || existingSource == .importedRecoveryKey)
            && CloudCredentialStore.loadE2EEMasterSecret() != nil
        if isRealCloudAuthenticated && isSyncKeyConfigured {
            // 1. 轮换前仅重置游标（保留本地已同步记录指纹防误覆写远端），用旧密钥全量拉取合并其他设备的云端记录
            let ledgerStore = SyncLedgerStore()
            var preRotateLedger = ledgerStore.load()
            preRotateLedger.cursors = [:]
            ledgerStore.save(preRotateLedger)
            _ = try await SyncEngine(sync: self, source: SyncEngine.makeFullSyncSource()).syncNow()
        }
        let dict = try await requestJSON(
            method: "POST",
            path: "/api/v1/auth/password/change",
            body: [
                "currentPassword": currentPassword,
                "newPassword": newPassword,
                "rotateE2EESalt": !keepsIndependentKey
            ],
            requireAuth: true,
            allowRetryOn401: false
        )
        let newSalt = (dict["newE2eeSalt"] as? String) ?? (dict["e2eeSalt"] as? String) ?? ""
        let reportedSalt = newSalt.isEmpty ? oldSalt : newSalt
        // 2. 服务端已吊销该账号全部会话并轮换 API Key：先保存新 API Key / 前缀，再用新密码重新登录换取新 sid 会话。
        if let rawAPIKey = dict["apiKey"] as? String, !rawAPIKey.isEmpty {
            CloudCredentialStore.saveAPIKey(rawAPIKey)
        }
        if let apiKeyPrefix = dict["apiKeyPrefix"] as? String, !apiKeyPrefix.isEmpty {
            var keyCfg = CloudBackendConfig.load()
            keyCfg.apiKeyPrefix = apiKeyPrefix
            keyCfg.save()
        }
        let reloginAccount = oldCfg.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? oldCfg.username.trimmingCharacters(in: .whitespacesAndNewlines)
            : oldCfg.email.trimmingCharacters(in: .whitespacesAndNewlines)
        var reloginError: Error?
        if !reloginAccount.isEmpty {
            do {
                _ = try await login(account: reloginAccount, password: newPassword, allowOfflineFallback: false)
            } catch {
                // 密码已在服务端生效、旧会话已全部吊销：即使重新登录暂时失败（如网络抖动），仍继续完成本地盐与主密钥迁移。
                reloginError = error
            }
        }
        if keepsIndependentKey && reportedSalt == oldSalt {
            // 服务端保留了盐：主密钥与盐均未变化，无需重加密，其他设备无需重新登录。
            if let reloginError { throw reloginError }
            return newSalt
        }
        if !newSalt.isEmpty {
            var cfg = CloudBackendConfig.load()
            cfg.e2eeSalt = newSalt
            cfg.save()
            if !keepsIndependentKey {
                // 仅密码派生账号随密码/盐轮换主密钥；独立恢复密钥账号在强制换盐时保留原主密钥。
                installPasswordDerivedMasterSecretIfPersisted(password: newPassword, cfg: cfg)
            }
            // 3. 清空同步账本游标，用当前主密钥（+当前盐）全量重加密推送所有本地+刚拉回的数据
            SyncLedgerStore().save(SyncLedger())
            if reloginError == nil {
                _ = try await syncAllImportantDataAndHabits()
            }
        }
        if let reloginError { throw reloginError }
        return newSalt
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

    internal func requestJSON(
        method: String,
        path: String,
        body: [String: Any]?,
        requireAuth: Bool,
        allowRetryOn401: Bool = true,
        originatedFromSync: Bool = false,
        skipRefresh: Bool = false
    ) async throws -> [String: Any] {
        // 同步派生的刷新请求与同步本身共享门禁；显式账号操作保持原行为。
        var requiresSyncPrivacy: Bool {
            originatedFromSync || path.hasPrefix("/api/v1/sync/") || (path == "/api/v1/auth/refresh" && refreshRequiresSyncPrivacy)
        }
        if requiresSyncPrivacy { try enforceSyncPrivacy() }
        if requireAuth, !skipRefresh, path != "/api/v1/auth/refresh", let session = currentSession, session.needsRefresh, !session.accessToken.hasPrefix("lx_local_") {
            _ = try? await refreshSessionIfNeeded(originatedFromSync: requiresSyncPrivacy)
            if requiresSyncPrivacy { try enforceSyncPrivacy() }
        }

        let baseURL = (testingConfiguration ?? CloudBackendConfig.load()).normalizedBaseURL
        let isDefaultCloud = (baseURL == CloudBackendConfig.defaultCloudServerURL)

        var rawBodyData = Data()
        if let body {
            rawBodyData = try JSONSerialization.data(withJSONObject: body)
        }
        let headers = buildAuthHeaders(rawBodyData: rawBodyData, requireAuth: requireAuth)

        var statusCode: Int?
        var responseData: Data?
        var lastNetError: Error?
        NetworkAuditTracker.record(.cloudSync)

        // 通道 1：标准 URLSession（关闭易被国内运营商限速的 HTTP/3 QUIC，纯 TCP TLS 1.3 直连）
        func tryURLSession(base: String) async throws -> (Int, Data) {
            if requiresSyncPrivacy { try enforceSyncPrivacy() }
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
            let (data, response) = try await urlSession.data(for: req)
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
            if requiresSyncPrivacy { try enforceSyncPrivacy() }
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
            if requiresSyncPrivacy { try enforceSyncPrivacy() }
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

        if httpCode == 401, requireAuth, allowRetryOn401, !skipRefresh, let session = currentSession, !session.refreshToken.isEmpty, !session.refreshToken.hasPrefix("lx_local_") {
            if requiresSyncPrivacy { try enforceSyncPrivacy() }
            let payload: [String: Any] = ["refreshToken": session.refreshToken]
            if let refreshedDict = try? await requestJSON(method: "POST", path: "/api/v1/auth/refresh", body: payload, requireAuth: false, allowRetryOn401: false, originatedFromSync: requiresSyncPrivacy),
               !refreshedDict.isEmpty {
                if requiresSyncPrivacy { try enforceSyncPrivacy() }
                _ = try persistAuthResponse(refreshedDict)
                return try await requestJSON(method: method, path: path, body: body, requireAuth: requireAuth, allowRetryOn401: false, originatedFromSync: requiresSyncPrivacy)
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
