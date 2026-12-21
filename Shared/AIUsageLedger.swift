import Foundation

/// 用量来自哪个进程。旧版本记录没有来源，标为 legacy，不猜测是 App 还是键盘。
enum AIUsageSource: String, Codable, CaseIterable, Identifiable {
    case app
    case keyboard
    case legacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: return "App"
        case .keyboard: return "键盘"
        case .legacy: return "升级前"
        }
    }

    /// 键盘扩展的包以 .appex 结尾
    static var current: AIUsageSource {
        Bundle.main.bundleURL.pathExtension.lowercased() == "appex" ? .keyboard : .app
    }
}

/// AI 单次调用消耗与延迟账本记录（纯数值元数据，不含原文；兼容真实 Token 与字符统计）。
struct AIUsageLedgerEntry: Codable, Identifiable, Equatable {
    static let maximumField = 1_000_000_000

    var id: String = UUID().uuidString
    var timestamp: Int = Int(Date().timeIntervalSince1970)
    /// 保留亚秒时间戳，避免清除后同一秒内的新调用因整数截断被误丢弃；旧 JSON 缺省为 nil。
    var timestampSeconds: Double? = nil
    var provider: String
    var model: String
    var feature: String
    var thinkingMode: String
    var ttftMs: Int
    var totalMs: Int
    var inputChars: Int
    var outputChars: Int
    var thoughtChars: Int
    var promptTokens: Int? = nil
    var completionTokens: Int? = nil
    var reasoningTokens: Int? = nil
    /// 实际回答的服务（改用备用服务时记备用服务）；旧记录为空
    var serviceID: String? = nil
    var serviceName: String? = nil
    var source: AIUsageSource = .legacy

    private static func clamp(_ value: Int) -> Int {
        min(maximumField, max(0, value))
    }

    init(
        id: String = UUID().uuidString,
        timestamp: Int? = nil,
        timestampSeconds: Double? = nil,
        provider: String,
        model: String,
        feature: String,
        thinkingMode: String,
        ttftMs: Int,
        totalMs: Int,
        inputChars: Int,
        outputChars: Int,
        thoughtChars: Int,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        reasoningTokens: Int? = nil,
        serviceID: String? = nil,
        serviceName: String? = nil,
        source: AIUsageSource = .current
    ) {
        self.id = id
        if let explicit = timestamp {
            self.timestamp = explicit
            self.timestampSeconds = timestampSeconds
        } else {
            let nowSec = timestampSeconds ?? Date().timeIntervalSince1970
            self.timestamp = Int(nowSec)
            self.timestampSeconds = nowSec
        }
        self.provider = provider
        self.model = model
        self.feature = feature
        self.thinkingMode = thinkingMode
        self.ttftMs = Self.clamp(ttftMs)
        self.totalMs = Self.clamp(totalMs)
        self.inputChars = Self.clamp(inputChars)
        self.outputChars = Self.clamp(outputChars)
        self.thoughtChars = Self.clamp(thoughtChars)
        self.promptTokens = promptTokens.map(Self.clamp)
        self.completionTokens = completionTokens.map(Self.clamp)
        self.reasoningTokens = reasoningTokens.map(Self.clamp)
        self.serviceID = serviceID
        self.serviceName = serviceName
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        timestamp = try c.decodeIfPresent(Int.self, forKey: .timestamp) ?? Int(Date().timeIntervalSince1970)
        if let rawSeconds = try c.decodeIfPresent(Double.self, forKey: .timestampSeconds), rawSeconds.isFinite {
            timestampSeconds = rawSeconds
        } else {
            timestampSeconds = nil
        }
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        feature = try c.decodeIfPresent(String.self, forKey: .feature) ?? ""
        thinkingMode = try c.decodeIfPresent(String.self, forKey: .thinkingMode) ?? "auto"
        ttftMs = Self.clamp(try c.decodeIfPresent(Int.self, forKey: .ttftMs) ?? 0)
        totalMs = Self.clamp(try c.decodeIfPresent(Int.self, forKey: .totalMs) ?? 0)
        inputChars = Self.clamp(try c.decodeIfPresent(Int.self, forKey: .inputChars) ?? 0)
        outputChars = Self.clamp(try c.decodeIfPresent(Int.self, forKey: .outputChars) ?? 0)
        thoughtChars = Self.clamp(try c.decodeIfPresent(Int.self, forKey: .thoughtChars) ?? 0)
        promptTokens = try c.decodeIfPresent(Int.self, forKey: .promptTokens).map(Self.clamp)
        completionTokens = try c.decodeIfPresent(Int.self, forKey: .completionTokens).map(Self.clamp)
        reasoningTokens = try c.decodeIfPresent(Int.self, forKey: .reasoningTokens).map(Self.clamp)
        serviceID = try c.decodeIfPresent(String.self, forKey: .serviceID)
        serviceName = try c.decodeIfPresent(String.self, forKey: .serviceName)
        source = (try? c.decodeIfPresent(AIUsageSource.self, forKey: .source)) ?? .legacy
    }

    var totalReportedTokens: Int {
        min(AIUsageTotals.maximum, (promptTokens ?? 0) + (completionTokens ?? 0))
    }

    var date: Date { Date(timeIntervalSince1970: timestampSeconds ?? TimeInterval(timestamp)) }

    /// 服务维度的键：新记录用服务 id；旧记录只知道协议。
    var serviceKey: String {
        if let serviceID, !serviceID.isEmpty { return serviceID }
        return "provider:" + provider
    }
}

/// 一组调用的计数。费用以百万分之一美元的整数保存，合并时不会产生浮点误差。
struct AIUsageTotals: Codable, Equatable {
    var calls = 0
    var inputChars = 0
    var outputChars = 0
    var thoughtChars = 0
    /// 有接口返回的真实 Token 就用真实值，没有就按字数估算
    var tokens = 0
    /// 其中按字数估算 Token 的调用次数
    var estimatedTokenCalls = 0
    var costMicroUSD = 0

    static let maximum = 1_000_000_000_000

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) throws -> Int {
            min(Self.maximum, max(0, try c.decodeIfPresent(Int.self, forKey: key) ?? 0))
        }
        calls = try value(.calls)
        inputChars = try value(.inputChars)
        outputChars = try value(.outputChars)
        thoughtChars = try value(.thoughtChars)
        tokens = try value(.tokens)
        estimatedTokenCalls = try value(.estimatedTokenCalls)
        costMicroUSD = try value(.costMicroUSD)
    }

    var costUSD: Double { Double(costMicroUSD) / 1_000_000 }
    var costCNY: Double { costUSD * AIUsageBudget.fxRate }
    var generatedChars: Int { outputChars }

    mutating func add(_ entry: AIUsageLedgerEntry) {
        func sum(_ lhs: Int, _ rhs: Int) -> Int { min(Self.maximum, lhs + min(Self.maximum, max(0, rhs))) }
        calls = sum(calls, 1)
        inputChars = sum(inputChars, entry.inputChars)
        outputChars = sum(outputChars, entry.outputChars)
        thoughtChars = sum(thoughtChars, entry.thoughtChars)
        let input = entry.promptTokens ?? max(1, Int(Double(entry.inputChars) * 0.75))
        let output = entry.completionTokens ?? max(1, Int((Double(entry.outputChars) + Double(entry.thoughtChars)) * 0.75))
        tokens = sum(tokens, sum(input, output))
        if entry.promptTokens == nil || entry.completionTokens == nil {
            estimatedTokenCalls = sum(estimatedTokenCalls, 1)
        }
        let cost = AICostEstimator.estimateUSD(for: entry) * 1_000_000
        if cost.isFinite { costMicroUSD = sum(costMicroUSD, Int(min(Double(Self.maximum), max(0, cost.rounded())))) }
    }

    func adding(_ other: AIUsageTotals) -> AIUsageTotals {
        func sum(_ lhs: Int, _ rhs: Int) -> Int { min(Self.maximum, lhs + min(Self.maximum, max(0, rhs))) }
        var result = AIUsageTotals()
        result.calls = sum(calls, other.calls)
        result.inputChars = sum(inputChars, other.inputChars)
        result.outputChars = sum(outputChars, other.outputChars)
        result.thoughtChars = sum(thoughtChars, other.thoughtChars)
        result.tokens = sum(tokens, other.tokens)
        result.estimatedTokenCalls = sum(estimatedTokenCalls, other.estimatedTokenCalls)
        result.costMicroUSD = sum(costMicroUSD, other.costMicroUSD)
        return result
    }

    /// 同一来源的同一天只由一个进程累加，重复带回时逐项取较大值。
    func merging(_ other: AIUsageTotals) -> AIUsageTotals {
        var result = AIUsageTotals()
        result.calls = max(calls, other.calls)
        result.inputChars = max(inputChars, other.inputChars)
        result.outputChars = max(outputChars, other.outputChars)
        result.thoughtChars = max(thoughtChars, other.thoughtChars)
        result.tokens = max(tokens, other.tokens)
        result.estimatedTokenCalls = max(estimatedTokenCalls, other.estimatedTokenCalls)
        result.costMicroUSD = max(costMicroUSD, other.costMicroUSD)
        return result
    }
}

/// 一天、一个来源的汇总。服务、模型、任务三种分组是同一批调用的不同切法，不能相加。
struct AIUsageDailySummary: Codable, Equatable, Identifiable {
    static let maximumGroups = 64
    static let otherGroupKey = "__other__"

    var day: String
    var source: AIUsageSource
    var total = AIUsageTotals()
    var services: [String: AIUsageTotals] = [:]
    var serviceNames: [String: String] = [:]
    var models: [String: AIUsageTotals] = [:]
    var features: [String: AIUsageTotals] = [:]

    var id: String { day + "|" + source.rawValue }

    init(day: String, source: AIUsageSource) {
        self.day = day
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
        source = (try? c.decodeIfPresent(AIUsageSource.self, forKey: .source)) ?? .legacy
        total = try c.decodeIfPresent(AIUsageTotals.self, forKey: .total) ?? AIUsageTotals()
        services = Self.bounded(try c.decodeIfPresent([String: AIUsageTotals].self, forKey: .services) ?? [:])
        serviceNames = (try c.decodeIfPresent([String: String].self, forKey: .serviceNames) ?? [:])
            .filter { services[$0.key] != nil }
            .mapValues { String($0.prefix(80)) }
        models = Self.bounded(try c.decodeIfPresent([String: AIUsageTotals].self, forKey: .models) ?? [:])
        features = Self.bounded(try c.decodeIfPresent([String: AIUsageTotals].self, forKey: .features) ?? [:])
    }

    mutating func add(_ entry: AIUsageLedgerEntry) {
        total.add(entry)
        let serviceKey = Self.groupKey(entry.serviceKey, in: services)
        services[serviceKey, default: AIUsageTotals()].add(entry)
        if serviceKey == entry.serviceKey {
            let name = (entry.serviceName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { serviceNames[serviceKey] = String(name.prefix(80)) }
        }
        let modelKey = Self.groupKey(entry.model.isEmpty ? "未知模型" : String(entry.model.prefix(120)), in: models)
        models[modelKey, default: AIUsageTotals()].add(entry)
        let featureKey = Self.groupKey(entry.feature.isEmpty ? "unknown" : String(entry.feature.prefix(80)), in: features)
        features[featureKey, default: AIUsageTotals()].add(entry)
    }

    func merging(_ other: AIUsageDailySummary) -> AIUsageDailySummary {
        var result = self
        result.total = total.merging(other.total)
        result.services = Self.mergedGroups(services, other.services)
        result.models = Self.mergedGroups(models, other.models)
        result.features = Self.mergedGroups(features, other.features)
        result.serviceNames = serviceNames.merging(other.serviceNames) { current, _ in current }
            .filter { result.services[$0.key] != nil }
        return result
    }

    private static func groupKey(_ key: String, in groups: [String: AIUsageTotals]) -> String {
        if groups[key] != nil || groups.count < maximumGroups - 1 { return key }
        return otherGroupKey
    }

    private static func mergedGroups(_ lhs: [String: AIUsageTotals], _ rhs: [String: AIUsageTotals]) -> [String: AIUsageTotals] {
        var result = lhs
        for (key, value) in rhs { result[key] = (result[key] ?? AIUsageTotals()).merging(value) }
        return bounded(result)
    }

    /// 分组过多时把调用量最小的归入「其他」，防止被篡改的回执撑大文件。
    private static func bounded(_ groups: [String: AIUsageTotals]) -> [String: AIUsageTotals] {
        guard groups.count > maximumGroups else { return groups }
        let ordered = groups.sorted { $0.value.calls == $1.value.calls ? $0.key < $1.key : $0.value.calls > $1.value.calls }
        var result: [String: AIUsageTotals] = [:]
        var other = groups[otherGroupKey] ?? AIUsageTotals()
        for (key, value) in ordered where key != otherGroupKey {
            if result.count < maximumGroups - 1 { result[key] = value } else { other = other.adding(value) }
        }
        result[otherGroupKey] = other
        return result
    }
}

/// 账本快照：最近 500 条明细 + 最近 400 天按「日期 + 来源」的汇总。明细被裁掉后汇总仍然完整。
struct AIUsageSnapshot: Codable, Equatable {
    static let maximumEntries = 500
    static let retainedDays = 400

    var entries: [AIUsageLedgerEntry] = []
    var daily: [AIUsageDailySummary] = []
    var clearedBefore: Date? = nil

    init(entries: [AIUsageLedgerEntry] = [], daily: [AIUsageDailySummary] = [], clearedBefore: Date? = nil) {
        self.entries = entries
        self.daily = daily
        self.clearedBefore = clearedBefore
    }

    /// 用明细重建汇总；只在迁移旧版本数据时使用。汇总记到执行迁移的进程名下，避免两边各算一次。
    static func migrating(legacy: [AIUsageLedgerEntry], source: AIUsageSource, calendar: Calendar) -> AIUsageSnapshot {
        var snapshot = AIUsageSnapshot(entries: legacy)
        var summaries: [String: AIUsageDailySummary] = [:]
        for entry in legacy {
            let day = TypingStatsDayKey.string(entry.date, calendar: calendar)
            let id = day + "|" + source.rawValue
            var summary = summaries[id] ?? AIUsageDailySummary(day: day, source: source)
            summary.add(entry)
            summaries[id] = summary
        }
        snapshot.daily = Array(summaries.values)
        return snapshot
    }

    mutating func append(_ entry: AIUsageLedgerEntry, calendar: Calendar) {
        if let cutoff = clearedBefore, entry.date < cutoff { return }
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.insert(entry, at: 0)
        let day = TypingStatsDayKey.string(entry.date, calendar: calendar)
        let source = entry.source == .legacy ? AIUsageSource.current : entry.source
        if let index = daily.firstIndex(where: { $0.day == day && $0.source == source }) {
            daily[index].add(entry)
        } else {
            var summary = AIUsageDailySummary(day: day, source: source)
            summary.add(entry)
            daily.append(summary)
        }
    }

    func applyingClear(_ cutoff: Date?, calendar: Calendar) -> AIUsageSnapshot {
        guard let cutoff else { return self }
        let generationIsCurrent = clearedBefore.map { $0 >= cutoff } ?? false
        let boundary = calendar.startOfDay(for: cutoff)
        var result = self
        result.entries = entries.filter { $0.date >= cutoff }
        result.daily = daily.filter { summary in
            guard let start = TypingStatsDayKey.date(summary.day, calendar: calendar) else { return false }
            if start >= cutoff { return true }
            return cutoff > boundary && start == boundary && generationIsCurrent
        }
        result.clearedBefore = TypingStatsSnapshot.latest(clearedBefore, cutoff)
        return result
    }

    /// 去掉未来、过期和无法解析的数据，并限制条数。
    func normalized(calendar: Calendar, now: Date) -> AIUsageSnapshot {
        let today = calendar.startOfDay(for: now)
        let oldest = calendar.date(byAdding: .day, value: -(Self.retainedDays - 1), to: today) ?? today
        let latestAllowed = now.addingTimeInterval(300)
        var seen = Set<String>()
        var result = self
        result.entries = entries
            .filter { $0.date <= latestAllowed && $0.date >= oldest && !$0.id.isEmpty && seen.insert($0.id).inserted }
            .sorted {
                let lhs = $0.timestampSeconds ?? TimeInterval($0.timestamp)
                let rhs = $1.timestampSeconds ?? TimeInterval($1.timestamp)
                return lhs == rhs ? $0.id > $1.id : lhs > rhs
            }
        if result.entries.count > Self.maximumEntries { result.entries = Array(result.entries.prefix(Self.maximumEntries)) }
        var byID: [String: AIUsageDailySummary] = [:]
        for summary in daily {
            guard let date = TypingStatsDayKey.date(summary.day, calendar: calendar), date >= oldest, date <= today else { continue }
            byID[summary.id] = byID[summary.id].map { $0.merging(summary) } ?? summary
        }
        result.daily = byID.values.sorted { $0.day == $1.day ? $0.source.rawValue < $1.source.rawValue : $0.day < $1.day }
        return result.applyingClear(clearedBefore, calendar: calendar)
    }

    func merging(_ other: AIUsageSnapshot, calendar: Calendar, now: Date) -> AIUsageSnapshot {
        let cutoff = TypingStatsSnapshot.latest(clearedBefore, other.clearedBefore)
        let lhs = applyingClear(cutoff, calendar: calendar)
        let rhs = other.applyingClear(cutoff, calendar: calendar)
        var result = AIUsageSnapshot(entries: lhs.entries + rhs.entries, daily: lhs.daily + rhs.daily,
                                     clearedBefore: cutoff)
        // normalized 中同 id 的汇总逐项取较大值、同 id 的明细只留一条
        result = result.normalized(calendar: calendar, now: now)
        return result
    }

    func totals(in interval: DateInterval, calendar: Calendar) -> AIUsageTotals {
        daily.reduce(into: AIUsageTotals()) { result, summary in
            guard let date = TypingStatsDayKey.date(summary.day, calendar: calendar),
                  date >= interval.start && date < interval.end else { return }
            result = result.adding(summary.total)
        }
    }

    enum Grouping: String, CaseIterable, Identifiable {
        case service, model, task
        var id: String { rawValue }
        var title: String {
            switch self {
            case .service: return "服务"
            case .model: return "模型"
            case .task: return "任务"
            }
        }
    }

    struct UsageGroup: Identifiable, Equatable {
        let id: String
        let title: String
        let totals: AIUsageTotals
    }

    /// 按服务、模型或任务汇总；各来源分别计数，所以跨来源相加。
    func groups(_ grouping: Grouping, in interval: DateInterval, calendar: Calendar) -> [UsageGroup] {
        var sums: [String: AIUsageTotals] = [:]
        var names: [String: String] = [:]
        for summary in daily {
            guard let date = TypingStatsDayKey.date(summary.day, calendar: calendar),
                  date >= interval.start && date < interval.end else { continue }
            switch grouping {
            case .service:
                for (key, value) in summary.services {
                    sums[key] = (sums[key] ?? AIUsageTotals()).adding(value)
                    if let name = summary.serviceNames[key] { names[key] = name }
                }
            case .model:
                for (key, value) in summary.models { sums[key] = (sums[key] ?? AIUsageTotals()).adding(value) }
            case .task:
                for (key, value) in summary.features {
                    let task = AIUsageGrouping.taskKey(forFeature: key)
                    sums[task] = (sums[task] ?? AIUsageTotals()).adding(value)
                }
            }
        }
        return sums.map { key, totals in
            UsageGroup(id: key, title: AIUsageGrouping.title(for: key, grouping: grouping, names: names), totals: totals)
        }.sorted { $0.totals.calls == $1.totals.calls ? $0.title < $1.title : $0.totals.calls > $1.totals.calls }
    }

    /// 某个服务本月的参考费用（人民币）。旧记录不知道服务，不计入单个服务。
    func monthCostCNY(serviceID: String, calendar: Calendar, now: Date) -> Double {
        guard let month = calendar.dateInterval(of: .month, for: now) else { return 0 }
        let micro = daily.reduce(0) { result, summary in
            guard let date = TypingStatsDayKey.date(summary.day, calendar: calendar),
                  date >= month.start && date < month.end else { return result }
            return min(AIUsageTotals.maximum, result + (summary.services[serviceID]?.costMicroUSD ?? 0))
        }
        return Double(micro) / 1_000_000 * AIUsageBudget.fxRate
    }

    func monthCostCNY(calendar: Calendar, now: Date) -> Double {
        guard let month = calendar.dateInterval(of: .month, for: now) else { return 0 }
        return totals(in: month, calendar: calendar).costCNY
    }

    var latestEntryDate: Date? { entries.map(\.date).max() }
}

enum AIUsageGrouping {
    static func taskKey(forFeature feature: String) -> String {
        if feature == AITaskRouter.connectivityTestTag { return "test" }
        if ["arena_a", "arena_b", "ai_council_seat", "ai_council_chairman"].contains(feature) { return "compare" }
        if feature == AIUsageDailySummary.otherGroupKey { return AIUsageDailySummary.otherGroupKey }
        return (AITaskRouter.task(forFeatureTag: feature) ?? .chat).rawValue
    }

    static func title(for key: String, grouping: AIUsageSnapshot.Grouping, names: [String: String]) -> String {
        if key == AIUsageDailySummary.otherGroupKey { return "其他" }
        switch grouping {
        case .service:
            if let name = names[key] { return name }
            if key.hasPrefix("provider:") {
                let raw = String(key.dropFirst("provider:".count))
                let name = AIProvider(rawValue: raw)?.shortName ?? "未知服务"
                return name + "（升级前记录）"
            }
            return "已删除的服务"
        case .model:
            return key
        case .task:
            switch key {
            case "test": return "连接测试与测速"
            case "compare": return "模型对比与圆桌"
            default: return AITask(rawValue: key)?.title ?? "其他"
            }
        }
    }
}

enum AIUsageBudget {
    /// 与 AICostEstimator.formatCNY 相同的参考汇率
    static let fxRate = 7.25

    enum Level: Equatable {
        case unlimited
        case normal
        case nearLimit
        case exceeded
    }

    static func level(spentCNY: Double, budgetCNY: Double) -> Level {
        guard budgetCNY > 0, budgetCNY.isFinite else { return .unlimited }
        if spentCNY >= budgetCNY { return .exceeded }
        if spentCNY >= budgetCNY * 0.8 { return .nearLimit }
        return .normal
    }

    static func sanitized(_ value: Double) -> Double {
        value.isFinite ? min(100_000, max(0, value)) : 0
    }

    /// 本月预算提醒：指定服务或总预算用到 80% / 超出时返回一句短语；未设预算或正常时返回 nil。
    static func warning(
        usage: AIUsageSnapshot,
        config: AIConfig,
        serviceID: String? = nil,
        now: Date = Date(),
        calendar: Calendar = TypingStatsDayKey.calendar(.current)
    ) -> String? {
        if let serviceID, let service = config.service(id: serviceID), service.monthlyBudgetCNY > 0 {
            let spent = usage.monthCostCNY(serviceID: serviceID, calendar: calendar, now: now)
            switch level(spentCNY: spent, budgetCNY: service.monthlyBudgetCNY) {
            case .exceeded: return "该服务本月已超预算"
            case .nearLimit: return "该服务本月已用预算 80%+"
            case .normal, .unlimited: break
            }
        }
        if config.monthlyBudgetCNY > 0 {
            let spent = usage.monthCostCNY(calendar: calendar, now: now)
            switch level(spentCNY: spent, budgetCNY: config.monthlyBudgetCNY) {
            case .exceeded: return "本月已超预算"
            case .nearLimit: return "本月已用预算 80%+"
            case .normal, .unlimited: break
            }
        }
        return nil
    }
}

/// 用量账本存储。只保存数字和功能名，不保存输入或回答正文。
/// App 和键盘可能共用一个文件：每次都读盘、合并、写盘，不在内存里长期持有。
enum AIUsageLedgerStore {
    static let fileName = "lingxi_ai_usage_v2.json"
    static let legacyFileName = "lingxi_ai_usage_ledger.json"
    private static let crossProcessLockFileName = "lingxi_ai_usage.lock"
    private static let lock = NSLock()
    /// 文件没变时不重复解码；App 刷新页面时会频繁读取
    private static var cache: (fileName: String, stamp: String, snapshot: AIUsageSnapshot)?

    private static var calendar: Calendar { TypingStatsDayKey.calendar(.current) }

    private static func withCrossProcessLedgerLock<T>(_ body: () -> T) -> T {
        do {
            return try AppGroup.withCrossProcessLock(crossProcessLockFileName, body)
        } catch {
            Redactor.diagnose("AI 用量账本跨进程锁失败，回退直接写入：\(error.localizedDescription)")
            return body()
        }
    }

    /// 最近的明细，新的在前；旧接口保留给历史列表和习惯分析。
    static func load(fileName: String = AIUsageLedgerStore.fileName) -> [AIUsageLedgerEntry] {
        snapshot(fileName: fileName).entries
    }

    static func snapshot(fileName: String = AIUsageLedgerStore.fileName,
                         legacyFileName: String = AIUsageLedgerStore.legacyFileName,
                         now: Date = Date()) -> AIUsageSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return readLocked(fileName: fileName, legacyFileName: legacyFileName, now: now)
    }

    static func append(_ entry: AIUsageLedgerEntry, fileName: String = AIUsageLedgerStore.fileName,
                       legacyFileName: String = AIUsageLedgerStore.legacyFileName,
                       isFullAccess: Bool = true, isSecureField: Bool = false) {
        guard PrivacyGate.enforce(
            .recordAIUsage,
            in: PrivacyContext(
                isFullAccess: isFullAccess,
                isIncognito: LingxiSettings.load().incognitoModeEnabled,
                isSecureField: isSecureField,
                isAIConfigured: true
            )
        ) else { return }
        withCrossProcessLedgerLock {
            lock.lock()
            defer { lock.unlock() }
            let now = max(Date(), entry.date)
            var current = readLocked(fileName: fileName, legacyFileName: legacyFileName, now: now)
            current.append(entry, calendar: calendar)
            let updated = current.normalized(calendar: calendar, now: now)
            if AppGroup.writeJSON(updated, to: fileName) {
                cache = nil
            }
        }
    }

    /// 合并键盘带回的用量；返回 true 时已经写盘。
    @discardableResult
    static func merge(_ incoming: AIUsageSnapshot, fileName: String = AIUsageLedgerStore.fileName,
                      legacyFileName: String = AIUsageLedgerStore.legacyFileName, now: Date = Date(),
                      isFullAccess: Bool = true, isSecureField: Bool = false) -> Bool {
        guard PrivacyGate.enforce(
            .recordAIUsage,
            in: PrivacyContext(
                isFullAccess: isFullAccess,
                isIncognito: LingxiSettings.load().incognitoModeEnabled,
                isSecureField: isSecureField,
                isAIConfigured: true
            )
        ) else { return false }
        if let cutoff = incoming.clearedBefore, cutoff > now.addingTimeInterval(5) { return false }
        return withCrossProcessLedgerLock {
            lock.lock()
            defer { lock.unlock() }
            let current = readLocked(fileName: fileName, legacyFileName: legacyFileName, now: now)
            let cleaned = incoming.normalized(calendar: calendar, now: now)
            let merged = current.merging(cleaned, calendar: calendar, now: now)
            let ok = AppGroup.writeJSON(merged, to: fileName)
            if ok { cache = nil }
            return ok
        }
    }

    /// 清除某个时刻之前的用量。键盘通过下一次配置交接得到同一个时刻。
    @discardableResult
    static func clear(before cutoff: Date, fileName: String = AIUsageLedgerStore.fileName,
                      legacyFileName: String = AIUsageLedgerStore.legacyFileName, now: Date = Date()) -> Bool {
        guard cutoff <= now.addingTimeInterval(5) else { return false }
        return withCrossProcessLedgerLock {
            lock.lock()
            defer { lock.unlock() }
            let current = readLocked(fileName: fileName, legacyFileName: legacyFileName, now: now)
            if let existing = current.clearedBefore, existing >= cutoff { return true }
            let ok = AppGroup.writeJSON(current.applyingClear(cutoff, calendar: calendar), to: fileName)
            if ok { cache = nil }
            return ok
        }
    }

    @discardableResult
    static func clear(at now: Date = Date(), fileName: String = AIUsageLedgerStore.fileName,
                      legacyFileName: String = AIUsageLedgerStore.legacyFileName) -> Bool {
        clear(before: now, fileName: fileName, legacyFileName: legacyFileName, now: now)
    }

    private static func readLocked(fileName: String, legacyFileName: String, now: Date) -> AIUsageSnapshot {
        let stamp = AppGroup.fileStamp(of: fileName)
        if let stamp, let cache, cache.fileName == fileName, cache.stamp == stamp {
            return cache.snapshot.normalized(calendar: calendar, now: now)
        }
        if let stored = AppGroup.readJSON(AIUsageSnapshot.self, from: fileName) {
            if let stamp { cache = (fileName, stamp, stored) }
            return stored.normalized(calendar: calendar, now: now)
        }
        let legacy = AppGroup.readJSON([AIUsageLedgerEntry].self, from: legacyFileName) ?? []
        let migrated = AIUsageSnapshot.migrating(legacy: legacy, source: .current, calendar: calendar)
            .normalized(calendar: calendar, now: now)
        // 无痕读取仍可展示已有账本，但不能借升级迁移新增持久化文件。
        if !legacy.isEmpty, PrivacyGate.enforce(
            .recordAIUsage,
            in: PrivacyContext(isFullAccess: true, isIncognito: LingxiSettings.load().incognitoModeEnabled, isAIConfigured: true)
        ) {
            _ = AppGroup.writeJSON(migrated, to: fileName)
        }
        return migrated
    }
}
