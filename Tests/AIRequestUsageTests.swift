import Foundation
import XCTest

final class AIRequestUsageTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return TypingStatsDayKey.calendar(value)
    }

    private func now() -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
    }

    private func entry(
        id: String = UUID().uuidString,
        feature: String = "polish",
        model: String = "deepseek-chat",
        serviceID: String? = "a",
        promptTokens: Int? = 30,
        completionTokens: Int? = 60,
        outputChars: Int = 40
    ) -> AIUsageLedgerEntry {
        AIUsageLedgerEntry(
            id: id,
            timestampSeconds: now().timeIntervalSince1970,
            provider: "openAICompatible",
            model: model,
            feature: feature,
            thinkingMode: "off",
            ttftMs: 100,
            totalMs: 400,
            inputChars: 20,
            outputChars: outputChars,
            thoughtChars: 0,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            serviceID: serviceID,
            serviceName: serviceID.map { $0.uppercased() },
            source: .app
        )
    }

    private func configured(budget: Double = 0, serviceBudget: Double = 0) -> AIConfig {
        var cfg = AIConfig()
        var profile = AIProviderProfile(
            id: "a",
            name: "主力",
            provider: .openAICompatible,
            baseURL: "https://api.deepseek.com/v1",
            apiKey: "key-a",
            model: "deepseek-chat"
        )
        profile.monthlyBudgetCNY = serviceBudget
        cfg.addService(profile, activate: true)
        cfg.monthlyBudgetCNY = budget
        return cfg
    }

    func testEstimateMatchesLedgerCostEstimatorWithReportedTokens() {
        let item = entry()
        let summary = AIRequestCostSummary.make(entry: item)
        XCTAssertEqual(summary.costUSD, AICostEstimator.estimateUSD(for: item), accuracy: 1e-12)
        XCTAssertTrue(summary.usesReportedTokens)
        XCTAssertEqual(summary.inputTokens, 30)
        XCTAssertEqual(summary.outputTokens, 60)
        XCTAssertFalse(summary.isLocalFree)
        XCTAssertFalse(summary.isPartial)
    }

    func testEstimateFallsBackToCharacterCountWhenTokensMissing() {
        let summary = AIRequestCostSummary.estimate(
            model: "deepseek-chat",
            provider: "openAICompatible",
            inputChars: 40,
            outputChars: 80,
            thoughtChars: 40
        )
        XCTAssertFalse(summary.usesReportedTokens)
        XCTAssertEqual(summary.inputTokens, 30)
        XCTAssertEqual(summary.outputTokens, 90)
        XCTAssertTrue(summary.tokensText.hasPrefix("约 "))
        XCTAssertGreaterThan(summary.costUSD, 0)
    }

    func testLocalModelIsFreeAndNeverShowsYuanSign() {
        let summary = AIRequestCostSummary.estimate(
            model: "qwen2.5:7b",
            provider: "ollama",
            inputChars: 200,
            outputChars: 400,
            promptTokens: 300,
            completionTokens: 500
        )
        XCTAssertTrue(summary.isLocalFree)
        XCTAssertEqual(summary.costUSD, 0)
        XCTAssertEqual(summary.costBadge, "免费（本地）")
        XCTAssertEqual(summary.requestCostText, "本次免费（本地）")
    }

    func testSmallCostsKeepVisiblePrecisionAndUsageLineIsStable() {
        XCTAssertEqual(AIRequestCostSummary.formatCostCNY(0), "¥0")
        XCTAssertEqual(AIRequestCostSummary.formatCostCNY(0.00005), "<¥0.0001")
        XCTAssertEqual(AIRequestCostSummary.formatCostCNY(0.0023), "¥0.0023")
        XCTAssertEqual(AIRequestCostSummary.formatCostCNY(0.235), "¥0.235")
        XCTAssertEqual(AIRequestCostSummary.formatCostCNY(2.5), "¥2.50")

        let summary = AIRequestCostSummary.estimate(
            model: "deepseek-chat",
            provider: "openAICompatible",
            inputChars: 20,
            outputChars: 40,
            promptTokens: 100,
            completionTokens: 200,
            isPartial: true
        )
        XCTAssertTrue(summary.usageLine.hasPrefix("本次约 ¥"))
        XCTAssertTrue(summary.usageLine.contains("300 tok"))
        XCTAssertTrue(summary.persistedLine.hasSuffix("按已生成部分估算"))
        XCTAssertFalse(summary.usageLine.contains("预算"))
    }

    func testCombinedMergesConcurrentParts() {
        let a = AIRequestCostSummary.estimate(model: "deepseek-chat", inputChars: 10, outputChars: 20, promptTokens: 100, completionTokens: 100)
        let b = AIRequestCostSummary.estimate(model: "deepseek-chat", inputChars: 10, outputChars: 20, promptTokens: 200, completionTokens: 200)
        let combined = AIRequestCostSummary.combined([a, b])
        XCTAssertEqual(combined?.costUSD ?? -1, a.costUSD + b.costUSD, accuracy: 1e-12)
        XCTAssertEqual(combined?.totalTokens, 600)
        XCTAssertEqual(combined?.usesReportedTokens, true)
        XCTAssertNil(AIRequestCostSummary.combined([]))
    }

    func testBudgetWarningPrioritizesExceededServiceThenOverall() {
        let cfg = configured(budget: 100, serviceBudget: 10)
        var snapshot = AIUsageSnapshot()
        // deepseek-chat：$0.27/M 输入 + $1.10/M 输出；1M 输出约 $1.10 ≈ ¥7.975，超过服务预算 ¥10 的 80%
        snapshot.append(entry(id: "s1", completionTokens: 1_100_000, promptTokens: 0), calendar: calendar)
        XCTAssertEqual(
            AIUsageBudget.warning(usage: snapshot, config: cfg, serviceID: "a", now: now(), calendar: calendar),
            "该服务本月已用预算 80%+"
        )
        XCTAssertNil(AIUsageBudget.warning(usage: AIUsageSnapshot(), config: cfg, serviceID: "a", now: now(), calendar: calendar))

        var over = AIUsageSnapshot()
        // 输出 1100 万 token 的单笔约 ¥87.7，超过服务预算；再追加一笔后总价超出总预算 ¥100
        over.append(entry(id: "o1", completionTokens: 11_000_000, promptTokens: 0), calendar: calendar)
        over.append(entry(id: "o2", completionTokens: 2_000_000, promptTokens: 0), calendar: calendar)
        XCTAssertEqual(
            AIUsageBudget.warning(usage: over, config: cfg, serviceID: "a", now: now(), calendar: calendar),
            "该服务本月已超预算"
        )
        let unlimited = configured(budget: 0, serviceBudget: 0)
        XCTAssertNil(AIUsageBudget.warning(usage: over, config: unlimited, serviceID: "a", now: now(), calendar: calendar))
    }

    func testNoteSkipsLedgerWhenNoBudgetConfiguredAndShowsWarningWhenExceeded() {
        let noBudget = configured()
        let summary = AIRequestCostSummary.estimate(model: "deepseek-chat", inputChars: 20, outputChars: 40, promptTokens: 100, completionTokens: 200)
        XCTAssertEqual(summary.note(config: noBudget, serviceID: "a"), summary.usageLine)

        let cfg = configured(budget: 1, serviceBudget: 0)
        var snapshot = AIUsageSnapshot()
        snapshot.append(entry(id: "big", outputChars: 1000, completionTokens: 1_000_000, promptTokens: 0), calendar: calendar)
        let note = summary.note(config: cfg, serviceID: "a", now: now(), usage: snapshot)
        XCTAssertTrue(note.contains("⚠️ 本月已超预算"), note)
    }

    func testCollectorRecordsByKeyRegardlessOfOrder() {
        let collector = AIUsageCollector()
        collector.record(entry(id: "b1", promptTokens: 200, completionTokens: 200), key: "b")
        collector.record(entry(id: "a1", promptTokens: 100, completionTokens: 100), key: "a")
        XCTAssertEqual(collector.summary(forKey: "a")?.totalTokens, 200)
        XCTAssertEqual(collector.summary(forKey: "b")?.totalTokens, 400)
        XCTAssertNil(collector.summary(forKey: "missing"))
        XCTAssertEqual(collector.combinedSummary()?.totalTokens, 600)
    }

    func testChatTurnUsageNoteRoundTripsAndLegacyDefaultsEmpty() throws {
        let turn = AIChatTurn(role: "assistant", content: "hi", usageNote: "本次约 ¥0.0023 · 300 tok")
        let data = try JSONEncoder().encode(turn)
        XCTAssertEqual(try JSONDecoder().decode(AIChatTurn.self, from: data).usageNote, "本次约 ¥0.0023 · 300 tok")

        let legacy = Data(#"{"id":"t1","role":"assistant","content":"old"}"#.utf8)
        let decoded = try JSONDecoder().decode(AIChatTurn.self, from: legacy)
        XCTAssertEqual(decoded.usageNote, "")
        XCTAssertFalse(decoded.isIncomplete)
    }

    func testRouteTraceKeepsLatestUsageEntry() {
        let trace = AIRouteTrace()
        trace.recordUsage(entry(id: "first"))
        trace.recordUsage(entry(id: "second"))
        XCTAssertEqual(trace.usage?.id, "second")
        trace.record(AIRouteReport(serviceID: "a", serviceName: "主力", model: "deepseek-chat", notice: nil))
        XCTAssertEqual(trace.usage?.id, "second")
    }
}
