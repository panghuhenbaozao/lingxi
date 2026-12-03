import Foundation

/// 每个连接、每把 Key 的余额查询状态。只保存在内存里：不写 Key，不改 AI 配置，不影响配置交接。
/// 全程在主线程维护状态；网络请求在后台执行，结果回到主线程更新。
@MainActor
final class AIServiceBalanceStore: ObservableObject {
    static let shared = AIServiceBalanceStore()

    enum Status: Equatable {
        case unsupported
        case notQueried
        case loading
        case loaded(AIServiceBalanceInfo, Date)
        case failed(String, Date)
    }

    @Published private(set) var statuses: [String: Status] = [:]
    private var attempts: [String: Date] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    func status(for service: AIProviderProfile, key: String) -> Status {
        guard AIServiceBalance.endpoint(for: service) != nil else { return .unsupported }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notQueried }
        return statuses[AIBalanceRefreshPolicy.cacheKey(service: service, key: trimmed)] ?? .notQueried
    }

    /// 自动刷新遵循五分钟节流（失败也算）；用户主动下拉刷新时可传 force: true 立即查询。
    @discardableResult
    func refresh(_ service: AIProviderProfile, key: String, now: Date = Date(), force: Bool = false) -> Task<Void, Never>? {
        guard let endpoint = AIServiceBalance.endpoint(for: service) else { return nil }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cacheKey = AIBalanceRefreshPolicy.cacheKey(service: service, key: trimmed)
        if let existing = tasks[cacheKey] { return existing }
        guard force || AIBalanceRefreshPolicy.shouldRefresh(lastAttempt: attempts[cacheKey], now: now) else { return nil }
        attempts[cacheKey] = now
        let previous = statuses[cacheKey]
        statuses[cacheKey] = .loading
        let task = Task { [weak self] in
            var result: Status
            do {
                result = .loaded(try await AIServiceBalance.fetch(endpoint, key: trimmed), Date())
            } catch is CancellationError {
                result = previous ?? .notQueried
            } catch let error as AIServiceBalanceError {
                result = .failed(error.message, Date())
            } catch {
                result = .failed(AIServiceBalanceError.network.message, Date())
            }
            let cancelled = Task.isCancelled
            let outcome = cancelled ? (previous ?? .notQueried) : result
            guard let self else { return }
            self.tasks[cacheKey] = nil
            if cancelled { self.attempts[cacheKey] = nil }
            self.statuses[cacheKey] = outcome
        }
        tasks[cacheKey] = task
        return task
    }

    func refreshAll(_ config: AIConfig, force: Bool = false) {
        for service in config.profiles {
            for key in service.apiKeys { _ = refresh(service, key: key, force: force) }
        }
    }

    func refreshAllAndWait(_ config: AIConfig, force: Bool = true) async {
        var pending: [Task<Void, Never>] = []
        for service in config.profiles {
            for key in service.apiKeys {
                if let task = refresh(service, key: key, force: force) {
                    pending.append(task)
                }
            }
        }
        for task in pending {
            await task.value
        }
    }

    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
    }

    /// 当前 AI 卡片上显示的一句话：余额、额度或「余额未知」
    func summary(for service: AIProviderProfile) -> String? {
        guard AIServiceBalance.endpoint(for: service) != nil, let key = service.apiKeys.first else { return nil }
        return Self.describe(status(for: service, key: key))
    }

    static func describe(_ status: Status) -> String? {
        switch status {
        case .unsupported, .notQueried: return nil
        case .loading: return "正在查询余额…"
        case .failed(let message, _): return message
        case .loaded(let info, _): return describe(info)
        }
    }

    static func describe(_ info: AIServiceBalanceInfo) -> String {
        switch info.kind {
        case .prepaid:
            let amounts = info.amounts.map { amount(amount: $0.total, currency: $0.currency) }.joined(separator: " · ")
            let text = amounts.isEmpty ? "余额未返回金额" : "余额 " + amounts
            return info.isAvailable ? text : text + " · 余额不足，无法调用"
        case .keyLimit:
            var parts: [String] = []
            if info.isUnlimited {
                parts.append("这个 Key 没有额度上限")
            } else if let remaining = info.limitRemaining {
                parts.append("剩余额度 " + amount(amount: remaining, currency: "USD"))
            }
            if let monthly = info.usageMonthly {
                parts.append("本月已用 " + amount(amount: monthly, currency: "USD"))
            }
            if !info.isAvailable { parts.append("额度已用完") }
            return parts.isEmpty ? "额度信息未返回" : parts.joined(separator: " · ")
        }
    }

    static func amount(amount: Decimal, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.locale = Locale(identifier: "zh_CN")
        let number = formatter.string(from: amount as NSDecimalNumber) ?? "\(amount)"
        switch currency {
        case "CNY": return "¥" + number
        case "USD": return "$" + number
        default: return number + " " + currency
        }
    }
}
