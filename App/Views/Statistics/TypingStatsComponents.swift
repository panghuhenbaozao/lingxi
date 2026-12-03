import Charts
import SwiftUI
import UniformTypeIdentifiers

/// 统计页的日期与数字格式。日期都按统计用的本地公历计算。
enum TypingStatsFormat {
    static func formatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter
    }

    static func rangeTitle(period: TypingStatsPeriod, interval: DateInterval, calendar: Calendar) -> String {
        switch period {
        case .day:
            return formatter("M月d日 EEEE", calendar: calendar).string(from: interval.start)
        case .week:
            let last = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.end
            let sameMonth = calendar.component(.month, from: interval.start) == calendar.component(.month, from: last)
            let end = formatter(sameMonth ? "d日" : "M月d日", calendar: calendar).string(from: last)
            return formatter("M月d日", calendar: calendar).string(from: interval.start) + " – " + end
        case .month:
            return formatter("yyyy年M月", calendar: calendar).string(from: interval.start)
        case .year:
            return formatter("yyyy年", calendar: calendar).string(from: interval.start)
        case .all:
            return formatter("yyyy年M月d日", calendar: calendar).string(from: interval.start) + " 起"
        }
    }

    static func dayTitle(_ key: String, calendar: Calendar) -> String {
        guard let date = TypingStatsDayKey.date(key, calendar: calendar) else { return key }
        return formatter("yyyy年M月d日", calendar: calendar).string(from: date)
    }

    static func shortDay(_ key: String, calendar: Calendar) -> String {
        guard let date = TypingStatsDayKey.date(key, calendar: calendar) else { return key }
        return formatter("M月d日", calendar: calendar).string(from: date)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds >= 3600 { return String(format: "%.1f 小时", seconds / 3600) }
        if seconds >= 60 { return String(format: "%.0f 分钟", seconds / 60) }
        if seconds > 0 { return String(format: "%.0f 秒", seconds) }
        return "0 分钟"
    }

    /// 涨跌一律写成文字和箭头，不只靠颜色
    static func change(_ value: Double?) -> (text: String, icon: String) {
        guard let value, value.isFinite else { return ("上期无数据", "minus") }
        if abs(value) < 0.5 { return ("持平", "equal") }
        let rounded = abs(value) >= 10 ? String(format: "%.0f", abs(value)) : String(format: "%.1f", abs(value))
        return value > 0 ? ("增加 \(rounded)%", "arrow.up.right") : ("减少 \(rounded)%", "arrow.down.right")
    }
}

// MARK: - 核心指标

struct TypingStatsMetricGrid: View {
    let summary: TypingStatsPeriodSummary

    var body: some View {
        let current = summary.current
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                tile("字数", value: current.chars.formatted(), unit: "字", icon: "character.cursor.ibeam",
                     change: summary.charsChange)
                tile("打字时长", value: TypingStatsFormat.duration(current.activeSeconds), unit: "", icon: "clock",
                     change: summary.activeSecondsChange)
            }
            HStack(spacing: 10) {
                tile("平均速度", value: current.averageCharsPerMinute > 0 ? String(format: "%.0f", current.averageCharsPerMinute) : "--",
                     unit: current.averageCharsPerMinute > 0 ? "字/分" : "", icon: "speedometer",
                     change: summary.speedChange)
                tile("删除率", value: current.chars > 0 ? String(format: "%.1f", current.deletionRate * 100) : "--",
                     unit: current.chars > 0 ? "%" : "", icon: "delete.left",
                     change: summary.deletionRateChange)
            }
            if let hitRate = current.top1HitRate {
                HStack(spacing: 10) {
                    tile("首选命中率", value: String(format: "%.1f", hitRate * 100),
                         unit: "%", icon: "target",
                         change: summary.top1HitRateChange)
                    tile("快撤 / 改字", value: "\(current.quickUndoCount) / \(current.resplitCount)",
                         unit: "次", icon: "arrow.uturn.backward",
                         change: nil)
                }
            }
        }
    }

    private func tile(_ title: String, value: String, unit: String, icon: String, change: Double?) -> some View {
        let delta = TypingStatsFormat.change(change)
        return VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.stone))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color(Design.Palette.ink))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit).font(.caption).foregroundStyle(Color(Design.Palette.stone))
                }
            }
            Label(delta.text, systemImage: delta.icon)
                .font(.caption2)
                .foregroundStyle(Color(Design.Palette.stone))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.cardSmall, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint(summary.comparisonLabel)
    }
}

// MARK: - 趋势

struct TypingStatsTrendChart: View {
    let points: [TypingStatsTrendPoint]
    let period: TypingStatsPeriod
    @State private var selectedID: String?

    private var visible: [TypingStatsTrendPoint] { points.filter { !$0.isFuture } }
    private var average: Double {
        let used = visible
        guard !used.isEmpty else { return 0 }
        return Double(used.reduce(0) { $0 + $1.chars }) / Double(used.count)
    }

    /// 标签太多时只隔几个显示
    private var axisLabels: [String] {
        let step = max(1, Int(ceil(Double(points.count) / 7)))
        return points.enumerated().filter { $0.offset % step == 0 }.map(\.element.label)
    }

    var body: some View {
        let selected = points.first { $0.id == selectedID }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if let selected {
                    Text(selected.label).font(.subheadline.weight(.semibold))
                    Text("\(selected.chars.formatted()) 字").font(.subheadline.monospacedDigit())
                } else {
                    Text(period == .day ? "按小时" : (period == .week || period == .month ? "按天" : "按月"))
                        .font(.subheadline.weight(.semibold))
                    Text("平均 \(Int(average.rounded()).formatted()) 字").font(.subheadline.monospacedDigit())
                }
                Spacer()
                if selected != nil {
                    Button("取消选择") { selectedID = nil }.font(.caption).buttonStyle(.borderless)
                }
            }
            .foregroundStyle(Color(Design.Palette.ink))

            Chart {
                ForEach(points) { point in
                    BarMark(x: .value("时间", point.label), y: .value("字数", point.chars))
                        .foregroundStyle(Color(Design.Palette.accent).opacity(opacity(for: point)))
                        .cornerRadius(3)
                        .accessibilityLabel(point.label)
                        .accessibilityValue(point.isFuture ? "还没到" : "\(point.chars) 字")
                }
                if average > 0 {
                    RuleMark(y: .value("平均", average))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(Color(Design.Palette.stone))
                }
            }
            .chartXAxis {
                AxisMarks(values: axisLabels) { _ in
                    AxisValueLabel().font(.caption2)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine().foregroundStyle(Color(Design.Palette.hairline))
                    AxisValueLabel().font(.caption2)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    // 点按选中柱子；用点按而不是拖动，不影响整页上下滚动
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { value in
                            let origin = geometry[proxy.plotAreaFrame].origin
                            guard let label = proxy.value(atX: value.location.x - origin.x, as: String.self) else { return }
                            let tapped = points.first { $0.label == label }?.id
                            selectedID = tapped == selectedID ? nil : tapped
                        })
                }
            }
            .frame(height: 190)
            Text("虚线是平均值。点柱子看具体数字。")
                .font(.caption2)
                .foregroundStyle(Color(Design.Palette.stone))
        }
        .padding(.vertical, 4)
        .onChange(of: points.map(\.id)) { _ in selectedID = nil }
    }

    private func opacity(for point: TypingStatsTrendPoint) -> Double {
        if point.isFuture { return 0.15 }
        guard let selectedID else { return 1 }
        return point.id == selectedID ? 1 : 0.4
    }
}

// MARK: - 年度热力图

struct TypingStatsHeatmap: View {
    let analytics: TypingStatsAnalytics
    let year: Int
    @State private var selectedDay: String?

    private let cell: CGFloat = 11
    private let gap: CGFloat = 3

    var body: some View {
        let days = analytics.heatmapDays(year: year)
        let levels = TypingStatsAnalytics.heatLevels(for: days)
        let columns = Self.columns(for: days, calendar: analytics.calendar)
        let active = days.filter { $0.stat.chars > 0 }
        let records = analytics.records
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(year) 年 · \(active.count) 天有打字")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("连续 \(records.currentStreak) 天 · 最长 \(records.longestStreak) 天")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color(Design.Palette.stone))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(columns.indices, id: \.self) { column in
                        VStack(spacing: gap) {
                            ForEach(0..<7, id: \.self) { row in
                                square(columns[column][row], levels: levels)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(year) 年热力图：\(active.count) 天有打字，最多一天 \(active.map(\.stat.chars).max() ?? 0) 字。完整数字见明细表。")

            HStack(spacing: 6) {
                if let selectedDay, let row = days.first(where: { $0.day == selectedDay }) {
                    Text(TypingStatsFormat.shortDay(row.day, calendar: analytics.calendar) + "：\(row.stat.chars.formatted()) 字")
                        .font(.caption.weight(.semibold).monospacedDigit())
                } else {
                    Text("点方格查看当天字数").font(.caption).foregroundStyle(Color(Design.Palette.stone))
                }
                Spacer()
                Text("少").font(.caption2).foregroundStyle(Color(Design.Palette.stone))
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2).fill(Self.color(level: level)).frame(width: cell, height: cell)
                }
                Text("多").font(.caption2).foregroundStyle(Color(Design.Palette.stone))
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func square(_ row: TypingStatsDayRow?, levels: [String: Int]) -> some View {
        if let row {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Self.color(level: levels[row.day] ?? 0))
                .overlay(
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .stroke(Color(Design.Palette.ink), lineWidth: row.day == selectedDay ? 1.5 : 0)
                )
                .frame(width: cell, height: cell)
                .contentShape(Rectangle())
                .onTapGesture { selectedDay = row.day == selectedDay ? nil : row.day }
        } else {
            Color.clear.frame(width: cell, height: cell)
        }
    }

    static func color(level: Int) -> Color {
        let accent = Color(Design.Palette.accent)
        switch level {
        case 1: return accent.opacity(0.3)
        case 2: return accent.opacity(0.5)
        case 3: return accent.opacity(0.75)
        case 4: return accent
        default: return Color(.tertiarySystemFill)
        }
    }

    /// 每列一周，周一在最上面；1 月 1 日之前用空格补齐
    static func columns(for days: [TypingStatsDayRow], calendar: Calendar) -> [[TypingStatsDayRow?]] {
        guard let first = days.first else { return [] }
        let offset = (calendar.component(.weekday, from: first.date) + 5) % 7
        let cells: [TypingStatsDayRow?] = Array(repeating: nil, count: offset) + days.map { Optional($0) }
        return stride(from: 0, to: cells.count, by: 7).map { start in
            var week = Array(cells[start..<min(start + 7, cells.count)])
            week += Array(repeating: nil, count: 7 - week.count)
            return week
        }
    }
}

// MARK: - 时段与输入方案

struct TypingStatsHourlyChart: View {
    let counts: [Int]

    var body: some View {
        let peak = counts.indices.max { counts[$0] == counts[$1] ? $0 > $1 : counts[$0] < counts[$1] }
        let hasData = counts.contains { $0 > 0 }
        VStack(alignment: .leading, spacing: 8) {
            if let peak, hasData {
                Text(String(format: "高峰 %02d:00 – %02d:00", peak, (peak + 1) % 24))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            Chart {
                ForEach(0..<24, id: \.self) { hour in
                    BarMark(x: .value("时", String(format: "%02d", hour)), y: .value("字数", counts[hour]))
                        .foregroundStyle(Color(Design.Palette.accent).opacity(hour == peak && hasData ? 1 : 0.55))
                        .cornerRadius(2)
                        .accessibilityLabel(String(format: "%d 点", hour))
                        .accessibilityValue("\(counts[hour]) 字")
                }
            }
            .chartXAxis {
                AxisMarks(values: ["00", "06", "12", "18", "23"]) { _ in AxisValueLabel().font(.caption2) }
            }
            .chartYAxis(.hidden)
            .frame(height: 110)
        }
        .padding(.vertical, 4)
    }
}

struct TypingStatsSchemeList: View {
    let shares: [TypingStatsSchemeShare]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(shares.prefix(6)) { share in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(share.title).font(.subheadline)
                        Spacer()
                        Text("\(share.chars.formatted()) 字 · \(String(format: "%.0f", share.share * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color(Design.Palette.stone))
                    }
                    ProgressView(value: share.share)
                        .tint(Color(Design.Palette.accent))
                }
                .accessibilityElement(children: .combine)
            }
            if shares.contains(where: { $0.id == "other" }) {
                Text("「其他」包括 AI、语音等整段插入的文字，以及升级前没有记录输入方案的字数。")
                    .font(.caption2)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 个人记录与回顾

struct TypingStatsRecordsView: View {
    let records: TypingStatsRecords
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("单日最多", value: records.bestDay.map { TypingStatsFormat.shortDay($0, calendar: calendar) + " · \(records.bestDayChars.formatted()) 字" } ?? "--")
            row("最长连续", value: "\(records.longestStreak) 天")
            row("最快一分钟", value: records.fastestMinuteChars > 0 ? "\(records.fastestMinuteChars) 字" : "--")
            row("累计", value: "\(records.totalChars.formatted()) 字")
            if !records.milestones.isEmpty {
                LXFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(records.milestones, id: \.self) { milestone in
                        LXTag(text: Self.milestoneTitle(milestone), icon: "rosette",
                              tint: Color(Design.Palette.accent), filled: true)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func row(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Color(Design.Palette.stone))
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    static func milestoneTitle(_ value: Int) -> String {
        value >= 1_000_000 ? "累计 100 万字" : (value >= 100_000 ? "累计 10 万字" : "累计 1 万字")
    }
}

struct TypingMonthRecapCard: View {
    let recap: TypingMonthRecap
    let calendar: Calendar
    let onDismiss: () -> Void

    var body: some View {
        let delta = TypingStatsFormat.change(recap.change)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(TypingStatsFormat.formatter("M月", calendar: calendar).string(from: recap.monthStart) + "回顾",
                      systemImage: "calendar")
                    .font(.headline)
                Spacer()
                Button("关闭", action: onDismiss)
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .accessibilityLabel("关闭这张回顾")
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(recap.chars.formatted()).font(.title.weight(.bold).monospacedDigit())
                    Text("字 · \(recap.activeDays) 天有打字").font(.subheadline).foregroundStyle(Color(Design.Palette.stone))
                }
                Label("较前一个月 " + delta.text, systemImage: delta.icon)
                    .font(.caption)
                    .foregroundStyle(Color(Design.Palette.stone))
                if let day = recap.busiestDay {
                    Text("最活跃的一天：" + TypingStatsFormat.shortDay(day, calendar: calendar) + "，\(recap.busiestDayChars.formatted()) 字"
                         + (recap.isAllTimeBestDay ? "，创下个人纪录" : ""))
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if recap.longestStreak > 1 {
                    Text("这个月最长连续打字 \(recap.longestStreak) 天").font(.subheadline)
                }
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 明细表与导出

struct TypingStatsDailyTableView: View {
    let rows: [TypingStatsDayRow]
    let calendar: Calendar
    let title: String

    var body: some View {
        List {
            if rows.isEmpty {
                LXEmptyState(icon: "tablecells", title: "这段时间没有记录", message: "换一个时间范围看看。")
            }
            ForEach(rows.reversed()) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(TypingStatsFormat.dayTitle(row.day, calendar: calendar)).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(row.stat.chars.formatted()) 字").font(.subheadline.monospacedDigit())
                    }
                    Text("时长 \(TypingStatsFormat.duration(row.stat.activeSeconds)) · 删除 \(row.stat.deletes) 次 · 纠错 \(row.stat.corrections) 次 · 滑行 \(row.stat.glideWords) 词")
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.stone))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 导出的 CSV 每天一行，只有日期和计数；带 BOM，方便表格软件识别中文表头。
struct TypingStatsCSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(("\u{FEFF}" + text).utf8))
    }
}

// MARK: - AI 用量摘要

struct TypingStatsAIUsageSummary: View {
    let usage: AIUsageSnapshot
    let interval: DateInterval
    let calendar: Calendar

    var body: some View {
        let totals = usage.totals(in: interval, calendar: calendar)
        let tasks = usage.groups(.task, in: interval, calendar: calendar)
        let services = usage.groups(.service, in: interval, calendar: calendar)
        VStack(alignment: .leading, spacing: 10) {
            if totals.calls == 0 {
                Text("这段时间没有 AI 调用。")
                    .font(.subheadline)
                    .foregroundStyle(Color(Design.Palette.stone))
            } else {
                HStack(alignment: .top) {
                    metric("调用", "\(totals.calls.formatted()) 次")
                    metric("生成", "\(totals.outputChars.formatted()) 字")
                    metric("最常用", tasks.first?.title ?? "--")
                }
                ForEach(services.prefix(4)) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(group.title).font(.subheadline).lineLimit(1)
                            Spacer()
                            Text("\(group.totals.calls) 次").font(.caption.monospacedDigit())
                                .foregroundStyle(Color(Design.Palette.stone))
                        }
                        ProgressView(value: Double(group.totals.calls), total: Double(max(totals.calls, 1)))
                            .tint(Color(Design.Palette.accent))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            NavigationLink {
                AIUsageDashboardView()
            } label: {
                Label("用量、费用与余额", systemImage: "chart.pie")
            }
        }
        .padding(.vertical, 4)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(Color(Design.Palette.stone))
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
