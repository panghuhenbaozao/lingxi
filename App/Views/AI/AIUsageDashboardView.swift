import Charts
import SwiftUI

/// AI 用量、参考费用、预算与余额。数字来自 400 天按天汇总，明细裁剪后总数仍然完整。
struct AIUsageDashboardView: View {
    private enum Range: String, CaseIterable, Identifiable {
        case today, week, month, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .today: return "今天"
            case .week: return "近 7 天"
            case .month: return "本月"
            case .all: return "全部"
            }
        }
    }

    @EnvironmentObject private var appState: AppState
    @ObservedObject private var balances = AIServiceBalanceStore.shared
    @State private var range: Range = .month
    @State private var grouping: AIUsageSnapshot.Grouping = .service
    @State private var confirmClear = false
    @State private var feedback: String?
    @State private var showDataImport = false

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    private var calendar: Calendar { TypingStatsDayKey.calendar(.current) }

    private var interval: DateInterval {
        let now = Date()
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        switch range {
        case .today:
            return DateInterval(start: today, end: tomorrow)
        case .week:
            return DateInterval(start: calendar.date(byAdding: .day, value: -6, to: today) ?? today, end: tomorrow)
        case .month:
            return calendar.dateInterval(of: .month, for: now) ?? DateInterval(start: today, end: tomorrow)
        case .all:
            let oldest = calendar.date(byAdding: .day, value: -(AIUsageSnapshot.retainedDays - 1), to: today) ?? today
            return DateInterval(start: oldest, end: tomorrow)
        }
    }

    var body: some View {
        let usage = appState.aiUsage
        let totals = usage.totals(in: interval, calendar: calendar)
        let groups = usage.groups(grouping, in: interval, calendar: calendar)
        List {
            Section {
                Picker("时间范围", selection: $range) {
                    ForEach(Range.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if !AppGroup.isAvailable {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(keyboardFreshness, systemImage: "keyboard")
                            .font(.footnote)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 12) {
                            PasteButton(payloadType: String.self) { values in
                                guard let text = values.first else { return }
                                let res = appState.importKeyboardText(text)
                                feedback = res.message
                            }
                            .accessibilityLabel("粘贴键盘用量回执")
                            Button("带回键盘数据") {
                                showDataImport = true
                            }
                            .font(.footnote.weight(.medium))
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                if totals.calls == 0 {
                    LXEmptyState(icon: "chart.pie", title: "这段时间没有 AI 调用", message: "使用 AI 写作、翻译或对话后，这里会显示次数和参考费用。")
                } else {
                    totalsGrid(totals)
                }
            } header: {
                Text("概览")
            } footer: {
                Text("参考费用按公开单价估算，以服务商账单为准；本地模型计 ¥0。" +
                     (totals.estimatedTokenCalls > 0 ? "其中 \(totals.estimatedTokenCalls) 次接口没有返回 Token，按字数估算。" : ""))
            }

            if totals.calls > 0 {
                Section {
                    dailyChart(usage)
                } header: {
                    Text("每天调用次数")
                }

                Section {
                    Picker("分组", selection: $grouping) {
                        ForEach(AIUsageSnapshot.Grouping.allCases) { Text("按" + $0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    ForEach(groups.prefix(12)) { group in
                        groupRow(group, total: totals)
                    }
                    if groups.count > 12 {
                        Text("另有 \(groups.count - 12) 项调用较少，没有列出").font(.caption).foregroundStyle(Color(Design.Palette.stone))
                    }
                } header: {
                    Text("分布")
                }
            }

            budgetSection(usage)
            balanceSection

            Section {
                Button("清空用量记录", role: .destructive) { confirmClear = true }
                    .disabled(usage.entries.isEmpty && usage.daily.isEmpty)
            } footer: {
                Text("只清空调用次数、Token 和费用估算，不影响生成历史和 AI 服务。")
            }
        }
        .navigationTitle("用量、费用与余额")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($feedback)
        .sheet(isPresented: $showDataImport) {
            KeyboardDataImportView()
                .environmentObject(appState)
        }
        .onAppear {
            appState.reloadAIUsage()
            balances.refreshAll(appState.aiConfig)
        }
        .refreshable {
            appState.reloadAIUsage()
            await balances.refreshAllAndWait(appState.aiConfig, force: true)
        }
        .confirmationDialog("清空 AI 用量记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                appState.clearAIUsageLedger()
                feedback = "已清空 AI 用量记录"
            }
        } message: {
            Text("清除后无法恢复。App 和键盘不互通时，清除时刻会随下一次配置交接带给键盘。")
        }
    }

    private var keyboardFreshness: String {
        guard let at = appState.keyboardDataImport.keyboardDataAt else {
            return "键盘里的用量还没有带回。在键盘快捷设置里点「今天 … 字」那一行即可带回。"
        }
        return "键盘里的用量截至 " + Self.relativeFormatter.localizedString(for: at, relativeTo: Date()) + "带回的数据。"
    }

    private func totalsGrid(_ totals: AIUsageTotals) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                tile("调用", "\(totals.calls.formatted()) 次")
                tile("Token", Self.compact(totals.tokens))
            }
            HStack(spacing: 10) {
                tile("生成", "\(totals.outputChars.formatted()) 字")
                tile("参考费用", AICostEstimator.formatCNY(totals.costUSD))
            }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Color(Design.Palette.stone))
            Text(value).font(.title3.weight(.bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.cardSmall, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private struct DayCalls: Identifiable {
        let id: String
        let label: String
        let calls: Int
    }

    private func dailyChart(_ usage: AIUsageSnapshot) -> some View {
        let formatter = TypingStatsFormat.formatter("M/d", calendar: calendar)
        var points: [DayCalls] = []
        // 「全部」只画最近 31 天，避免几百根柱子挤在一起；总数仍在上方概览里
        let recentStart = calendar.date(byAdding: .day, value: -30, to: calendar.startOfDay(for: Date())) ?? interval.start
        var cursor = range == .all ? max(interval.start, recentStart) : interval.start
        while cursor < interval.end && points.count < 31 {
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            points.append(DayCalls(id: TypingStatsDayKey.string(cursor, calendar: calendar), label: formatter.string(from: cursor),
                                   calls: usage.totals(in: DateInterval(start: cursor, end: next), calendar: calendar).calls))
            cursor = next
        }
        let step = max(1, Int(ceil(Double(points.count) / 6)))
        let labels = points.enumerated().filter { $0.offset % step == 0 }.map(\.element.label)
        return Chart {
            ForEach(points) { point in
                BarMark(x: .value("日期", point.label), y: .value("次数", point.calls))
                    .foregroundStyle(Color(Design.Palette.accent))
                    .cornerRadius(3)
                    .accessibilityLabel(point.label)
                    .accessibilityValue("\(point.calls) 次")
            }
        }
        .chartXAxis { AxisMarks(values: labels) { _ in AxisValueLabel().font(.caption2) } }
        .frame(height: 150)
        .padding(.vertical, 4)
    }

    private func groupRow(_ group: AIUsageSnapshot.UsageGroup, total: AIUsageTotals) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(group.title).font(.subheadline).lineLimit(1)
                Spacer()
                Text("\(group.totals.calls) 次 · \(AICostEstimator.formatCNY(group.totals.costUSD))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color(Design.Palette.stone))
            }
            ProgressView(value: Double(group.totals.calls), total: Double(max(total.calls, 1)))
                .tint(Color(Design.Palette.accent))
            Text("生成 \(group.totals.outputChars.formatted()) 字 · \(Self.compact(group.totals.tokens)) Token")
                .font(.caption2)
                .foregroundStyle(Color(Design.Palette.stone))
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func budgetSection(_ usage: AIUsageSnapshot) -> some View {
        let now = Date()
        let overall = usage.monthCostCNY(calendar: calendar, now: now)
        let budget = appState.aiConfig.monthlyBudgetCNY
        let services = appState.aiConfig.profiles.filter { $0.monthlyBudgetCNY > 0 }
        Section {
            budgetRow(title: "全部服务", spent: overall, budget: budget)
            ForEach(services) { service in
                budgetRow(title: service.name,
                          spent: usage.monthCostCNY(serviceID: service.id, calendar: calendar, now: now),
                          budget: service.monthlyBudgetCNY)
            }
            LXFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach([0.0, 15.0, 30.0, 50.0, 100.0], id: \.self) { cap in
                    Button(cap == 0 ? "不设总预算" : "总预算 ¥\(Int(cap))") {
                        appState.aiConfig.monthlyBudgetCNY = cap
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 30)
                    .foregroundStyle(abs(budget - cap) < 0.5 ? Color(Design.Palette.canvas) : Color(Design.Palette.ink))
                    .background(abs(budget - cap) < 0.5 ? Color(Design.Palette.ink) : Color(Design.Palette.surface), in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(abs(budget - cap) < 0.5 ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("本月预算")
        } footer: {
            Text("用到 80% 和 100% 时，助手页的当前 AI 卡片会提醒。单个服务的预算在编辑服务的「高级设置」里填写；升级前的旧记录不知道属于哪个服务，只计入总预算。")
        }
    }

    private func budgetRow(title: String, spent: Double, budget: Double) -> some View {
        let level = AIUsageBudget.level(spentCNY: spent, budgetCNY: budget)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(budget > 0 ? String(format: "¥%.2f / ¥%.0f", spent, budget) : String(format: "¥%.2f · 不限", spent))
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            if budget > 0 {
                ProgressView(value: min(spent, budget), total: budget)
                    .tint(level == .exceeded ? Color(Design.Palette.error) : (level == .nearLimit ? Color(Design.Palette.warning) : Color(Design.Palette.accent)))
                if let text = Self.budgetText(level) {
                    Label(text, systemImage: level == .exceeded ? "exclamationmark.octagon" : "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.ink))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func budgetText(_ level: AIUsageBudget.Level) -> String? {
        switch level {
        case .exceeded: return "已超出本月预算"
        case .nearLimit: return "已用到预算的 80%"
        case .normal, .unlimited: return nil
        }
    }

    @ViewBuilder
    private var balanceSection: some View {
        let supported = appState.aiConfig.profiles.filter { AIServiceBalance.endpoint(for: $0) != nil }
        Section {
            if supported.isEmpty {
                Text("目前支持查询 DeepSeek 官方地址的账户余额和 OpenRouter 的 Key 额度。其他服务商没有公开的余额接口，不会查询。")
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.stone))
            }
            ForEach(supported) { service in
                VStack(alignment: .leading, spacing: 6) {
                    Text(service.name).font(.subheadline.weight(.semibold))
                    ForEach(service.apiKeys, id: \.self) { key in
                        HStack(alignment: .top) {
                            Text(key.count >= 8 ? "••••" + String(key.suffix(4)) : "••••")
                                .font(.caption.monospaced())
                                .foregroundStyle(Color(Design.Palette.stone))
                            Spacer()
                            Text(AIServiceBalanceStore.describe(balances.status(for: service, key: key)) ?? "下拉刷新查询")
                                .font(.caption)
                                .multilineTextAlignment(.trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("余额")
        } footer: {
            if !supported.isEmpty {
                Text("余额查询直接发往服务商官方地址，使用这个服务自己的 Key，不经过灵犀服务器；每把 Key 五分钟最多查一次。中转地址不会查询。")
            }
        }
    }

    static func compact(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 10_000 { return String(format: "%.1f 万", Double(value) / 10_000) }
        return value.formatted()
    }
}
