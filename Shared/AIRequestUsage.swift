import Foundation

/// 单次 AI 请求的参考费用与 Token 用量摘要（纯数值，不含原文；App 与键盘共用）。
struct AIRequestCostSummary: Equatable {
    let costUSD: Double
    let inputTokens: Int
    let outputTokens: Int
    let usesReportedTokens: Bool
    let isLocalFree: Bool
    let isPartial: Bool

    var costCNY: Double { costUSD * AIUsageBudget.fxRate }
    var totalTokens: Int { inputTokens + outputTokens }

    /// 例如「约 ¥0.0023」「免费（本地）」
    var costBadge: String {
        if isLocalFree { return "免费（本地）" }
        return "约 " + Self.formatCostCNY(costCNY)
    }

    /// 例如「本次约 ¥0.0023」「本次免费（本地）」
    var requestCostText: String { "本次" + costBadge }

    /// 不含预算预警的紧凑用量行，例如「本次约 ¥0.0023 · 812 tok」，适合存进对话记录。
    var usageLine: String { requestCostText + " · " + tokensText }

    /// 存进对话记录/多轮结果的稳定文案（不含会随时间变化的预算预警）。
    var persistedLine: String { usageLine + (isPartial ? " · 按已生成部分估算" : "") }

    /// 例如「812 tok」「约 812 tok」
    var tokensText: String {
        (usesReportedTokens ? "" : "约 ") + Self.compactTokens(totalTokens) + " tok"
    }

    /// 金额很小也要显示出非零位数，避免单次费用永远显示 ¥0.00。
    static func formatCostCNY(_ cny: Double) -> String {
        guard cny.isFinite, cny > 0 else { return "¥0" }
        if cny < 0.0001 { return "<¥0.0001" }
        if cny < 0.01 { return String(format: "¥%.4f", cny) }
        if cny < 1 { return String(format: "¥%.3f", cny) }
        return String(format: "¥%.2f", cny)
    }

    static func compactTokens(_ tokens: Int) -> String {
        let clamped = max(0, tokens)
        if clamped >= 10_000 { return String(format: "%.1fk", Double(clamped) / 1000.0) }
        return "\(clamped)"
    }

    /// 与 `AICostEstimator.estimateUSD(for:)` 同一套估算规则：有真实 Token 用真实值，否则按字数折算。
    static func estimate(
        model: String,
        provider: String = "",
        inputChars: Int,
        outputChars: Int,
        thoughtChars: Int = 0,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        isPartial: Bool = false
    ) -> AIRequestCostSummary {
        let rate = AICostEstimator.pricing(forModel: model, provider: provider)
        let inTok = promptTokens ?? max(1, Int(Double(max(0, inputChars)) * 0.75))
        let outTok = completionTokens ?? max(1, Int((Double(max(0, outputChars)) + Double(max(0, thoughtChars))) * 0.75))
        let usd: Double
        if rate.isLocalFree {
            usd = 0
        } else {
            usd = (Double(inTok) / 1_000_000.0) * rate.inputPerMillionUSD
                + (Double(outTok) / 1_000_000.0) * rate.outputPerMillionUSD
        }
        return AIRequestCostSummary(
            costUSD: usd,
            inputTokens: inTok,
            outputTokens: outTok,
            usesReportedTokens: promptTokens != nil && completionTokens != nil,
            isLocalFree: rate.isLocalFree,
            isPartial: isPartial
        )
    }

    static func make(entry: AIUsageLedgerEntry) -> AIRequestCostSummary {
        estimate(
            model: entry.model,
            provider: entry.provider,
            inputChars: entry.inputChars,
            outputChars: entry.outputChars,
            thoughtChars: entry.thoughtChars,
            promptTokens: entry.promptTokens,
            completionTokens: entry.completionTokens
        )
    }

    /// 合并多路并发/多步调用的摘要（例如三版并发、模型 PK、多步流水线）。
    static func combined(_ parts: [AIRequestCostSummary]) -> AIRequestCostSummary? {
        guard !parts.isEmpty else { return nil }
        return AIRequestCostSummary(
            costUSD: parts.reduce(0) { $0 + $1.costUSD },
            inputTokens: parts.reduce(0) { $0 + $1.inputTokens },
            outputTokens: parts.reduce(0) { $0 + $1.outputTokens },
            usesReportedTokens: parts.allSatisfy(\.usesReportedTokens),
            isLocalFree: parts.allSatisfy(\.isLocalFree),
            isPartial: parts.contains(where: \.isPartial)
        )
    }

    /// 展示用一行摘要，例如「本次约 ¥0.0023 · 812 tok · ⚠️ 本月已用预算 80%+」。
    func note(
        config: AIConfig,
        serviceID: String?,
        now: Date = Date(),
        usage: AIUsageSnapshot? = nil
    ) -> String {
        var parts = [usageLine]
        if isPartial { parts.append("按已生成部分估算") }
        let serviceBudget = serviceID.flatMap { config.service(id: $0)?.monthlyBudgetCNY } ?? 0
        if config.monthlyBudgetCNY > 0 || serviceBudget > 0 {
            let snapshot = usage ?? AIUsageLedgerStore.snapshot()
            if let warning = AIUsageBudget.warning(usage: snapshot, config: config, serviceID: serviceID, now: now) {
                parts.append("⚠️ " + warning)
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// 多路并发请求（三版改写 / 模型 PK / 多步流水线）的账本收集器，线程安全。
final class AIUsageCollector {
    private let lock = NSLock()
    private var items: [AIUsageLedgerEntry] = []
    private var keyed: [String: [AIUsageLedgerEntry]] = [:]

    func record(_ entry: AIUsageLedgerEntry) {
        lock.lock()
        items.append(entry)
        lock.unlock()
    }

    /// 按调用方自己的键（例如并发三路的风格 id）归档，避免依赖并发完成顺序。
    func record(_ entry: AIUsageLedgerEntry, key: String) {
        lock.lock()
        items.append(entry)
        keyed[key, default: []].append(entry)
        lock.unlock()
    }

    var entries: [AIUsageLedgerEntry] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    func entries(forKey key: String) -> [AIUsageLedgerEntry] {
        lock.lock()
        defer { lock.unlock() }
        return keyed[key] ?? []
    }

    func summary(forKey key: String) -> AIRequestCostSummary? {
        AIRequestCostSummary.combined(entries(forKey: key).map { AIRequestCostSummary.make(entry: $0) })
    }

    func combinedSummary() -> AIRequestCostSummary? {
        AIRequestCostSummary.combined(entries.map { AIRequestCostSummary.make(entry: $0) })
    }
}
