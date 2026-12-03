import Foundation
import XCTest

final class AIUsageAccountingTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return TypingStatsDayKey.calendar(value)
    }

    private func date(_ day: Int = 2, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    private func entry(id: String = UUID().uuidString, at time: Date, service: String? = "deepseek",
                       model: String = "deepseek-chat", feature: String = "polish",
                       source: AIUsageSource = .app, output: Int = 40) -> AIUsageLedgerEntry {
        AIUsageLedgerEntry(id: id, timestamp: Int(time.timeIntervalSince1970), provider: "openAICompatible",
                           model: model, feature: feature, thinkingMode: "off", ttftMs: 100, totalMs: 400,
                           inputChars: 20, outputChars: output, thoughtChars: 0,
                           promptTokens: 30, completionTokens: 60, serviceID: service,
                           serviceName: service.map { $0.uppercased() }, source: source)
    }

    private func withFiles(_ body: (String, String) throws -> Void) rethrows {
        let name = "test_usage_\(UUID().uuidString).json"
        let legacy = "test_usage_legacy_\(UUID().uuidString).json"
        defer {
            try? FileManager.default.removeItem(at: AppGroup.fileURL(name))
            try? FileManager.default.removeItem(at: AppGroup.fileURL(legacy))
        }
        try body(name, legacy)
    }

    func testOldEntryDecodesAsLegacyWithoutAService() throws {
        let data = Data(#"{"id":"x","timestamp":1764648000,"provider":"gemini","model":"m","feature":"polish","thinkingMode":"off","ttftMs":1,"totalMs":2,"inputChars":3,"outputChars":4,"thoughtChars":0}"#.utf8)
        let old = try JSONDecoder().decode(AIUsageLedgerEntry.self, from: data)
        XCTAssertEqual(old.source, .legacy)
        XCTAssertNil(old.serviceID)
        XCTAssertEqual(old.serviceKey, "provider:gemini")
    }

    func testUnknownSourceDoesNotDiscardTheWholeLedger() throws {
        let data = Data(#"{"id":"x","timestamp":1764648000,"provider":"gemini","model":"m","feature":"polish","thinkingMode":"off","ttftMs":1,"totalMs":2,"inputChars":3,"outputChars":4,"thoughtChars":0,"source":"watch"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(AIUsageLedgerEntry.self, from: data).source, .legacy)
    }

    func testDailyTotalsSurviveDetailTrimming() {
        var snapshot = AIUsageSnapshot()
        for index in 0..<510 {
            snapshot.append(entry(id: "e\(index)", at: date()), calendar: calendar)
        }
        let normalized = snapshot.normalized(calendar: calendar, now: date())
        XCTAssertEqual(normalized.entries.count, 500)
        XCTAssertEqual(normalized.daily.count, 1)
        XCTAssertEqual(normalized.daily.first?.total.calls, 510)
        XCTAssertEqual(normalized.daily.first?.total.tokens, 510 * 90)
    }

    func testSameEntryIDIsCountedOnce() {
        var snapshot = AIUsageSnapshot()
        let call = entry(id: "same", at: date())
        snapshot.append(call, calendar: calendar)
        snapshot.append(call, calendar: calendar)
        XCTAssertEqual(snapshot.daily.first?.total.calls, 1)
    }

    func testImportingTheSameKeyboardSnapshotTwiceDoesNotDoubleCount() {
        var app = AIUsageSnapshot()
        app.append(entry(id: "a1", at: date()), calendar: calendar)
        var keyboard = AIUsageSnapshot()
        keyboard.append(entry(id: "k1", at: date(), source: .keyboard), calendar: calendar)
        keyboard.append(entry(id: "k2", at: date(), source: .keyboard), calendar: calendar)
        let once = app.merging(keyboard, calendar: calendar, now: date())
        let twice = once.merging(keyboard, calendar: calendar, now: date())
        XCTAssertEqual(twice.daily.count, 2, "同一天的 App 和键盘汇总分开保存")
        let day = DateInterval(start: date(hour: 0), duration: 86_400)
        XCTAssertEqual(twice.totals(in: day, calendar: calendar).calls, 3)
        XCTAssertEqual(twice.entries.count, 3)
    }

    func testANewerKeyboardSnapshotRaisesItsOwnTotals() {
        var keyboard = AIUsageSnapshot()
        keyboard.append(entry(id: "k1", at: date(), source: .keyboard), calendar: calendar)
        let older = keyboard
        keyboard.append(entry(id: "k2", at: date(), source: .keyboard), calendar: calendar)
        let merged = older.merging(keyboard, calendar: calendar, now: date())
        XCTAssertEqual(merged.daily.first?.total.calls, 2)
    }

    func testClearKeepsOldSnapshotsFromReturning() {
        var keyboard = AIUsageSnapshot()
        keyboard.append(entry(id: "old", at: date(1), source: .keyboard), calendar: calendar)
        keyboard.append(entry(id: "today", at: date(hour: 9), source: .keyboard), calendar: calendar)
        let cleared = AIUsageSnapshot().applyingClear(date(hour: 10), calendar: calendar)
        let merged = cleared.merging(keyboard, calendar: calendar, now: date())
        XCTAssertTrue(merged.entries.isEmpty)
        XCTAssertTrue(merged.daily.isEmpty, "清除当天的旧一代汇总无法拆分，整天不再带回")
        var fresh = AIUsageSnapshot(clearedBefore: date(hour: 10))
        fresh.append(entry(id: "after", at: date(hour: 11), source: .keyboard), calendar: calendar)
        XCTAssertEqual(merged.merging(fresh, calendar: calendar, now: date()).daily.first?.total.calls, 1)
    }

    func testGroupsByServiceModelAndTask() {
        var snapshot = AIUsageSnapshot()
        snapshot.append(entry(id: "1", at: date(), service: "a", model: "m1", feature: "polish"), calendar: calendar)
        snapshot.append(entry(id: "2", at: date(), service: "a", model: "m2", feature: "translateEn"), calendar: calendar)
        snapshot.append(entry(id: "3", at: date(), service: "b", model: "m2", feature: "translateEn",
                              source: .keyboard), calendar: calendar)
        let day = DateInterval(start: date(hour: 0), duration: 86_400)
        let services = snapshot.groups(.service, in: day, calendar: calendar)
        XCTAssertEqual(services.map(\.id), ["a", "b"])
        XCTAssertEqual(services.first?.title, "A")
        XCTAssertEqual(snapshot.groups(.model, in: day, calendar: calendar).first?.id, "m2")
        let tasks = snapshot.groups(.task, in: day, calendar: calendar)
        XCTAssertEqual(tasks.first?.id, AITask.translate.rawValue)
        XCTAssertEqual(tasks.first?.totals.calls, 2)
    }

    func testServiceMonthCostOnlyCountsThatServiceAcrossSources() {
        var snapshot = AIUsageSnapshot()
        snapshot.append(entry(id: "1", at: date(), service: "a"), calendar: calendar)
        snapshot.append(entry(id: "2", at: date(), service: "a", source: .keyboard), calendar: calendar)
        snapshot.append(entry(id: "3", at: date(), service: "b"), calendar: calendar)
        snapshot.append(entry(id: "4", at: date(1, hour: 12).addingTimeInterval(-40 * 86_400), service: "a"),
                        calendar: calendar)
        let one = AICostEstimator.estimateUSD(for: entry(at: date())) * AIUsageBudget.fxRate
        XCTAssertEqual(snapshot.monthCostCNY(serviceID: "a", calendar: calendar, now: date()), one * 2, accuracy: 0.0001)
        XCTAssertEqual(snapshot.monthCostCNY(calendar: calendar, now: date()), one * 3, accuracy: 0.0001)
    }

    func testBudgetLevelsUseEightyAndOneHundredPercent() {
        XCTAssertEqual(AIUsageBudget.level(spentCNY: 50, budgetCNY: 0), .unlimited)
        XCTAssertEqual(AIUsageBudget.level(spentCNY: 79.9, budgetCNY: 100), .normal)
        XCTAssertEqual(AIUsageBudget.level(spentCNY: 80, budgetCNY: 100), .nearLimit)
        XCTAssertEqual(AIUsageBudget.level(spentCNY: 100, budgetCNY: 100), .exceeded)
        XCTAssertEqual(AIUsageBudget.sanitized(-.infinity), 0)
        XCTAssertEqual(AIUsageBudget.sanitized(-3), 0)
    }

    func testServiceBudgetDecodesSafely() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "name": "A", "provider": "openAICompatible", "apiKey": "", "model": "m", "monthlyBudgetCNY": -5
        ])
        XCTAssertEqual(try JSONDecoder().decode(AIProviderProfile.self, from: data).monthlyBudgetCNY, 0)
    }

    func testMalformedSummaryCountsAreClamped() throws {
        let data = Data(#"{"day":"2026-12-02","source":"keyboard","total":{"calls":-3,"tokens":7}}"#.utf8)
        let summary = try JSONDecoder().decode(AIUsageDailySummary.self, from: data)
        XCTAssertEqual(summary.total.calls, 0)
        XCTAssertEqual(summary.total.tokens, 7)
    }

    func testTooManyModelsFoldIntoOther() {
        var snapshot = AIUsageSnapshot()
        for index in 0..<80 {
            snapshot.append(entry(id: "m\(index)", at: date(), model: "model-\(index)"), calendar: calendar)
        }
        let models = snapshot.daily.first?.models ?? [:]
        XCTAssertLessThanOrEqual(models.count, AIUsageDailySummary.maximumGroups)
        XCTAssertEqual(models.values.reduce(0) { $0 + $1.calls }, 80)
    }

    func testLegacyFileMigratesOnceAndAppendKeepsBoth() {
        withFiles { name, legacy in
            let now = Date()
            let old = [entry(id: "old1", at: now.addingTimeInterval(-60), service: nil, source: .legacy),
                       entry(id: "old2", at: now.addingTimeInterval(-50), service: nil, source: .legacy)]
            XCTAssertTrue(AppGroup.writeJSON(old, to: legacy))
            let first = AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy)
            XCTAssertEqual(first.entries.count, 2)
            let second = AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy)
            XCTAssertEqual(second.daily.reduce(0) { $0 + $1.total.calls }, 2, "迁移只做一次")
            AIUsageLedgerStore.append(entry(id: "new", at: now), fileName: name, legacyFileName: legacy)
            let after = AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy)
            XCTAssertEqual(after.entries.first?.id, "new")
            XCTAssertEqual(after.daily.reduce(0) { $0 + $1.total.calls }, 3)
        }
    }

    func testStoreMergeIsIdempotentAndClearIsDurable() {
        withFiles { name, legacy in
            let now = Date()
            var keyboard = AIUsageSnapshot()
            keyboard.append(entry(id: "k", at: now.addingTimeInterval(-30), source: .keyboard), calendar: TypingStatsDayKey.calendar(.current))
            XCTAssertTrue(AIUsageLedgerStore.merge(keyboard, fileName: name, legacyFileName: legacy))
            XCTAssertTrue(AIUsageLedgerStore.merge(keyboard, fileName: name, legacyFileName: legacy))
            XCTAssertEqual(AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy).entries.count, 1)
            XCTAssertTrue(AIUsageLedgerStore.clear(at: now, fileName: name, legacyFileName: legacy))
            XCTAssertTrue(AIUsageLedgerStore.merge(keyboard, fileName: name, legacyFileName: legacy))
            XCTAssertTrue(AIUsageLedgerStore.snapshot(fileName: name, legacyFileName: legacy).entries.isEmpty)
        }
    }

    func testFutureClearFromAReceiptIsRejected() {
        withFiles { name, legacy in
            let bad = AIUsageSnapshot(clearedBefore: Date().addingTimeInterval(86_400))
            XCTAssertFalse(AIUsageLedgerStore.merge(bad, fileName: name, legacyFileName: legacy))
        }
    }

    func testExtremeLedgerFieldsClampWithoutOverflowAndCostDoesNotTrap() throws {
        let huge = AIUsageLedgerEntry(
            id: "huge",
            timestamp: Int(date().timeIntervalSince1970),
            provider: "openAICompatible",
            model: "deepseek-chat",
            feature: "polish",
            thinkingMode: "off",
            ttftMs: Int.max,
            totalMs: Int.max,
            inputChars: Int.max,
            outputChars: Int.max,
            thoughtChars: Int.max,
            promptTokens: Int.max,
            completionTokens: Int.max,
            source: .app
        )
        XCTAssertEqual(huge.inputChars, AIUsageLedgerEntry.maximumField)
        XCTAssertEqual(huge.outputChars, AIUsageLedgerEntry.maximumField)
        XCTAssertEqual(huge.thoughtChars, AIUsageLedgerEntry.maximumField)
        XCTAssertEqual(huge.promptTokens, AIUsageLedgerEntry.maximumField)
        XCTAssertEqual(huge.completionTokens, AIUsageLedgerEntry.maximumField)

        let cost = AICostEstimator.estimateUSD(for: huge)
        XCTAssertTrue(cost.isFinite && cost > 0)

        var totals = AIUsageTotals()
        totals.calls = AIUsageTotals.maximum - 1
        totals.tokens = AIUsageTotals.maximum - 1
        totals.inputChars = AIUsageTotals.maximum - 1
        totals.outputChars = AIUsageTotals.maximum - 1
        totals.thoughtChars = AIUsageTotals.maximum - 1
        totals.costMicroUSD = AIUsageTotals.maximum - 1
        totals.add(huge)
        XCTAssertEqual(totals.calls, AIUsageTotals.maximum)
        XCTAssertEqual(totals.tokens, AIUsageTotals.maximum)
        XCTAssertEqual(totals.inputChars, AIUsageTotals.maximum)
        XCTAssertEqual(totals.costMicroUSD, AIUsageTotals.maximum)
    }

    func testSameSecondPostClearEntryPreservedBySubSecondTimestamp() {
        let baseSec = floor(date().timeIntervalSince1970)
        let clearTime = Date(timeIntervalSince1970: baseSec + 0.25)
        let afterCall = AIUsageLedgerEntry(
            id: "after-subsec",
            timestamp: Int(baseSec),
            timestampSeconds: baseSec + 0.75,
            provider: "openAICompatible",
            model: "deepseek-chat",
            feature: "polish",
            thinkingMode: "off",
            ttftMs: 50,
            totalMs: 120,
            inputChars: 10,
            outputChars: 20,
            thoughtChars: 0,
            source: .app
        )
        var snap = AIUsageSnapshot()
        snap.append(afterCall, calendar: calendar)
        let cleared = snap.applyingClear(clearTime, calendar: calendar)
        XCTAssertEqual(cleared.entries.map(\.id), ["after-subsec"])
    }
}
