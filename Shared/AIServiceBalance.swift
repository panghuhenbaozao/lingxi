import CryptoKit
import Foundation

/// 一种币种的余额。金额保留服务商给出的精度，不同币种不相加。
struct AIBalanceAmount: Codable, Equatable {
    let currency: String
    let total: Decimal
    let granted: Decimal?
    let toppedUp: Decimal?
}

/// 服务商返回的余额或额度。DeepSeek 是预付费余额；OpenRouter 是这个 Key 的额度上限和用量。
struct AIServiceBalanceInfo: Codable, Equatable {
    enum Kind: String, Codable {
        case prepaid
        case keyLimit
    }

    var kind: Kind
    var amounts: [AIBalanceAmount] = []
    /// DeepSeek：余额是否足够发起请求
    var isAvailable = true
    /// OpenRouter：额度上限与剩余额度（美元计价的 credits），都为空表示这个 Key 没有上限
    var limit: Decimal? = nil
    var limitRemaining: Decimal? = nil
    var usageMonthly: Decimal? = nil
    var usageTotal: Decimal? = nil
    var isFreeTier = false

    var isUnlimited: Bool { kind == .keyLimit && limit == nil && limitRemaining == nil }
}

enum AIServiceBalanceError: Error, Equatable {
    case unsupported
    case missingKey
    case malformed
    case http(Int)
    case network

    var message: String {
        switch self {
        case .unsupported: return "这个服务不支持查询余额"
        case .missingKey: return "需要先填写 Key"
        case .malformed: return "余额未知：服务商返回的数据无法识别"
        case .http(401), .http(403): return "余额未知：Key 无效或没有查询权限"
        case .http(let code): return "余额未知：查询失败（\(code)）"
        case .network: return "余额未知：网络不通"
        }
    }
}

/// 余额查询只发往已核实的官方地址，只用这个服务自己的 Key。
/// 中转站即使选的是同一家预设，也不会把中转 Key 发给官方。
enum AIServiceBalance {
    enum Endpoint: String, Equatable, CaseIterable {
        case deepSeek
        case openRouter

        var host: String {
            switch self {
            case .deepSeek: return "api.deepseek.com"
            case .openRouter: return "openrouter.ai"
            }
        }

        var url: URL? {
            switch self {
            case .deepSeek: return URL(string: "https://api.deepseek.com/user/balance")
            case .openRouter: return URL(string: "https://openrouter.ai/api/v1/key")
            }
        }

        var title: String {
            switch self {
            case .deepSeek: return "DeepSeek 账户余额"
            case .openRouter: return "OpenRouter Key 额度"
            }
        }
    }

    static func endpoint(for service: AIProviderProfile) -> Endpoint? {
        guard service.provider == .openAICompatible,
              let components = URLComponents(string: service.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              let host = components.host?.lowercased(),
              components.port == nil || components.port == 443 else { return nil }
        return Endpoint.allCases.first { $0.host == host }
    }

    static func decodeDeepSeek(_ data: Data) throws -> AIServiceBalanceInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIServiceBalanceError.malformed
        }
        let items = root["balance_infos"] as? [[String: Any]] ?? []
        var amounts: [AIBalanceAmount] = []
        for item in items {
            guard let currency = (item["currency"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !currency.isEmpty, currency.count <= 8,
                  let total = decimal(item["total_balance"]) else { continue }
            amounts.append(AIBalanceAmount(currency: currency.uppercased(), total: total,
                                           granted: decimal(item["granted_balance"]),
                                           toppedUp: decimal(item["topped_up_balance"])))
        }
        guard let available = boolean(root["is_available"]) else { throw AIServiceBalanceError.malformed }
        return AIServiceBalanceInfo(kind: .prepaid, amounts: amounts, isAvailable: available)
    }

    static func decodeOpenRouter(_ data: Data) throws -> AIServiceBalanceInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = root["data"] as? [String: Any] else {
            throw AIServiceBalanceError.malformed
        }
        let expectedKeys = ["limit", "limit_remaining", "usage", "usage_monthly", "is_free_tier"]
        guard expectedKeys.contains(where: { body[$0] != nil }) else {
            throw AIServiceBalanceError.malformed
        }
        func validatedDecimal(_ key: String) throws -> Decimal? {
            guard let raw = body[key], !(raw is NSNull) else { return nil }
            guard let parsed = decimal(raw) else { throw AIServiceBalanceError.malformed }
            return parsed
        }
        // limit 为 null 表示没有上限，不能当成 0；其余数值字段出现畸形值时直接判为无法识别
        let limit = try validatedDecimal("limit")
        let remaining = try validatedDecimal("limit_remaining")
        let usageMonthly = try validatedDecimal("usage_monthly")
        let usageTotal = try validatedDecimal("usage")
        if let rawFree = body["is_free_tier"], !(rawFree is NSNull), boolean(rawFree) == nil {
            throw AIServiceBalanceError.malformed
        }
        return AIServiceBalanceInfo(kind: .keyLimit, isAvailable: remaining.map { $0 > 0 } ?? true,
                                    limit: limit, limitRemaining: remaining,
                                    usageMonthly: usageMonthly,
                                    usageTotal: usageTotal,
                                    isFreeTier: boolean(body["is_free_tier"]) ?? false)
    }

    static func fetch(_ endpoint: Endpoint, key rawKey: String, timeout: TimeInterval = 15) async throws -> AIServiceBalanceInfo {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIServiceBalanceError.missingKey }
        guard let requestURL = endpoint.url else { throw AIServiceBalanceError.network }
        var request = URLRequest(url: requestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        // 出网必须经过唯一工厂：无痕/未授权时拿不到会话，直接判网络失败（fail-closed）。
        guard let session = NetworkSessionGate.makeSession(
            category: .balance,
            configuration: configuration,
            delegate: RedirectBlocker(),
            delegateQueue: nil
        ) else {
            throw AIServiceBalanceError.network
        }
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw AIServiceBalanceError.network
        }
        guard let http = response as? HTTPURLResponse,
              http.url?.host?.lowercased() == endpoint.host else { throw AIServiceBalanceError.network }
        guard (200..<300).contains(http.statusCode) else { throw AIServiceBalanceError.http(http.statusCode) }
        guard data.count <= 64 * 1024 else { throw AIServiceBalanceError.malformed }
        switch endpoint {
        case .deepSeek: return try decodeDeepSeek(data)
        case .openRouter: return try decodeOpenRouter(data)
        }
    }

    private static func decimal(_ value: Any?) -> Decimal? {
        switch value {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 32,
                  let number = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")),
                  !number.isNaN else { return nil }
            return number
        case let number as NSNumber:
            // JSON 里的 true/false 也会被解析成 NSNumber，不能当成金额
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let value = number.decimalValue
            return value.isNaN ? nil : value
        default:
            return nil
        }
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// 带 Key 的请求不跟随重定向，避免 Authorization 被带到别的主机。
    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

/// 余额刷新节流：同一连接的同一把 Key 五分钟内只查一次，失败也算一次。
enum AIBalanceRefreshPolicy {
    static let minimumInterval: TimeInterval = 300

    /// 只保存哈希，不保存 Key 原文
    static func cacheKey(service: AIProviderProfile, key: String) -> String {
        let normalizedURL = AIConfig.normalizedServiceURL(service.baseURL)
        let value = [service.provider.rawValue, normalizedURL, key.trimmingCharacters(in: .whitespacesAndNewlines)]
            .joined(separator: "|")
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func shouldRefresh(lastAttempt: Date?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= minimumInterval || now < lastAttempt
    }
}
