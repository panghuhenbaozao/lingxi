import SwiftUI

// MARK: - 打字统计
///
/// 数据只由键盘记录。共享目录可用时 App 直接读；隔离沙盒下只来自键盘「带回 App」的回执。
/// 结构：回顾卡片 → 时间范围与数据新鲜度 → 核心指标 → 趋势 → 年度热力图 → 时段 → 输入方案
/// → AI → 个人记录 → 本周小结 → 习惯与校准（原有内容） → 数据管理。
struct TypingStatsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var toast: String?
    @State private var touchProfile: TouchCalibrationProfile = TouchCalibrationProfile()
    @State private var confirmResetCalibration = false
    @State private var digest: WeeklyEvolutionDigest?
    @State private var domainAnalysis: LexiconDomainAffinity?

    @State private var period: TypingStatsPeriod = .week
    @State private var anchor = Date()
    @State private var analytics = TypingStatsAnalytics(snapshot: TypingStatsSnapshot())
    @State private var dismissedRecapKey = UserDefaults.standard.string(forKey: TypingStatsView.recapDefaultsKey)
    @State private var csvDocument: TypingStatsCSVDocument?
    @State private var showExporter = false
    @State private var confirmClear = false
    @State private var clearBeforeDay = Calendar.current.startOfDay(for: Date())
    @State private var confirmClearBefore = false
    @State private var showDataImportSheet = false

    private static let recapDefaultsKey = "lingxi.stats.dismissedMonthRecap"

    private var hasAnyData: Bool { !analytics.dailyRows.isEmpty }
    private var periodSummary: TypingStatsPeriodSummary { analytics.summary(period: period, anchor: anchor) }
    private var clearBeforeImpact: (days: Int, chars: Int) {
        analytics.clearPreview(before: analytics.calendar.startOfDay(for: clearBeforeDay))
    }

    var body: some View {
        Form {
            if let recap = analytics.previousMonthRecap(), recap.monthKey != dismissedRecapKey {
                Section {
                    TypingMonthRecapCard(recap: recap, calendar: analytics.calendar) {
                        dismissedRecapKey = recap.monthKey
                        UserDefaults.standard.set(recap.monthKey, forKey: Self.recapDefaultsKey)
                    }
                }
            }
            rangeSection
            if !appState.settings.typingStatsEnabled {
                Section {
                    LXToggleRow("记录每日打字量", subtitle: "关闭期间键盘不记录任何统计；已有数据仍可浏览",
                                isOn: $appState.settings.typingStatsEnabled)
                } footer: {
                    Text("只记录字数、时长、时段等数字，不记录输入内容；密码框和无痕模式下不记录。")
                }
            }
            if hasAnyData {
                dashboardSections
            } else {
                emptySection
            }
            habitAndTuningSection
            confusionMatrixSection
            touchCalibrationHeatmapSection
            lexiconDomainSection
            dataSection
        }
        .navigationTitle("打字统计")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($toast)
        .sheet(isPresented: $showDataImportSheet, onDismiss: { reloadStatistics() }) {
            KeyboardDataImportView()
                .environmentObject(appState)
        }
        .onAppear {
            appState.refreshAll()
            reloadStatistics()
            reloadDerivedStats()
        }
        .onChange(of: appState.typingStatsSummary) { _ in reloadStatistics() }
        .onChange(of: appState.keyboardDataImport) { _ in reloadStatistics() }
        .onChange(of: period) { _ in anchor = Date() }
        .fileExporter(isPresented: $showExporter, document: csvDocument, contentType: .commaSeparatedText,
                      defaultFilename: "lingxi-typing-stats") { result in
            switch result {
            case .success: toast = "已导出统计表格"
            case .failure(let error):
                let ns = error as NSError
                if ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.userCancelled.rawValue { return }
                toast = "导出没有完成"
            }
        }
        .confirmationDialog("清除打字统计？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("只清除字数统计", role: .destructive) { clearStatistics(alsoHabits: false) }
            Button("同时清除习惯画像和按键校准", role: .destructive) { clearStatistics(alsoHabits: true) }
        } message: {
            Text("清除后无法恢复。App 和键盘不互通时，清除时刻会随下一次配置交接带给键盘，键盘里的旧统计也会删除。")
        }
        .confirmationDialog("清除这一天之前的统计？", isPresented: $confirmClearBefore, titleVisibility: .visible) {
            Button("清除 " + TypingStatsFormat.formatter("M月d日", calendar: analytics.calendar).string(from: clearBeforeDay) + " 之前的统计",
                   role: .destructive) {
                if appState.clearTypingStatistics(before: analytics.calendar.startOfDay(for: clearBeforeDay)) {
                    reloadStatistics()
                    toast = "已清除所选日期之前的统计"
                } else {
                    toast = "没有清除，请检查可用空间后重试"
                }
            }
        } message: {
            Text("将永久清除 \(clearBeforeImpact.days) 天共 \(clearBeforeImpact.chars) 字的统计记录；所选日期当天及之后的数据保留，此操作无法撤销。")
        }
        .confirmationDialog("重置按键校准？", isPresented: $confirmResetCalibration, titleVisibility: .visible) {
            Button("重置", role: .destructive) {
                TouchOffsetCalibrator.shared.reset()
                touchProfile = TouchOffsetCalibrator.shared.currentProfile()
                toast = "已重置按键校准"
            }
        } message: {
            Text("键盘会重新学习你的按键落点，前几天的防误触效果会暂时回到默认。")
        }
    }

    // MARK: - 时间范围与数据新鲜度

    private var rangeSection: some View {
        let interval = analytics.interval(period: period, anchor: anchor)
        let previous = analytics.shiftedAnchor(period: period, anchor: anchor, offset: -1)
        let next = analytics.shiftedAnchor(period: period, anchor: anchor, offset: 1)
        return Section {
            Picker("统计范围", selection: $period) {
                ForEach(TypingStatsPeriod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                if period != .all {
                    Button { if let previous { anchor = previous } } label: {
                        Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(previous == nil)
                    .accessibilityLabel("上一个" + period.title)
                }
                Spacer()
                Text(TypingStatsFormat.rangeTitle(period: period, interval: interval, calendar: analytics.calendar))
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                Spacer()
                if period != .all {
                    Button { if let next { anchor = next } } label: {
                        Image(systemName: "chevron.right").frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(next == nil)
                    .accessibilityLabel("下一个" + period.title)
                }
            }
            .buttonStyle(.borderless)
            if !AppGroup.isAvailable { freshnessRow }
        } footer: {
            if period == .all {
                Text("保留最近 3 年的数据。")
            }
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    /// 隔离沙盒下 App 看不到键盘的实时统计，必须写明数据截至何时、怎样更新
    private var freshnessRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let at = appState.keyboardDataImport.keyboardDataAt {
                Label("键盘数据更新于 " + Self.relativeFormatter.localizedString(for: at, relativeTo: Date()),
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline)
            } else {
                Label("还没有从键盘带回过统计", systemImage: "exclamationmark.circle")
                    .font(.subheadline)
            }
            Text("App 和键盘的数据不互通。在键盘的快捷设置里点「今天 … 字」那一行即可带回；需要允许完全访问。")
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.stone))
                .fixedSize(horizontal: false, vertical: true)
            if let suggestion = appState.keyboardServiceSuggestion {
                VStack(alignment: .leading, spacing: 8) {
                    Label("键盘正在使用「\(suggestion.serviceName)」", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                    Text("App 当前使用的是「\(appState.aiConfig.activeServiceName)」。可以一键对齐，也可以各用各的。")
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("App 也切换过去") {
                            appState.acceptKeyboardServiceSuggestion(suggestion)
                            toast = "已切换到「\(suggestion.serviceName)」"
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: true))
                        Button("保持不变") {
                            appState.keyboardServiceSuggestion = nil
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                    }
                }
                .padding(12)
                .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.cardSmall, style: .continuous))
            }
            HStack(spacing: 12) {
                PasteButton(payloadType: String.self) { values in
                    guard let text = values.first else { return }
                    let result = appState.importKeyboardText(text)
                    toast = result.message
                    reloadStatistics()
                }
                .accessibilityLabel("粘贴键盘数据")
                Button("查看带回步骤") {
                    showDataImportSheet = true
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    private var emptySection: some View {
        Section {
            if AppGroup.isAvailable {
                LXEmptyState(icon: "chart.bar", title: "还没有统计",
                             message: "用灵犀键盘打字后，字数、时长和时段会记录在这里。只记录数字，不记录内容。")
            } else {
                LXEmptyState(icon: "arrow.down.doc", title: "等待键盘带回数据",
                             message: "个人签名下 App 读不到键盘的统计。打开键盘快捷设置，点最上面「今天 … 字」那一行，再回到这里。")
            }
        }
    }

    // MARK: - 统计内容

    @ViewBuilder
    private var dashboardSections: some View {
        let summary = periodSummary
        let interval = summary.interval
        Section {
            TypingStatsMetricGrid(summary: summary)
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        } header: {
            Text("核心指标")
        } footer: {
            Text(summary.current.rankedCommits > 0
                 ? summary.comparisonLabel + "。删除率是删除次数除以字数；首选命中率仅统计候选位次，不保存输入文字。"
                 : summary.comparisonLabel + "。删除率是删除次数除以字数。")
        }

        Section {
            TypingStatsTrendChart(points: analytics.trend(period: period, anchor: anchor), period: period)
            NavigationLink {
                TypingStatsDailyTableView(rows: analytics.rows(period: period, anchor: anchor),
                                          calendar: analytics.calendar, title: "每日明细")
            } label: {
                Label("查看每日明细", systemImage: "tablecells")
            }
        } header: {
            Text("趋势")
        }

        Section {
            // 「全部」时显示今年，其余显示所选时间段所在的年份
            TypingStatsHeatmap(analytics: analytics,
                               year: analytics.calendar.component(.year, from: period == .all ? Date() : interval.start))
        } header: {
            Text("年度热力图")
        }

        let hourly = analytics.hourly(period: period, anchor: anchor)
        if hourly.contains(where: { $0 > 0 }) {
            Section {
                TypingStatsHourlyChart(counts: hourly)
            } header: {
                Text("一天中的打字时段")
            }
        }

        let schemes = analytics.schemes(period: period, anchor: anchor)
        if !schemes.isEmpty {
            Section {
                TypingStatsSchemeList(shares: schemes)
            } header: {
                Text("输入方案")
            }
        }

        Section {
            TypingStatsAIUsageSummary(usage: appState.aiUsage, interval: interval, calendar: analytics.calendar)
        } header: {
            Text("AI")
        } footer: {
            if !AppGroup.isAvailable {
                Text("键盘里的 AI 用量截至最近一次带回。")
            }
        }

        Section {
            TypingStatsRecordsView(records: analytics.records, calendar: analytics.calendar)
            if !analytics.availableYears.isEmpty {
                NavigationLink {
                    TypingYearRecapView(analytics: analytics)
                } label: {
                    Label("年度回顾", systemImage: "sparkles.rectangle.stack")
                }
            }
        } header: {
            Text("个人记录")
        }

        if let digest {
            Section {
                weeklyDigest(digest)
            } header: {
                Text("本周小结")
            }
        }
    }

    private func weeklyDigest(_ digest: WeeklyEvolutionDigest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(digest.headline)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(Design.Palette.ink))
                .fixedSize(horizontal: false, vertical: true)
            if digest.estimatedMinutesSavedByAI > 0 {
                LXTag(text: "AI 省时约 \(digest.estimatedMinutesSavedByAI) 分钟", icon: "sparkles",
                      tint: Color(Design.Palette.accent), filled: true)
            }
            if !digest.advice.isEmpty {
                Label(digest.advice, systemImage: "lightbulb")
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.charcoal))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !digest.topLearnedWords.isEmpty {
                Text("最近学会的常用词")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.stone))
                LXFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(digest.topLearnedWords, id: \.self) { word in
                        LXTag(text: word, tint: Color(Design.Palette.accent), filled: true)
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - 4. 习惯标签与调优建议

    @ViewBuilder
    private var habitAndTuningSection: some View {
        let profile = appState.habitProfile
        let recs = profile.tuningRecommendations
        if !profile.habitTags.isEmpty || !recs.isEmpty {
            Section {
                if !profile.habitTags.isEmpty {
                    LXFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(profile.habitTags, id: \.self) { tag in
                            LXTag(text: tag)
                        }
                    }
                    .padding(.vertical, 6)
                }
                ForEach(recs) { rec in
                    HStack(alignment: .center, spacing: 12) {
                        LXIconTile(icon: "wand.and.stars")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(Design.Palette.ink))
                            Text(rec.reason)
                                .font(.caption)
                                .foregroundStyle(Color(Design.Palette.stone))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        Button("开启") {
                            appState.applyTuningRecommendation(rec)
                            toast = "已开启「\(rec.title)」"
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: true))
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("你的打字习惯")
            } footer: {
                if !recs.isEmpty {
                    Text("根据你的打字节奏和纠错情况自动给出，开启后可在「设置」里随时关闭。")
                }
            }
        }
    }

    // MARK: - 5. 易混音统计（可直接开启对应模糊音）

    private struct ConfusionPair: Identifiable {
        let key: String
        let pair: String
        let kind: String
        let fuzzyKeyPath: WritableKeyPath<FuzzyPinyinOptions, Bool>
        var id: String { key }
    }

    private let confusionPairs: [ConfusionPair] = [
        ConfusionPair(key: "zh_z", pair: "zh ↔ z", kind: "平翘舌", fuzzyKeyPath: \.zhZ),
        ConfusionPair(key: "ch_c", pair: "ch ↔ c", kind: "平翘舌", fuzzyKeyPath: \.chC),
        ConfusionPair(key: "sh_s", pair: "sh ↔ s", kind: "平翘舌", fuzzyKeyPath: \.shS),
        ConfusionPair(key: "n_l", pair: "n ↔ l", kind: "鼻边音", fuzzyKeyPath: \.nl),
        ConfusionPair(key: "an_ang", pair: "an ↔ ang", kind: "前后鼻音", fuzzyKeyPath: \.anAng),
        ConfusionPair(key: "en_eng", pair: "en ↔ eng", kind: "前后鼻音", fuzzyKeyPath: \.enEng),
        ConfusionPair(key: "in_ing", pair: "in ↔ ing", kind: "前后鼻音", fuzzyKeyPath: \.inIng),
    ]

    private var confusionMatrixSection: some View {
        let matrix = appState.habitProfile.confusionMatrix
        let maxCount = max(confusionPairs.map { matrix[$0.key] ?? 0 }.max() ?? 0, 1)
        let anyData = confusionPairs.contains { (matrix[$0.key] ?? 0) > 0 }

        return Section {
            if !anyData {
                LXEmptyState(
                    icon: "checkmark.seal",
                    title: "暂时没发现易混音",
                    message: "如果你常把 zh 打成 z、in 打成 ing，这里会统计出来并建议开启对应模糊音。"
                )
            } else {
                ForEach(confusionPairs) { item in
                    let count = matrix[item.key] ?? 0
                    let enabled = appState.settings.fuzzy[keyPath: item.fuzzyKeyPath]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(item.pair)
                                .font(.system(.subheadline, design: .monospaced).weight(.medium))
                                .foregroundStyle(Color(Design.Palette.ink))
                            Text(item.kind)
                                .font(.caption)
                                .foregroundStyle(Color(Design.Palette.stone))
                            Spacer(minLength: 6)
                            Text("\(count) 次")
                                .font(.caption.monospacedDigit().weight(count >= 2 ? .semibold : .regular))
                                .foregroundStyle(count >= 2 ? Color(Design.Palette.ink) : Color(Design.Palette.stone))
                            if enabled {
                                LXTag(text: "已开模糊音", icon: "checkmark", tint: Color(Design.Palette.success), filled: true)
                            } else if count >= 2 {
                                Button("开启模糊音") {
                                    appState.settings.fuzzy[keyPath: item.fuzzyKeyPath] = true
                                    toast = "已开启 \(item.pair) 模糊音"
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: true))
                            }
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color(Design.Palette.surface))
                                Capsule()
                                    .fill(count >= 2 ? Color(Design.Palette.accent) : Color(Design.Palette.hairline))
                                    .frame(width: count > 0 ? max(6, geo.size.width * CGFloat(count) / CGFloat(maxCount)) : 0)
                            }
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Text("易混音纠错")
        } footer: {
            if anyData {
                Text("统计的是键盘帮你自动纠正的次数。同一组超过 2 次，建议开启对应模糊音。")
            }
        }
    }

    // MARK: - 6. 26 键触控热力图

    private var touchCalibrationHeatmapSection: some View {
        let rows: [[String]] = [
            ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
            ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
            ["z", "x", "c", "v", "b", "n", "m"]
        ]
        let totalSamples = touchProfile.perKey.values.reduce(0) { $0 + $1.count }
        let calibratedKeys = touchProfile.perKey.values.filter { $0.count >= 5 }.count

        return Section {
            LXToggleRow(
                "按我的手型校准按键",
                subtitle: "根据你习惯按偏的方向，自动微调每个键的判定范围",
                isOn: Binding(
                    get: { touchProfile.calibrationApplied },
                    set: { enabled in
                        TouchOffsetCalibrator.shared.setApplied(enabled)
                        touchProfile = TouchOffsetCalibrator.shared.currentProfile()
                        toast = enabled ? "已开启按键校准" : "已暂停按键校准"
                    }
                )
            )

            VStack(spacing: 6) {
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(row, id: \.self) { key in
                            heatKey(key)
                        }
                    }
                }
            }
            .padding(.vertical, 6)
            .opacity(touchProfile.calibrationApplied ? 1 : 0.5)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("已校准 \(calibratedKeys) 个按键，共采样 \(totalSamples) 次")

            HStack(spacing: 12) {
                legendItem(color: Color(Design.Palette.surface), text: "未采样")
                legendItem(color: Color(Design.Palette.accentSoft), text: "学习中")
                legendItem(color: Color(Design.Palette.accent), text: "已校准")
                Spacer(minLength: 0)
                Text("箭头 = 习惯按偏的方向")
                    .font(.caption2)
                    .foregroundStyle(Color(Design.Palette.stone))
            }

            HStack {
                Text("\(calibratedKeys)/26 键已校准 · 采样 \(totalSamples.formatted()) 次")
                    .font(.caption)
                    .foregroundStyle(Color(Design.Palette.stone))
                Spacer()
                if totalSamples > 0 {
                    Button("重置") {
                        confirmResetCalibration = true
                    }
                    .font(.caption.bold())
                    .foregroundStyle(Color(Design.Palette.error))
                    .buttonStyle(.plain)
                    .frame(minHeight: 32)
                }
            }
        } header: {
            Text("按键落点校准")
        } footer: {
            Text("日常打字时静默学习，每个键按满 5 次后开始校准，越用越不容易按错。只记录偏移方向，不记录按了什么。")
        }
    }

    private func heatKey(_ key: String) -> some View {
        let stat = touchProfile.perKey[key]
        let count = stat?.count ?? 0
        let dx = stat?.avgDX ?? 0
        let dy = stat?.avgDY ?? 0
        let drift = hypot(dx, dy)
        let intensity = min(1.0, drift / 8.0)
        let calibrated = count >= 5
        let arrow: String = {
            guard count >= 3, drift >= 1.5 else { return " " }
            if abs(dx) >= abs(dy) { return dx > 0 ? "→" : "←" }
            return dy > 0 ? "↓" : "↑"
        }()
        return VStack(spacing: 1) {
            Text(key.uppercased())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(calibrated ? Color.white : Color(Design.Palette.ink))
            Text(arrow)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(calibrated ? Color.white.opacity(0.9) : Color(Design.Palette.stone))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(
            calibrated
                ? Color(Design.Palette.accent).opacity(0.55 + 0.45 * intensity)
                : (count > 0 ? Color(Design.Palette.accentSoft) : Color(Design.Palette.surface)),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    private func legendItem(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(color)
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(Color(Design.Palette.hairline), lineWidth: 0.5))
                .frame(width: 12, height: 12)
            Text(text)
                .font(.caption2)
                .foregroundStyle(Color(Design.Palette.stone))
        }
    }

    // MARK: - 7. 词库领域分布

    @ViewBuilder
    private var lexiconDomainSection: some View {
        let analysis = domainAnalysis ?? LexiconDomainAffinity()
        let domains = ["科技与研发", "商务与职场", "日常与社交", "学术与创作"]
        let scores = domains.map { analysis.domainScores[$0] ?? 0 }
        let maxScore = max(scores.max() ?? 0, 1)
        if scores.contains(where: { $0 > 0 }) {
            Section {
                ForEach(Array(domains.enumerated()), id: \.offset) { idx, dom in
                    let score = scores[idx]
                    let isPrimary = dom == analysis.primaryDomain
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(dom)
                                .font(.subheadline.weight(isPrimary ? .semibold : .regular))
                                .foregroundStyle(Color(Design.Palette.ink))
                            if isPrimary {
                                LXTag(text: "最常用", tint: Color(Design.Palette.accent), filled: true)
                            }
                            Spacer()
                            Text("\(score) 个词")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Color(Design.Palette.stone))
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color(Design.Palette.surface))
                                Capsule()
                                    .fill(Color(Design.Palette.accent).opacity(isPrimary ? 1 : 0.5))
                                    .frame(width: score > 0 ? max(6, geo.size.width * CGFloat(score) / CGFloat(maxScore)) : 0)
                            }
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("词库领域")
            } footer: {
                Text("根据键盘学会的 \(appState.userWords.count) 个词自动归类，AI 生成内容时会参考你的常用领域。")
            }
        }
    }

    // MARK: - 8. 数据管理

    private var dataSection: some View {
        Section {
            if appState.settings.typingStatsEnabled {
                LXToggleRow("记录每日打字量", subtitle: "只记录数字，不记录输入内容",
                            isOn: $appState.settings.typingStatsEnabled)
            }
            Button {
                csvDocument = TypingStatsCSVDocument(text: analytics.csv())
                showExporter = true
            } label: {
                Label("导出 CSV 表格", systemImage: "square.and.arrow.up")
            }
            .disabled(!hasAnyData)
            DatePicker("清除这一天之前", selection: $clearBeforeDay,
                       in: ...Date(), displayedComponents: .date)
            Button(role: .destructive) { confirmClearBefore = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("清除所选日期之前的统计")
                    if hasAnyData {
                        Text(clearBeforeImpact.days > 0
                             ? "将清除 \(clearBeforeImpact.days) 天共 \(clearBeforeImpact.chars) 字"
                             : "所选日期之前暂无统计记录")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                    }
                }
            }
            .disabled(!hasAnyData || clearBeforeImpact.days == 0)
            Button(role: .destructive) { confirmClear = true } label: {
                Text("清除全部打字统计")
            }
            NavigationLink {
                CloudAccountView()
            } label: {
                LXNavRow(icon: "lock.icloud", title: "在多台设备间同步",
                         subtitle: "统计离线可用；登录后可端到端加密同步")
            }
        } header: {
            Text("数据与隐私")
        } footer: {
            Text("表格每天一行，只有日期和计数。所有统计只在本机记录字数、时长、时段和按键偏移等数字，不记录任何输入内容。")
        }
    }

    private func clearStatistics(alsoHabits: Bool) {
        guard appState.clearTypingStatistics() else {
            toast = "没有清除，请检查可用空间后重试"
            return
        }
        if alsoHabits {
            TypingHabitTracker.shared.clearAllLocalHabits()
            TouchOffsetCalibrator.shared.reset()
        }
        appState.refreshAll()
        reloadStatistics()
        reloadDerivedStats()
        toast = alsoHabits ? "已清除统计、习惯画像和按键校准" : "已清除打字统计"
    }

    private func reloadStatistics() {
        analytics = TypingStatsAnalytics(snapshot: TypingStatsStore.shared.snapshot())
        if anchor > Date() { anchor = Date() }
    }

    /// 周报和词库领域需要读盘和遍历词库：只在进入页面、清除数据后计算
    private func reloadDerivedStats() {
        touchProfile = TouchOffsetCalibrator.shared.currentProfile()
        digest = AIAutoInsightService.buildWeeklyEvolutionDigest(
            profile: appState.habitProfile,
            stats: appState.typingStatsSummary,
            userWords: appState.userWords,
            ledger: appState.aiUsageLedger
        )
        domainAnalysis = TypingHabitTracker.analyzeLexiconDomains(words: appState.userWords.map(\.word))
    }
}
