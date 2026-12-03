import Charts
import SwiftUI

/// 年度回顾。分享图片只含年份和计数，不含正文、账号、头像或邮箱。
@MainActor
struct TypingYearRecapView: View {
    let analytics: TypingStatsAnalytics
    @State private var year: Int
    @State private var shareImage: Image?
    @State private var renderFailed = false

    init(analytics: TypingStatsAnalytics) {
        self.analytics = analytics
        _year = State(initialValue: analytics.availableYears.first ?? analytics.calendar.component(.year, from: Date()))
    }

    var body: some View {
        let recap = analytics.yearRecap(year)
        List {
            if analytics.availableYears.count > 1 {
                Section {
                    Picker("年份", selection: $year) {
                        ForEach(analytics.availableYears, id: \.self) { Text(String($0) + " 年").tag($0) }
                    }
                }
            }
            if let recap {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(String(recap.year)) 年，你用灵犀打了")
                            .font(.subheadline)
                            .foregroundStyle(Color(Design.Palette.stone))
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(recap.chars.formatted()).font(.largeTitle.weight(.bold).monospacedDigit())
                            Text("字").font(.title3)
                        }
                        Text("\(recap.activeDays) 天有打字 · 共 \(TypingStatsFormat.duration(recap.activeSeconds))")
                            .font(.subheadline)
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                }

                Section("每个月") {
                    Chart {
                        ForEach(0..<12, id: \.self) { index in
                            BarMark(x: .value("月份", "\(index + 1)月"), y: .value("字数", recap.monthlyChars[index]))
                                .foregroundStyle(Color(Design.Palette.accent).opacity(index + 1 == recap.busiestMonth ? 1 : 0.55))
                                .cornerRadius(3)
                                .accessibilityLabel("\(index + 1) 月")
                                .accessibilityValue("\(recap.monthlyChars[index]) 字")
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: ["1月", "4月", "7月", "10月", "12月"]) { _ in AxisValueLabel().font(.caption2) }
                    }
                    .frame(height: 170)
                    if let month = recap.busiestMonth {
                        Text("最忙的是 \(month) 月，\(recap.busiestMonthChars.formatted()) 字").font(.subheadline)
                    }
                }

                Section("纪录") {
                    row("最活跃的一天", recap.busiestDay.map {
                        TypingStatsFormat.shortDay($0, calendar: analytics.calendar) + " · \(recap.busiestDayChars.formatted()) 字"
                    } ?? "--")
                    row("最长连续", "\(recap.longestStreak) 天")
                    row("最快一分钟", recap.fastestMinuteChars > 0 ? "\(recap.fastestMinuteChars) 字" : "--")
                    row("打字高峰", recap.peakHour.map { String(format: "%02d:00 – %02d:00", $0, ($0 + 1) % 24) } ?? "--")
                    row("最常用的输入方案", recap.topScheme.map { $0.title + String(format: " · %.0f%%", $0.share * 100) } ?? "--")
                }

                Section {
                    if let shareImage {
                        ShareLink(item: shareImage, preview: SharePreview("灵犀 \(String(recap.year)) 年度回顾", image: shareImage)) {
                            Label("分享年度回顾图片", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Button {
                            if let rendered = renderShareImage(recap) {
                                shareImage = rendered
                                renderFailed = false
                            } else {
                                renderFailed = true
                            }
                        } label: {
                            Label("生成分享图片", systemImage: "photo")
                        }
                    }
                    if renderFailed {
                        Label("图片生成失败，请重试。", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.error))
                    }
                } footer: {
                    Text(coverageText(recap) + "图片在本机生成，只含年份和计数；只有点「分享」后才会交给你选择的 App。")
                }
            } else {
                Section {
                    LXEmptyState(icon: "sparkles.rectangle.stack", title: "这一年还没有统计",
                                 message: "用灵犀键盘打字后，这里会生成年度回顾。")
                }
            }
        }
        .navigationTitle("年度回顾")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: year) {
            renderFailed = false
            shareImage = analytics.yearRecap(year).flatMap { renderShareImage($0) }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Color(Design.Palette.stone))
            Spacer()
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private func coverageText(_ recap: TypingYearRecap) -> String {
        guard let first = recap.firstDay, let last = recap.lastDay else { return "" }
        let range = TypingStatsFormat.shortDay(first, calendar: analytics.calendar) + " – "
            + TypingStatsFormat.shortDay(last, calendar: analytics.calendar)
        let source = AppGroup.isAvailable ? "" : "App 和键盘不互通，数据截至最近一次带回。"
        return "统计覆盖 " + range + "。" + source
    }

    @MainActor
    private func renderShareImage(_ recap: TypingYearRecap) -> Image? {
        let renderer = ImageRenderer(content: TypingYearShareCard(recap: recap, calendar: analytics.calendar)
            .environment(\.colorScheme, .light))
        renderer.scale = 3
        guard let image = renderer.uiImage else { return nil }
        return Image(uiImage: image)
    }
}

/// 分享卡片：固定尺寸、浅色，不依赖系统字号，保证导出的图片排版一致。
private struct TypingYearShareCard: View {
    let recap: TypingYearRecap
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("灵犀输入法 · \(String(recap.year)) 年度回顾")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Color(hex: "#4B5563"))
            VStack(alignment: .leading, spacing: 4) {
                Text(recap.chars.formatted())
                    .font(.system(size: 52, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(Color(hex: "#111214"))
                Text("个字 · \(recap.activeDays) 天有打字")
                    .font(.system(size: 17))
                    .foregroundColor(Color(hex: "#111214"))
            }
            VStack(alignment: .leading, spacing: 10) {
                if let month = recap.busiestMonth {
                    line("最忙的月份", "\(month) 月")
                }
                line("最长连续", "\(recap.longestStreak) 天")
                if recap.fastestMinuteChars > 0 {
                    line("最快一分钟", "\(recap.fastestMinuteChars) 字")
                }
                if let hour = recap.peakHour {
                    line("打字高峰", String(format: "%02d 点", hour))
                }
            }
            Spacer(minLength: 0)
            Text("只统计字数和时长，不记录任何输入内容")
                .font(.system(size: 12))
                .foregroundColor(Color(hex: "#6B7280"))
        }
        .padding(28)
        .frame(width: 360, height: 460, alignment: .topLeading)
        .background(Color(hex: "#FFFFFF"))
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundColor(Color(hex: "#6B7280"))
            Spacer()
            Text(value).foregroundColor(Color(hex: "#111214")).monospacedDigit()
        }
        .font(.system(size: 16))
    }
}

private extension Color {
    init(hex: String) {
        self.init(UIColor(hex: hex))
    }
}
