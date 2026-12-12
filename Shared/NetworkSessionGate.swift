import Foundation

// MARK: - 出网闸门与唯一 URLSession 工厂

/// 全仓库唯一的 `URLSession` 工厂 + 出网闸门。
///
/// 隐私承诺不能只靠各调用点自觉记账——那只是计数器，新增一个调用点就会漏记，
/// 「未授权零上传」也就无从证明。因此**所有出网建连必须经过这里**：
/// 无痕模式、密码/安全输入框、或未获授权时直接拒绝建连（fail-closed），
/// 从机制上保证一个字节都不会发出去，而不是依赖调用方记得判断开关。
///
/// 绕过本工厂直接 `URLSession(...)` 会被 `Tools/ci_guardrails.py` 判为 error。
///
/// 会话按分类缓存以复用 HTTP/2 与 TLS（降低连续请求首字延迟）。缓存只影响**复用**：
/// 每次出网都会重新裁决授权，授权状态变化后绝不会把旧会话交给调用方。
public enum NetworkSessionGate {

    private static let cacheLock = NSLock()
    private static var cachedSessions: [NetworkAuditCategory: URLSession] = [:]
    private static var cachedSignatures: [NetworkAuditCategory: String] = [:]

    /// 分类 → 隐私动作。新增 `NetworkAuditCategory` 时必须同时补映射与测试。
    private static func privacyAction(for category: NetworkAuditCategory) -> PrivacyAction {
        switch category {
        case .ai, .modelDiscovery, .balance:
            // 用户主动发起的 AI 调用：无痕模式下仍然允许（与 PrivacyGate 既有裁决一致），
            // 内容是否落历史由存储层门禁负责。
            return .callAI
        case .cloudSync, .relay:
            // 数据离开本机：无痕模式一律拒绝，且必须已登录云账号。
            return .syncToCloud
        case .voiceLocal:
            // 本机回环（127.0.0.1）：数据不离开设备，不属于外网出网；
            // 密码框内仍然拒绝；无痕下放行（语音输入本身要能工作，历史落盘由存储层拦截）。
            return .localVoiceLoopback
        }
    }

    /// 出网前的强制裁决。返回 false 表示必须被拦截：调用方不得建连、不得发出任何字节。
    public static func authorize(_ category: NetworkAuditCategory, isSecureField: Bool = false) -> Bool {
        let settings = LingxiSettings.load()
        let context = PrivacyContext(
            isFullAccess: true,
            isIncognito: settings.incognitoModeEnabled,
            isSecureField: isSecureField,
            isTypingStatsEnabled: settings.typingStatsEnabled,
            // 「是否要同步」这个偏好由调用方决定（自动同步会先查 autoSyncEnabled），
            // 闸门负责的是无痕 / 安全输入框 / 未配置这些隐私与授权维度。
            isCloudSyncEnabled: true,
            isAIConfigured: AIConfig.load().isConfigured
        )
        return PrivacyGate.enforce(privacyAction(for: category), in: context)
    }

    /// 该分类受哪条隐私规则保护（供诊断页自证）。
    public static func privacyActionName(for category: NetworkAuditCategory) -> String {
        privacyAction(for: category).displayName
    }

    /// 受门禁保护的共享配置：无磁盘缓存、无 Cookie、短超时，避免敏感数据落盘或被复用。
    static func baseConfiguration(for category: NetworkAuditCategory) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 180
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return cfg
    }

    /// 授权状态指纹：设置变化后缓存失效，避免复用「改变量之前」建好的会话。
    private static func authorizationSignature(_ category: NetworkAuditCategory) -> String {
        let settings = LingxiSettings.load()
        return "\(settings.incognitoModeEnabled)|\(settings.typingStatsEnabled)|\(AIConfig.load().isConfigured)"
    }

    /// 创建（或复用）受门禁保护的会话。未授权时返回 nil（fail-closed），调用方必须放弃本次出网。
    public static func makeSession(
        category: NetworkAuditCategory,
        configuration: URLSessionConfiguration? = nil,
        delegate: URLSessionDelegate? = nil,
        delegateQueue: DispatchQueue? = nil
    ) -> URLSession? {
        guard authorize(category) else { return nil }
        let signature = authorizationSignature(category)
        cacheLock.lock()
        if delegate == nil,
           let existing = cachedSessions[category],
           cachedSignatures[category] == signature {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()
        NetworkAuditTracker.record(category)
        let created: URLSession
        if let delegate {
            // 带 delegate 的会话由调用方自行管理生命周期（通常用完即 invalidate），不进缓存，
            // 否则调用方的 invalidate 会把缓存里的会话一起废掉。
            created = URLSession(
                configuration: configuration ?? baseConfiguration(for: category),
                delegate: delegate,
                delegateQueue: delegateQueue
            )
            return created
        }
        created = URLSession(configuration: configuration ?? baseConfiguration(for: category))
        cacheLock.lock()
        cachedSessions[category] = created
        cachedSignatures[category] = signature
        cacheLock.unlock()
        return created
    }

    /// 丢弃缓存会话（设置变更后调用，强制下次出网重新建连）。
    public static func invalidateCachedSessions() {
        cacheLock.lock()
        for session in cachedSessions.values {
            session.finishTasksAndInvalidate()
        }
        cachedSessions.removeAll(keepingCapacity: false)
        cachedSignatures.removeAll(keepingCapacity: false)
        cacheLock.unlock()
    }

    /// 建连 + 一次性数据请求。未授权时抛错，绝不发出请求。
    public static func data(
        for request: URLRequest,
        category: NetworkAuditCategory,
        isSecureField: Bool = false
    ) async throws -> (Data, URLResponse) {
        guard authorize(category, isSecureField: isSecureField) else {
            throw NetworkGateError.denied(category)
        }
        guard let session = makeSession(category: category) else {
            throw NetworkGateError.denied(category)
        }
        return try await session.data(for: request)
    }

    /// 建连 + 流式（SSE 等）请求。未授权时抛错，绝不发出请求。
    public static func bytes(
        for request: URLRequest,
        category: NetworkAuditCategory,
        isSecureField: Bool = false
    ) async throws -> (URLSession.AsyncBytes, URLResponse) {
        guard authorize(category, isSecureField: isSecureField) else {
            throw NetworkGateError.denied(category)
        }
        guard let session = makeSession(category: category) else {
            throw NetworkGateError.denied(category)
        }
        return try await session.bytes(for: request)
    }
}

/// 出网闸门拒绝时的错误。文案面向用户，绝不包含 URL、密钥或正文。
public enum NetworkGateError: Error, Equatable {
    case denied(NetworkAuditCategory)

    public var message: String {
        switch self {
        case .denied(let category):
            return "已按隐私设置拦截本次\(category.displayName)：\(PrivacyGate.message(for: .incognito))"
        }
    }
}
