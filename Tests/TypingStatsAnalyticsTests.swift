import Foundation
import XCTest

final class TypingStatsAnalyticsTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        value.firstWeekday = 2
        return value
    }

    private func date(_ day: Int = 2, hour: Int = 12, minute: Int = 0, second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day,
                                          hour: hour, minute: minute, second: second))!
    }

    private var allowed: TypingStatsRecordingContext {
        TypingStatsRecordingContext(enabled: true, isIncognito: false,
                                    isSecureField: false, scheme: "quanpin")
    }

    private func withStore(_ body: (TypingStatsStore) throws -> Void) rethrows {
        try withNamedStore { store, _ in try body(store) }
    }

    private func withNamedStore(_ body: (TypingStatsStore, String) throws -> Void) rethrows {
        let name = "test_typing_\(UUID().uuidString).json"
        let store = TypingStatsStore(fileName: name, calendar: calendar)
        defer {
            store.flush()
            try? FileManager.default.removeItem(at: AppGroup.fileURL(name))
        }
        try body(store, name)
    }

    func testLegacyDailyStatDecodesNewCountersAsZero() throws {
        let data = Data(#"{"chars":12,"activeSeconds":8}"#.utf8)
        let stat = try JSONDecoder().decode(TypingDailyStat.self, from: data)
        XCTAssertEqual(stat.chars, 12)
        XCTAssertEqual(stat.activeSeconds, 8)
        XCTAssertEqual(stat.deletes, 0)
        XCTAssertEqual(stat.corrections, 0)
        XCTAssertEqual(stat.glideWords, 0)
        XCTAssertEqual(stat.hourlyChars, Array(repeating: 0, count: 24))
        XCTAssertEqual(stat.schemeChars, [:])
        XCTAssertEqual(stat.fastestMinuteChars, 0)
    }

    func testPrivateContextsNeverRecordAnyStatistic() {
        withStore { store in
            let contexts = [
                TypingStatsRecordingContext(enabled: false, isIncognito: false, isSecureField: false, scheme: "quanpin"),
                TypingStatsRecordingContext(enabled: true, isIncognito: true, isSecureField: false, scheme: "quanpin"),
                TypingStatsRecordingContext(enabled: true, isIncognito: false, isSecureField: true, scheme: "quanpin")
            ]
            for context in contexts {
                store.recordCommit(text: "private", context: context, at: date())
                store.recordDelete(count: 1, context: context, at: date())
                store.recordCorrection(context: context, at: date())
                store.recordGlideWord(context: context, at: date())
            }
            XCTAssertTrue(store.snapshot().days.isEmpty)
        }
    }

    func testEmptyCommitDoesNotCreateADay() {
        withStore { store in
            store.recordCommit(text: "", context: allowed, at: date())
            XCTAssertTrue(store.snapshot().days.isEmpty)
        }
    }

    func testOutOfOrderRecordingKeepsNewerDays() {
        withNamedStore { store, name in
            store.recordCommit(text: "新", context: allowed, at: date(2))
            store.recordCommit(text: "旧的", context: allowed, at: date(1))
            store.flush()
            let reread = TypingStatsStore(fileName: name, calendar: calendar).snapshot().days
            XCTAssertEqual(reread["2026-12-02"]?.chars, 1)
            XCTAssertEqual(reread["2026-12-01"]?.chars, 2)
        }
    }

    func testImportReportedAsSavedIsReadableByAnotherStore() {
        withNamedStore { store, name in
            store.recordCommit(text: "尚未落盘", context: allowed, at: date())
            XCTAssertTrue(store.merge(store.snapshot(), now: date()))
            let reread = TypingStatsStore(fileName: name, calendar: calendar).snapshot()
            XCTAssertEqual(reread.days["2026-12-02"]?.chars, 4)
        }
    }

    func testCommitsPopulateHourSchemeAndSeparateEventCounters() {
        withStore { store in
            store.recordCommit(text: "你好", context: allowed, at: date(hour: 9))
            var t9 = allowed
            t9.scheme = "t9"
            store.recordCommit(text: "世界！", context: t9, at: date(hour: 9, second: 10))
            store.recordDelete(count: 2, context: allowed, at: date(hour: 9, second: 11))
            store.recordCorrection(context: allowed, at: date(hour: 9, second: 12))
            store.recordGlideWord(context: allowed, at: date(hour: 9, second: 13))
            let stat = store.snapshot().days["2026-12-02"]
            XCTAssertEqual(stat?.chars, 5)
            XCTAssertEqual(stat?.hourlyChars[9], 5)
            XCTAssertEqual(stat?.schemeChars["quanpin"], 2)
            XCTAssertEqual(stat?.schemeChars["t9"], 3)
            XCTAssertEqual(stat?.deletes, 2)
            XCTAssertEqual(stat?.corrections, 1)
            XCTAssertEqual(stat?.glideWords, 1)
            XCTAssertEqual(stat?.activeSeconds ?? -1, 10, accuracy: 0.001)
        }
    }

    func testMidnightActivityIsSplitBetweenTheTwoDays() {
        withStore { store in
            store.recordCommit(text: "甲", context: allowed, at: date(1, hour: 23, minute: 59, second: 55))
            store.recordCommit(text: "乙", context: allowed, at: date(hour: 0, second: 5))
            let days = store.snapshot().days
            XCTAssertEqual(days["2026-12-01"]?.activeSeconds ?? -1, 5, accuracy: 0.001)
            XCTAssertEqual(days["2026-12-02"]?.activeSeconds ?? -1, 5, accuracy: 0.001)
        }
    }

    func testPrivateGapDoesNotCountAsActiveTypingTime() {
        withStore { store in
            var hidden = allowed
            hidden.isIncognito = true
            store.recordCommit(text: "甲", context: allowed, at: date())
            store.recordCommit(text: "秘密", context: hidden, at: date(second: 10))
            store.recordCommit(text: "乙", context: allowed, at: date(second: 20))
            let stat = store.snapshot().days["2026-12-02"]
            XCTAssertEqual(stat?.chars, 2)
            XCTAssertEqual(stat?.activeSeconds, 0)
        }
    }

    func testFastestMinuteUsesARollingWindowInsteadOfWholeSession() {
        withStore { store in
            store.recordCommit(text: "甲乙", context: allowed, at: date())
            store.recordCommit(text: "丙丁戊", context: allowed, at: date(second: 30))
            store.recordCommit(text: "己", context: allowed, at: date(minute: 1, second: 1))
            XCTAssertEqual(store.snapshot().days["2026-12-02"]?.fastestMinuteChars, 5)
        }
    }

    func testReloadDoesNotDiscardPendingCommits() {
        withStore { store in
            store.recordCommit(text: "尚未落盘", context: allowed, at: date())
            store.reloadFromDisk()
            XCTAssertEqual(store.snapshot().days["2026-12-02"]?.chars, 4)
        }
    }

    func testMergeTakesComponentMaximaAndIsIdempotent() {
        withStore { store in
            var first = TypingDailyStat(chars: 12, activeSeconds: 5)
            first.deletes = 3
            first.hourlyChars[9] = 12
            var second = TypingDailyStat(chars: 10, activeSeconds: 8)
            second.deletes = 4
            second.hourlyChars[9] = 10
            XCTAssertTrue(store.merge(TypingStatsSnapshot(days: ["2026-12-02": first]), now: date()))
            let incoming = TypingStatsSnapshot(days: ["2026-12-02": second])
            XCTAssertTrue(store.merge(incoming, now: date()))
            XCTAssertTrue(store.merge(incoming, now: date()))
            let result = store.snapshot().days["2026-12-02"]
            XCTAssertEqual(result?.chars, 12)
            XCTAssertEqual(result?.activeSeconds, 8)
            XCTAssertEqual(result?.deletes, 4)
            XCTAssertEqual(result?.hourlyChars[9], 12)
        }
    }

    func testClearAllRejectsAnOldGenerationOfTheCurrentDay() {
        withStore { store in
            store.recordCommit(text: "旧统计", context: allowed, at: date())
            let old = store.snapshot()
            XCTAssertTrue(store.clearAll(at: date(second: 10)))
            XCTAssertTrue(store.merge(old, now: date(second: 20)))
            XCTAssertTrue(store.snapshot().days.isEmpty)
            store.recordCommit(text: "新", context: allowed, at: date(second: 30))
            XCTAssertEqual(store.snapshot().days["2026-12-02"]?.chars, 1)
            XCTAssertEqual(store.snapshot().clearedBefore, date(second: 10))
        }
    }

    func testNewGenerationReplacesAnOlderCurrentDayInsteadOfMergingItBack() {
        withStore { store in
            store.recordCommit(text: "旧的很多字", context: allowed, at: date())
            let fresh = TypingStatsSnapshot(days: ["2026-12-02": TypingDailyStat(chars: 2)],
                                            clearedBefore: date(second: 10))
            XCTAssertTrue(store.merge(fresh, now: date(second: 20)))
            XCTAssertEqual(store.snapshot().days["2026-12-02"]?.chars, 2)
        }
    }

    func testMidnightClearPreservesTheBoundaryDay() {
        withStore { store in
            let snapshot = TypingStatsSnapshot(days: [
                "2026-12-01": TypingDailyStat(chars: 10),
                "2026-12-02": TypingDailyStat(chars: 20)
            ])
            XCTAssertTrue(store.merge(snapshot, now: date()))
            XCTAssertTrue(store.clear(before: date(hour: 0), now: date()))
            XCTAssertNil(store.snapshot().days["2026-12-01"])
            XCTAssertEqual(store.snapshot().days["2026-12-02"]?.chars, 20)
        }
    }

    func testMalformedAndFutureRecordsCannotPolluteStatistics() {
        withStore { store in
            var invalid = TypingDailyStat(chars: -10, activeSeconds: -.infinity)
            invalid.deletes = Int.max
            invalid.hourlyChars = [-1, Int.max]
            invalid.schemeChars = ["private text": 200, "quanpin": -2]
            let incoming = TypingStatsSnapshot(days: [
                "2026-12-02": invalid,
                "2026-02-30": TypingDailyStat(chars: 100),
                "2026-12-03": TypingDailyStat(chars: 200)
            ])
            XCTAssertTrue(store.merge(incoming, now: date()))
            let result = store.snapshot().days["2026-12-02"]
            XCTAssertEqual(result?.chars, 0)
            XCTAssertEqual(result?.activeSeconds, 0)
            XCTAssertEqual(result?.deletes, 1_000_000_000)
            XCTAssertEqual(result?.hourlyChars.count, 24)
            XCTAssertEqual(result?.hourlyChars[0], 0)
            XCTAssertEqual(result?.hourlyChars[1], 1_000_000_000)
            XCTAssertNil(result?.schemeChars["private text"])
            XCTAssertNil(store.snapshot().days["2026-02-30"])
            XCTAssertNil(store.snapshot().days["2026-12-03"])
        }
    }

    func testFutureResetCannotEraseValidLocalStatistics() {
        withStore { store in
            store.recordCommit(text: "保留", context: allowed, at: date())
            let bad = TypingStatsSnapshot(days: [:], clearedBefore: date(3))
            XCTAssertFalse(store.merge(bad, now: date()))
            XCTAssertEqual(store.snapshot().days["2026-12-02"]?.chars, 2)
        }
    }

    func testRetentionKeeps1100CalendarDaysRatherThanJustNonemptyEntries() {
        withStore { store in
            var days: [String: TypingDailyStat] = [:]
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            for offset in 0...1100 {
                let value = calendar.date(byAdding: .day, value: -offset, to: date())!
                days[formatter.string(from: value)] = TypingDailyStat(chars: 1)
            }
            XCTAssertTrue(store.merge(TypingStatsSnapshot(days: days), now: date()))
            XCTAssertEqual(store.snapshot().days.count, 1100)
            XCTAssertEqual(store.snapshot().days["2026-12-02"]?.chars, 1)
        }
    }

    func testWeekAndMonthBoundariesUseTheCalendar() {
        let analytics = TypingStatsAnalytics(snapshot: TypingStatsSnapshot(days: [:]), calendar: calendar, now: date())
        let week = analytics.interval(period: .week, anchor: date())
        XCTAssertEqual(calendar.component(.day, from: week.start), 30)
        XCTAssertEqual(calendar.component(.month, from: week.start), 11)
        let month = analytics.interval(period: .month, anchor: date())
        XCTAssertEqual(month.start, date(1, hour: 0))
        XCTAssertEqual(calendar.component(.month, from: month.end), 1)
        XCTAssertEqual(calendar.component(.year, from: month.end), 2027)
    }

    func testDayIntervalRespectsDaylightSavingInsteadOfAssuming86400Seconds() {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let spring = local.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!
        let analytics = TypingStatsAnalytics(snapshot: TypingStatsSnapshot(days: [:]), calendar: local, now: spring)
        XCTAssertEqual(analytics.interval(period: .day, anchor: spring).duration, 23 * 3600)
    }

    func testTrendPadsMissingDaysAndCurrentPeriodComparesEqualElapsedDays() {
        let days = [
            "2026-11-01": TypingDailyStat(chars: 10),
            "2026-11-02": TypingDailyStat(chars: 10),
            "2026-11-20": TypingDailyStat(chars: 500),
            "2026-12-01": TypingDailyStat(chars: 10),
            "2026-12-02": TypingDailyStat(chars: 20)
        ]
        let analytics = TypingStatsAnalytics(snapshot: TypingStatsSnapshot(days: days), calendar: calendar,
                                             now: date(hour: 23, minute: 59, second: 59))
        let result = analytics.summary(period: .month, anchor: date())
        XCTAssertEqual(result.current.chars, 30)
        XCTAssertEqual(result.previous?.chars, 20)
        XCTAssertEqual(result.charsChange ?? -100, 50, accuracy: 0.001)
        XCTAssertEqual(analytics.trend(period: .month, anchor: date()).count, 31)
        XCTAssertEqual(analytics.trend(period: .day, anchor: date()).count, 24)
    }

    func testMissingComparisonHasNoInventedPercentage() {
        let snapshot = TypingStatsSnapshot(days: ["2026-12-02": TypingDailyStat(chars: 2)])
        let analytics = TypingStatsAnalytics(snapshot: snapshot, calendar: calendar, now: date())
        XCTAssertNil(analytics.summary(period: .day, anchor: date()).charsChange)
        XCTAssertNil(analytics.summary(period: .all, anchor: date()).previous)
    }

    func testStreaksRequireActualCharactersNotJustDeleteEvents() {
        let snapshot = TypingStatsSnapshot(days: [
            "2026-11-28": TypingDailyStat(chars: 8),
            "2026-11-29": TypingDailyStat(chars: 9),
            "2026-11-30": TypingDailyStat(chars: 10),
            "2026-12-01": TypingDailyStat(chars: 0),
            "2026-12-02": TypingDailyStat(chars: 4)
        ])
        let analytics = TypingStatsAnalytics(snapshot: snapshot, calendar: calendar, now: date())
        XCTAssertEqual(analytics.records.currentStreak, 1)
        XCTAssertEqual(analytics.records.longestStreak, 3)
        XCTAssertEqual(analytics.records.bestDay, "2026-11-30")
        XCTAssertEqual(analytics.records.totalChars, 31)
    }

    func testCSVContainsNumericDailyRowsAndNotInputContent() {
        var stat = TypingDailyStat(chars: 12, activeSeconds: 30)
        stat.deletes = 3
        let analytics = TypingStatsAnalytics(snapshot: TypingStatsSnapshot(days: ["2026-12-02": stat]),
                                             calendar: calendar, now: date())
        let csv = analytics.csv()
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("日期,字数,活跃秒数,删除次数"))
        XCTAssertTrue(lines[1].hasPrefix("2026-12-02,12,30,3,"))
        XCTAssertFalse(csv.contains("private"))
    }

    func testPreviousMonthRecapComparesWithTheMonthBefore() throws {
        let snapshot = TypingStatsSnapshot(days: [
            "2026-10-05": TypingDailyStat(chars: 100),
            "2026-11-03": TypingDailyStat(chars: 50),
            "2026-11-04": TypingDailyStat(chars: 300),
            "2026-11-05": TypingDailyStat(chars: 20),
            "2026-12-01": TypingDailyStat(chars: 999)
        ])
        let analytics = TypingStatsAnalytics(snapshot: snapshot, calendar: calendar, now: date())
        let recap = try XCTUnwrap(analytics.previousMonthRecap())
        XCTAssertEqual(recap.monthKey, "2026-11")
        XCTAssertEqual(recap.chars, 370)
        XCTAssertEqual(recap.previousChars, 100)
        XCTAssertEqual(recap.change ?? 0, 270, accuracy: 0.001)
        XCTAssertEqual(recap.busiestDay, "2026-11-04")
        XCTAssertEqual(recap.longestStreak, 3)
        XCTAssertFalse(recap.isAllTimeBestDay, "12 月 1 日的 999 字才是历史最高")
    }

    func testNoRecapIsInventedForAMonthWithoutTyping() {
        let snapshot = TypingStatsSnapshot(days: ["2026-12-01": TypingDailyStat(chars: 5)])
        let analytics = TypingStatsAnalytics(snapshot: snapshot, calendar: calendar, now: date())
        XCTAssertNil(analytics.previousMonthRecap())
        XCTAssertNil(analytics.monthRecap(containing: date()), "本月还没结束，不生成回顾")
    }

    func testYearRecapAndHeatmapUseOnlyThatYear() throws {
        var busy = TypingDailyStat(chars: 400, activeSeconds: 120)
        busy.hourlyChars[21] = 400
        busy.schemeChars["xiaohe"] = 300
        busy.fastestMinuteChars = 88
        let snapshot = TypingStatsSnapshot(days: [
            "2025-12-31": TypingDailyStat(chars: 7000),
            "2026-03-01": TypingDailyStat(chars: 100),
            "2026-03-02": busy,
            "2026-11-30": TypingDailyStat(chars: 50)
        ])
        let analytics = TypingStatsAnalytics(snapshot: snapshot, calendar: calendar, now: date())
        XCTAssertEqual(analytics.availableYears, [2026, 2025])
        let recap = try XCTUnwrap(analytics.yearRecap(2026))
        XCTAssertEqual(recap.chars, 550)
        XCTAssertEqual(recap.activeDays, 3)
        XCTAssertEqual(recap.busiestMonth, 3)
        XCTAssertEqual(recap.busiestMonthChars, 500)
        XCTAssertEqual(recap.busiestDay, "2026-03-02")
        XCTAssertEqual(recap.longestStreak, 2)
        XCTAssertEqual(recap.peakHour, 21)
        XCTAssertEqual(recap.fastestMinuteChars, 88)
        XCTAssertEqual(recap.topScheme?.id, "xiaohe")
        XCTAssertEqual(recap.firstDay, "2026-03-01")
        XCTAssertEqual(recap.lastDay, "2026-11-30")
        XCTAssertNil(analytics.yearRecap(2024))
        let heat = analytics.heatmapDays(year: 2026)
        XCTAssertEqual(heat.count, 365)
        XCTAssertEqual(heat.first?.day, "2026-01-01")
        let levels = TypingStatsAnalytics.heatLevels(for: heat)
        XCTAssertNil(levels["2026-01-01"], "没有字的日子不着色")
        XCTAssertEqual(levels["2026-03-02"], 4)
    }

    func testYearRecapEquatableAndTopSchemeShareNeverExceedsOne() throws {
        var over = TypingDailyStat(chars: 50, activeSeconds: 30)
        over.schemeChars = ["quanpin": 120, "xiaohe": 30]
        let analytics = TypingStatsAnalytics(snapshot: TypingStatsSnapshot(days: ["2026-06-01": over]),
                                             calendar: calendar, now: date())
        let first = try XCTUnwrap(analytics.yearRecap(2026))
        let second = try XCTUnwrap(analytics.yearRecap(2026))
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.topScheme, second.topScheme)
        XCTAssertLessThanOrEqual(first.topScheme?.share ?? 2.0, 1.0)
        XCTAssertEqual(first.topScheme?.share ?? 0, 120.0 / 150.0, accuracy: 0.001)
    }

    func testWubiSchemeNeverMisattributedToT9Layout() {
        var settings = LingxiSettings()
        settings.layoutMode = .t9Nine
        settings.inputScheme = .wubi86
        let ctx = TypingStatsRecordingContext(settings: settings, isSecureField: false)
        XCTAssertEqual(ctx.scheme, InputScheme.wubi86.rawValue)

        settings.inputScheme = .quanpin
        let t9Ctx = TypingStatsRecordingContext(settings: settings, isSecureField: false)
        XCTAssertEqual(t9Ctx.scheme, "t9")
    }

    func testQualityMetricsAreZeroForLegacyDataPrivacyGatedMergedAndAggregated() throws {
        // 1. 旧版 JSON 解码新增质量指标默认为 0
        let legacy = try JSONDecoder().decode(TypingDailyStat.self, from: Data(#"{"chars":20,"activeSeconds":10}"#.utf8))
        XCTAssertEqual(legacy.top1Commits, 0)
        XCTAssertEqual(legacy.top2to5Commits, 0)
        XCTAssertEqual(legacy.otherRankCommits, 0)
        XCTAssertEqual(legacy.resplitCount, 0)
        XCTAssertEqual(legacy.quickUndoCount, 0)

        // 2. 隐私场景（无痕/密码框/关闭统计）绝不记录质量计数
        try withStore { store in
            let blocked = [
                TypingStatsRecordingContext(enabled: false, isIncognito: false, isSecureField: false, scheme: "quanpin"),
                TypingStatsRecordingContext(enabled: true, isIncognito: true, isSecureField: false, scheme: "quanpin"),
                TypingStatsRecordingContext(enabled: true, isIncognito: false, isSecureField: true, scheme: "quanpin")
            ]
            for ctx in blocked {
                store.recordCandidateRank(0, context: ctx, at: date())
                store.recordResplit(context: ctx, at: date())
                store.recordQuickUndo(context: ctx, at: date())
            }
            XCTAssertTrue(store.snapshot().days.isEmpty)

            // 3. 正常场景精确分桶与首选命中率汇总
            store.recordCandidateRank(0, context: allowed, at: date(2))
            store.recordCandidateRank(0, context: allowed, at: date(2))
            store.recordCandidateRank(0, context: allowed, at: date(2))
            store.recordCandidateRank(2, context: allowed, at: date(2))
            store.recordCandidateRank(7, context: allowed, at: date(2))
            store.recordResplit(context: allowed, at: date(2))
            store.recordQuickUndo(context: allowed, at: date(2))

            let stat = try XCTUnwrap(store.snapshot().days["2026-12-02"])
            XCTAssertEqual(stat.top1Commits, 3)
            XCTAssertEqual(stat.top2to5Commits, 1)
            XCTAssertEqual(stat.otherRankCommits, 1)
            XCTAssertEqual(stat.resplitCount, 1)
            XCTAssertEqual(stat.quickUndoCount, 1)

            // 4. 合并取逐项最大值
            var incoming = TypingDailyStat(chars: 10, activeSeconds: 5)
            incoming.top1Commits = 4
            incoming.top2to5Commits = 1
            incoming.otherRankCommits = 0
            incoming.resplitCount = 2
            incoming.quickUndoCount = 1
            let merged = stat.merging(incoming)
            XCTAssertEqual(merged.top1Commits, 4)
            XCTAssertEqual(merged.top2to5Commits, 1)
            XCTAssertEqual(merged.otherRankCommits, 1)
            XCTAssertEqual(merged.resplitCount, 2)
            XCTAssertEqual(merged.quickUndoCount, 1)

            // 5. Analytics 首选命中率计算（3 / 5 = 0.6）
            let analytics = TypingStatsAnalytics(snapshot: store.snapshot(), calendar: calendar, now: date(2))
            let summary = analytics.summary(period: .day, anchor: date(2))
            XCTAssertEqual(summary.current.rankedCommits, 5)
            XCTAssertEqual(summary.current.top1HitRate ?? -1, 0.6, accuracy: 0.0001)
            XCTAssertEqual(summary.current.resplitCount, 1)
            XCTAssertEqual(summary.current.quickUndoCount, 1)
        }
    }
}
