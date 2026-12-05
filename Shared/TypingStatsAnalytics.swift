import Foundation

enum TypingStatsPeriod: String, CaseIterable, Identifiable {
    case day, week, month, year, all
    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        case .year: return "年"
        case .all: return "全部"
        }
    }

    var component: Calendar.Component {
        switch self {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        case .all: return .day
        }
    }
}

struct TypingStatsMetrics: Equatable {
    var chars = 0
    var activeSeconds: TimeInterval = 0
    var deletes = 0
    var corrections = 0
    var glideWords = 0
    var top1Commits = 0
    var top2to5Commits = 0
    var otherRankCommits = 0
    var resplitCount = 0
    var quickUndoCount = 0

    var averageCharsPerMinute: Double { activeSeconds > 0 ? Double(chars) * 60 / activeSeconds : 0 }
    var deletionRate: Double { chars > 0 ? Double(deletes) / Double(chars) : 0 }
    var rankedCommits: Int { top1Commits + top2to5Commits + otherRankCommits }
    var top1HitRate: Double? { rankedCommits > 0 ? Double(top1Commits) / Double(rankedCommits) : nil }
}

struct TypingStatsPeriodSummary {
    let interval: DateInterval
    let previousInterval: DateInterval?
    let current: TypingStatsMetrics
    let previous: TypingStatsMetrics?
    let comparisonLabel: String

    var charsChange: Double? { change(Double(current.chars), previous.map { Double($0.chars) }) }
    var activeSecondsChange: Double? { change(current.activeSeconds, previous?.activeSeconds) }
    var speedChange: Double? { change(current.averageCharsPerMinute, previous?.averageCharsPerMinute) }
    var deletionRateChange: Double? { change(current.deletionRate, previous?.deletionRate) }
    var top1HitRateChange: Double? {
        guard let cur = current.top1HitRate, let prev = previous?.top1HitRate else { return nil }
        return change(cur, prev)
    }

    private func change(_ current: Double, _ previous: Double?) -> Double? {
        guard let previous, previous > 0 else { return nil }
        return (current - previous) / previous * 100
    }
}

struct TypingStatsTrendPoint: Identifiable {
    let id: String
    let index: Int
    let date: Date
    let label: String
    let chars: Int
    let isFuture: Bool
}

struct TypingStatsDayRow: Identifiable {
    let day: String
    let date: Date
    let stat: TypingDailyStat
    var id: String { day }
}

struct TypingStatsSchemeShare: Identifiable, Equatable {
    let id: String
    let chars: Int
    let share: Double

    var title: String {
        switch id {
        case "t9": return "九宫格"
        case "english": return "英文"
        case "other": return "其他 / 旧版未分类"
        default: return InputScheme(rawValue: id)?.displayName ?? "其他"
        }
    }
}

struct TypingStatsRecords: Equatable {
    let currentStreak: Int
    let longestStreak: Int
    let bestDay: String?
    let bestDayChars: Int
    let fastestMinuteChars: Int
    let totalChars: Int
    let milestones: [Int]
}

/// 页面、图表、表格、导出和回顾共用同一份日期与汇总逻辑。
struct TypingStatsAnalytics {
    let days: [String: TypingDailyStat]
    let calendar: Calendar
    let now: Date
    private let sortedRows: [TypingStatsDayRow]

    init(snapshot: TypingStatsSnapshot, calendar: Calendar = .current, now: Date = Date()) {
        let local = TypingStatsDayKey.calendar(calendar)
        let normalized = snapshot.normalized(calendar: local, now: now)
        self.days = normalized.days
        self.calendar = local
        self.now = now
        self.sortedRows = normalized.days.compactMap { key, stat in
            guard let date = TypingStatsDayKey.date(key, calendar: local) else { return nil }
            return TypingStatsDayRow(day: key, date: date, stat: stat)
        }.sorted { $0.day < $1.day }
    }

    var dailyRows: [TypingStatsDayRow] { sortedRows }

    /// 计算将要被「清除所选日期之前」操作移除的天数与累计字数，避免盲删。
    func clearPreview(before cutoff: Date) -> (days: Int, chars: Int) {
        let affected = sortedRows.filter { $0.date < cutoff && $0.stat.chars > 0 }
        return (affected.count, affected.reduce(0) { $0 + $1.stat.chars })
    }

    func interval(period: TypingStatsPeriod, anchor: Date) -> DateInterval {
        let selected = min(anchor, now)
        if period == .all {
            let start = sortedRows.first?.date ?? calendar.startOfDay(for: now)
            let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            return DateInterval(start: start, end: max(start, end))
        }
        return calendar.dateInterval(of: period.component, for: selected)
            ?? DateInterval(start: calendar.startOfDay(for: selected), duration: 0)
    }

    func shiftedAnchor(period: TypingStatsPeriod, anchor: Date, offset: Int) -> Date? {
        guard period != .all,
              let value = calendar.date(byAdding: period.component, value: offset, to: anchor),
              let start = calendar.dateInterval(of: period.component, for: value)?.start,
              let latest = calendar.dateInterval(of: period.component, for: now)?.start,
              start <= latest else { return nil }
        if let oldest = sortedRows.first?.date,
           let oldestPeriod = calendar.dateInterval(of: period.component, for: oldest),
           start < oldestPeriod.start { return nil }
        return min(value, now)
    }

    func summary(period: TypingStatsPeriod, anchor: Date) -> TypingStatsPeriodSummary {
        let selected = interval(period: period, anchor: anchor)
        let current = metrics(in: selected)
        guard period != .all,
              let previousAnchor = calendar.date(byAdding: period.component, value: -1, to: selected.start),
              let previousFull = calendar.dateInterval(of: period.component, for: previousAnchor) else {
            return TypingStatsPeriodSummary(interval: selected, previousInterval: nil,
                                            current: current, previous: nil, comparisonLabel: "保留范围累计")
        }
        var previousRange = previousFull
        var label = "较上一周期"
        if selected.start <= now && now < selected.end && period != .day {
            // 记录粒度是天；按当前已经覆盖的日数比较，不伪称拥有旧日的逐秒数据。
            let today = calendar.startOfDay(for: now)
            let count = (calendar.dateComponents([.day], from: selected.start, to: today).day ?? 0) + 1
            if let end = calendar.date(byAdding: .day, value: count, to: previousFull.start) {
                previousRange = DateInterval(start: previousFull.start, end: min(end, previousFull.end))
            }
            label = "较上期同日数"
        } else if period == .day {
            label = "较上一日"
        }
        return TypingStatsPeriodSummary(interval: selected, previousInterval: previousRange,
                                        current: current, previous: metrics(in: previousRange),
                                        comparisonLabel: label)
    }

    func metrics(in interval: DateInterval) -> TypingStatsMetrics {
        sortedRows.reduce(into: TypingStatsMetrics()) { result, row in
            guard row.date >= interval.start && row.date < interval.end else { return }
            result.chars += row.stat.chars
            result.activeSeconds += row.stat.activeSeconds
            result.deletes += row.stat.deletes
            result.corrections += row.stat.corrections
            result.glideWords += row.stat.glideWords
            result.top1Commits += row.stat.top1Commits
            result.top2to5Commits += row.stat.top2to5Commits
            result.otherRankCommits += row.stat.otherRankCommits
            result.resplitCount += row.stat.resplitCount
            result.quickUndoCount += row.stat.quickUndoCount
        }
    }

    func rows(period: TypingStatsPeriod, anchor: Date) -> [TypingStatsDayRow] {
        let range = interval(period: period, anchor: anchor)
        return sortedRows.filter { $0.date >= range.start && $0.date < range.end }
    }

    func trend(period: TypingStatsPeriod, anchor: Date) -> [TypingStatsTrendPoint] {
        let range = interval(period: period, anchor: anchor)
        let today = calendar.startOfDay(for: now)
        if period == .day {
            let values = days[TypingStatsDayKey.string(range.start, calendar: calendar)]?.hourlyChars
                ?? Array(repeating: 0, count: 24)
            let currentHour = calendar.component(.hour, from: now)
            return (0..<24).map { hour in
                let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: range.start) ?? range.start
                return TypingStatsTrendPoint(id: "\(TypingStatsDayKey.string(range.start, calendar: calendar))-h\(hour)",
                                             index: hour, date: date, label: String(format: "%02d", hour),
                                             chars: values[hour],
                                             isFuture: range.start == today && hour > currentHour)
            }
        }
        let component: Calendar.Component = period == .week || period == .month ? .day : .month
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = component == .day ? "M/d" : (period == .all ? "yy/MM" : "M月")
        var cursor = component == .month
            ? (calendar.dateInterval(of: .month, for: range.start)?.start ?? range.start) : range.start
        var points: [TypingStatsTrendPoint] = []
        while cursor < range.end && points.count < 1100 {
            guard let next = calendar.date(byAdding: component, value: 1, to: cursor), next > cursor else { break }
            let bucket = DateInterval(start: max(range.start, cursor), end: min(next, range.end))
            points.append(TypingStatsTrendPoint(id: TypingStatsDayKey.string(cursor, calendar: calendar),
                                               index: points.count, date: cursor, label: formatter.string(from: cursor),
                                               chars: metrics(in: bucket).chars, isFuture: cursor > today))
            cursor = next
        }
        return points
    }

    func hourly(period: TypingStatsPeriod, anchor: Date) -> [Int] {
        rows(period: period, anchor: anchor).reduce(into: Array(repeating: 0, count: 24)) { result, row in
            for hour in 0..<24 { result[hour] += row.stat.hourlyChars[hour] }
        }
    }

    func schemes(period: TypingStatsPeriod, anchor: Date) -> [TypingStatsSchemeShare] {
        let selected = rows(period: period, anchor: anchor)
        var counts = selected.reduce(into: [String: Int]()) { result, row in
            for (scheme, chars) in row.stat.schemeChars { result[scheme, default: 0] += chars }
        }
        let totalChars = selected.reduce(0) { $0 + $1.stat.chars }
        let classified = counts.values.reduce(0, +)
        if totalChars > classified { counts["other", default: 0] += totalChars - classified }
        let total = max(totalChars, classified)
        return counts.filter { $0.value > 0 }.map { key, chars in
            TypingStatsSchemeShare(id: key, chars: chars, share: total > 0 ? Double(chars) / Double(total) : 0)
        }.sorted { $0.chars == $1.chars ? $0.id < $1.id : $0.chars > $1.chars }
    }

    var records: TypingStatsRecords {
        let active = sortedRows.filter { $0.stat.chars > 0 }
        var longest = 0
        var run = 0
        var previous: Date?
        for row in active {
            let expected = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
            run = expected == row.date ? run + 1 : 1
            longest = max(longest, run)
            previous = row.date
        }
        let today = calendar.startOfDay(for: now)
        var cursor = today
        if (days[TypingStatsDayKey.string(today, calendar: calendar)]?.chars ?? 0) == 0 {
            cursor = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        }
        var current = 0
        while (days[TypingStatsDayKey.string(cursor, calendar: calendar)]?.chars ?? 0) > 0 && current < 1100 {
            current += 1
            guard let previousDay = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previousDay
        }
        let best = active.max { lhs, rhs in
            lhs.stat.chars == rhs.stat.chars ? lhs.day < rhs.day : lhs.stat.chars < rhs.stat.chars
        }
        let total = active.reduce(0) { $0 + $1.stat.chars }
        return TypingStatsRecords(currentStreak: current, longestStreak: longest,
                                  bestDay: best?.day, bestDayChars: best?.stat.chars ?? 0,
                                  fastestMinuteChars: active.map(\.stat.fastestMinuteChars).max() ?? 0,
                                  totalChars: total,
                                  milestones: [10_000, 100_000, 1_000_000].filter { total >= $0 })
    }

    func csv() -> String {
        let columns = ["日期", "字数", "活跃秒数", "删除次数", "纠错次数", "滑行词数", "最快一分钟字数"]
            + (0..<24).map { String(format: "%02d时字数", $0) } + ["输入方案字数"]
        let values = sortedRows.map { row -> String in
            let stat = row.stat
            let schemes = stat.schemeChars.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
            let fields = [row.day, String(stat.chars), String(Int(stat.activeSeconds.rounded())),
                          String(stat.deletes), String(stat.corrections), String(stat.glideWords),
                          String(stat.fastestMinuteChars)] + stat.hourlyChars.map(String.init) + [schemes]
            return fields.map(Self.csvField).joined(separator: ",")
        }
        return ([columns.joined(separator: ",")] + values).joined(separator: "\r\n") + "\r\n"
    }

    private static func csvField(_ input: String) -> String {
        var value = input
        if let first = value.trimmingCharacters(in: .whitespacesAndNewlines).first, "=+-@".contains(first) {
            value = "'" + value
        }
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}
