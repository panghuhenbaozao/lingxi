import Foundation

/// 上个月的摘要卡片：字数、和前一个月的对比、最活跃的一天、新纪录。
struct TypingMonthRecap: Equatable {
    let monthKey: String
    let monthStart: Date
    let chars: Int
    let activeDays: Int
    let previousChars: Int
    let busiestDay: String?
    let busiestDayChars: Int
    let isAllTimeBestDay: Bool
    let longestStreak: Int

    var change: Double? {
        guard previousChars > 0 else { return nil }
        return Double(chars - previousChars) / Double(previousChars) * 100
    }
}

/// 年度回顾：只有数字和日期，分享图片也只用这些。
struct TypingYearRecap: Equatable {
    let year: Int
    let chars: Int
    let activeDays: Int
    let activeSeconds: TimeInterval
    let busiestMonth: Int?
    let busiestMonthChars: Int
    let busiestDay: String?
    let busiestDayChars: Int
    let longestStreak: Int
    let fastestMinuteChars: Int
    let peakHour: Int?
    let topScheme: TypingStatsSchemeShare?
    /// 这一年里第一天和最后一天有记录的日期；隔离沙盒下只到最近一次带回
    let firstDay: String?
    let lastDay: String?
    let monthlyChars: [Int]
}

extension TypingStatsAnalytics {
    /// 有统计的年份，新的在前
    var availableYears: [Int] {
        Set(dailyRows.filter { $0.stat.chars > 0 }.map { calendar.component(.year, from: $0.date) })
            .sorted(by: >)
    }

    /// 上一个自然月的回顾；那个月没有打字时返回 nil，不生成空卡片。
    func previousMonthRecap() -> TypingMonthRecap? {
        guard let thisMonth = calendar.dateInterval(of: .month, for: now),
              let previousAnchor = calendar.date(byAdding: .month, value: -1, to: thisMonth.start) else { return nil }
        return monthRecap(containing: previousAnchor)
    }

    func monthRecap(containing anchor: Date) -> TypingMonthRecap? {
        // 只回顾已经结束的月份
        guard let month = calendar.dateInterval(of: .month, for: anchor), month.end <= now else { return nil }
        let rows = dailyRows.filter { $0.date >= month.start && $0.date < month.end && $0.stat.chars > 0 }
        guard !rows.isEmpty else { return nil }
        let chars = rows.reduce(0) { $0 + $1.stat.chars }
        var previousChars = 0
        if let previousAnchor = calendar.date(byAdding: .month, value: -1, to: month.start),
           let previous = calendar.dateInterval(of: .month, for: previousAnchor) {
            previousChars = metrics(in: previous).chars
        }
        let busiest = rows.max { $0.stat.chars == $1.stat.chars ? $0.day > $1.day : $0.stat.chars < $1.stat.chars }
        let allTimeBest = records.bestDayChars
        let parts = calendar.dateComponents([.year, .month], from: month.start)
        return TypingMonthRecap(
            monthKey: String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0),
            monthStart: month.start,
            chars: chars,
            activeDays: rows.count,
            previousChars: previousChars,
            busiestDay: busiest?.day,
            busiestDayChars: busiest?.stat.chars ?? 0,
            isAllTimeBestDay: (busiest?.stat.chars ?? 0) > 0 && (busiest?.stat.chars ?? 0) >= allTimeBest,
            longestStreak: longestStreak(in: rows)
        )
    }

    func yearRecap(_ year: Int) -> TypingYearRecap? {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return nil }
        let rows = dailyRows.filter { $0.date >= start && $0.date < end && $0.stat.chars > 0 }
        guard !rows.isEmpty else { return nil }
        var monthly = Array(repeating: 0, count: 12)
        var hourly = Array(repeating: 0, count: 24)
        var schemes: [String: Int] = [:]
        for row in rows {
            let month = calendar.component(.month, from: row.date)
            monthly[month - 1] = min(TypingDailyStat.maximumCount, monthly[month - 1] + row.stat.chars)
            for hour in 0..<24 { hourly[hour] += row.stat.hourlyChars[hour] }
            for (scheme, count) in row.stat.schemeChars { schemes[scheme, default: 0] += count }
        }
        let total = rows.reduce(0) { $0 + $1.stat.chars }
        let classified = schemes.values.reduce(0, +)
        if total > classified { schemes["other", default: 0] += total - classified }
        let schemeTotal = max(total, classified)
        let busiestMonthIndex = monthly.indices.max { monthly[$0] == monthly[$1] ? $0 > $1 : monthly[$0] < monthly[$1] }
        let busiest = rows.max { $0.stat.chars == $1.stat.chars ? $0.day > $1.day : $0.stat.chars < $1.stat.chars }
        let peak = hourly.indices.max { hourly[$0] == hourly[$1] ? $0 > $1 : hourly[$0] < hourly[$1] }
        let topScheme = schemes.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
        return TypingYearRecap(
            year: year,
            chars: total,
            activeDays: rows.count,
            activeSeconds: rows.reduce(0) { $0 + $1.stat.activeSeconds },
            busiestMonth: busiestMonthIndex.map { $0 + 1 },
            busiestMonthChars: busiestMonthIndex.map { monthly[$0] } ?? 0,
            busiestDay: busiest?.day,
            busiestDayChars: busiest?.stat.chars ?? 0,
            longestStreak: longestStreak(in: rows),
            fastestMinuteChars: rows.map(\.stat.fastestMinuteChars).max() ?? 0,
            peakHour: peak.flatMap { hourly[$0] > 0 ? $0 : nil },
            topScheme: topScheme.map { TypingStatsSchemeShare(id: $0.key, chars: $0.value,
                                                              share: schemeTotal > 0 ? min(1.0, Double($0.value) / Double(schemeTotal)) : 0) },
            firstDay: rows.first?.day,
            lastDay: rows.last?.day,
            monthlyChars: monthly
        )
    }

    /// 按日历计算的最长连续天数（只算有字数的日子）
    func longestStreak(in rows: [TypingStatsDayRow]) -> Int {
        var longest = 0
        var run = 0
        var previous: Date?
        for row in rows.sorted(by: { $0.date < $1.date }) where row.stat.chars > 0 {
            let expected = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
            run = expected == row.date ? run + 1 : 1
            longest = max(longest, run)
            previous = row.date
        }
        return longest
    }

    /// 年度热力图：给定年份每一天的字数（没有记录的日子为 0），按日期升序。
    func heatmapDays(year: Int) -> [TypingStatsDayRow] {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return [] }
        let lookup = Dictionary(uniqueKeysWithValues: dailyRows.map { ($0.day, $0) })
        var result: [TypingStatsDayRow] = []
        var cursor = start
        while cursor < end && result.count < 367 {
            let key = TypingStatsDayKey.string(cursor, calendar: calendar)
            result.append(lookup[key] ?? TypingStatsDayRow(day: key, date: cursor, stat: TypingDailyStat()))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return result
    }

    /// 热力图颜色等级 0...4：0 表示当天没有字，其余按这一年有字日子的四分位划分。
    static func heatLevels(for rows: [TypingStatsDayRow]) -> [String: Int] {
        let values = rows.map(\.stat.chars).filter { $0 > 0 }.sorted()
        guard !values.isEmpty else { return [:] }
        func quantile(_ q: Double) -> Int { values[min(values.count - 1, Int(Double(values.count - 1) * q))] }
        let cuts = [quantile(0.25), quantile(0.5), quantile(0.75)]
        var levels: [String: Int] = [:]
        for row in rows where row.stat.chars > 0 {
            levels[row.day] = 1 + cuts.filter { row.stat.chars > $0 }.count
        }
        return levels
    }
}
