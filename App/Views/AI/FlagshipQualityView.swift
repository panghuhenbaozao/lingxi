import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 旗舰任务质量对比（batch 2）
//
// 真实多模型任务对比：用户显式选择 2-3 个已配置且互不相同的目标，用同一份任务输入 / 目标 / 语气
// 逐个跑真实请求，展示每个目标的实际路由、首字延迟（TTFT）、结构化解析结果或错误。
//
// 硬约束：
// - 只走既有 `AIClient.streamEvents(... includePersonalContext: false)`，不新建任何 AI 客户端，不做模型自评分；
// - 任务计划与结果解析复用 `AssistantTaskPlanner` / `AssistantTaskResult`；配置快照在发起时冻结，运行中改配置不影响本次；
// - 盲评阶段只显示「选项 A/B/C」，服务与模型身份在人工评分完成前绝不显示；
// - 评分与结果只在显式「保存」时写入本机最近历史（无痕模式会被隐私门拒绝），输入与结果绝不自动落盘；
// - 导出只在显式点按后经系统分享面板触发，并明确提示导出内容包含输入原文；
// - 速度基准（`AIRouteBenchmarkSheet`）只测速，本页不引用其结果、不把速度当质量。

struct FlagshipQualityView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    // 任务输入
    @State private var inputText = ""
    @State private var selectedIntent: AssistantIntent = .reply
    @State private var goalText = ""
    @State private var selectedTone: AssistantTone = .natural

    // 目标选择
    @State private var selectedTargetKeys: Set<String> = []

    // 运行状态
    @State var isRunning = false
    @State private var activeGeneration: UUID?
    @State var perTargetStatus: [String: TargetRunStatus] = [:]
    @State var results: [QualityTargetResult] = []
    @State private var errorMessage: String?
    /// 发起本轮时的输入快照；与当前输入不一致时，上一轮结果仅作留档并被禁用。
    @State private var runSnapshot: ComparisonInput?

    // 盲评与导出
    @State var revealed = false
    @State var ratings: [String: QualityRating] = [:]
    @State private var exportDocument: QualityExportDocument?
    @State private var exportKind: ExportKind = .json
    @State private var isExporting = false
    @State private var confirmExport = false
    @State private var toast: String?

    @State private var task: Task<Void, Never>?
    @FocusState private var focusInput: Bool

    private let client = AIClient(timeout: 90)

    // MARK: - 派生状态

    /// 候选目标：活跃渠道（活跃 / 快 / 深 / 视觉路由）+ 全部已存档案，按「协议 | 地址 | 模型」去重。
    private var candidates: [QualityTarget] {
        var list: [QualityTarget] = []
        var seen = Set<String>()
        let c = appState.aiConfig

        func append(profileName: String, cfg: AIConfig, model: String) {
            let clean = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let key = "\(cfg.provider.rawValue)|\(cfg.activeBaseURL)|\(clean)"
            guard seen.insert(key).inserted else { return }
            var targetCfg = cfg
            targetCfg.setActiveModel(clean)
            list.append(QualityTarget(key: key, serviceName: cfg.activeServiceName, profileName: profileName,
                                      provider: cfg.provider, baseURL: cfg.activeBaseURL, model: clean,
                                      config: targetCfg))
        }

        append(profileName: "活跃渠道", cfg: c, model: c.activeModelName)
        if !c.fastModel.isEmpty { append(profileName: "活跃渠道 · 快路由", cfg: c, model: c.fastModel) }
        if !c.deepModel.isEmpty { append(profileName: "活跃渠道 · 深路由", cfg: c, model: c.deepModel) }
        if !c.visionModel.isEmpty { append(profileName: "活跃渠道 · 视觉路由", cfg: c, model: c.visionModel) }
        for prof in c.profiles {
            append(profileName: "已存档案 · \(prof.name)", cfg: c.applying(profile: prof), model: prof.model)
        }
        return list
    }

    private var selectedTargets: [QualityTarget] { candidates.filter { selectedTargetKeys.contains($0.key) } }
    var blindLabels: [String] { ["选项 A", "选项 B", "选项 C"] }
    func blindLabel(for index: Int) -> String { index < blindLabels.count ? blindLabels[index] : "选项" }

    private var taskSnapshot: ComparisonInput {
        ComparisonInput(
            intent: selectedIntent,
            text: inputText.trimmingCharacters(in: .whitespacesAndNewlines),
            goal: goalText.trimmingCharacters(in: .whitespacesAndNewlines),
            tone: selectedTone,
            targets: selectedTargets.map(\.key)
        )
    }

    private var canRun: Bool {
        !isRunning && !taskSnapshot.text.isEmpty && (selectedTargets.count == 2 || selectedTargets.count == 3)
    }

    /// 上一轮结果已过期：仅留档展示并禁用，不会被当作新结果。
    var staleResult: Bool? {
        guard let run = runSnapshot, !results.isEmpty else { return nil }
        let current = taskSnapshot
        return (run.intent != current.intent || run.text != current.text || run.goal != current.goal
                || run.tone != current.tone || run.targets != current.targets) ? true : nil
    }

    var allRated: Bool {
        !results.isEmpty && results.allSatisfy { ratings[$0.blindLabel]?.isComplete == true }
    }

    private var isConfigured: Bool { appState.aiConfig.isConfigured || !appState.aiConfig.profiles.isEmpty }

    // MARK: - 主体

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    composer
                    targetPicker
                    if !isConfigured { configureNotice }
                    if isRunning { progressCard }
                    if let error = errorMessage { errorCard(error) }
                    if let stale = staleResult { resultsSection(stale) }
                    if staleResult == nil, !results.isEmpty { resultsSection(false) }
                    if !isRunning, results.isEmpty, errorMessage == nil {
                        LXCard { LXEmptyState(icon: "square.2.split.3x2", title: "还没有对比结果",
                                             message: "选 2 到 3 个目标，填同一份任务内容，点「运行全部目标」后逐个查看结果并人工评分。") }
                    }
                    exportSection
                    footnote
                }
                .lxReadableWidth()
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 36)
            }
            .background(Color(Design.Palette.page))
            .navigationTitle("任务质量对比")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { confirmExport = true } label: { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("导出对比记录")
                        .disabled(results.isEmpty)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .confirmationDialog("导出内容包含输入原文", isPresented: $confirmExport, titleVisibility: .visible) {
                Button("导出 JSON") { beginExport(kind: .json) }
                Button("导出 CSV") { beginExport(kind: .csv) }
                Button("取消", role: .cancel) { }
            } message: {
                Text("文件会包含你这次的输入原文、目标与人工评分，由你选择保留位置。请确认其中没有需要保密的内容。")
            }
            .fileExporter(isPresented: $isExporting, document: exportDocument,
                          contentType: exportKind == .json ? .json : .commaSeparatedText,
                          defaultFilename: exportFilename) { result in
                switch result {
                case .success:
                    toast = "已交给系统分享面板，导出内容由你选择保留位置"
                case .failure(let err):
                    if !Self.isUserCancelled(err) { toast = "导出没有完成：\(err.localizedDescription)" }
                }
            }
            .onDisappear { cancelRun() }
            // 任务 / 输入 / 目标 / 语气 / 目标选择任一变化：取消在途请求并清空上一轮对比与评分
            .onChange(of: taskSnapshot) { _ in cancelRun() }
            .lxToast($toast)
        }
    }

    // MARK: - 输入区

    private var composer: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    LXIconTile(icon: selectedIntent.symbol, tint: Color(Design.Palette.accent), size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同一份任务，跑 \(selectedTargets.count) 个目标")
                            .font(.headline).foregroundStyle(Color(Design.Palette.ink))
                        Text("所有目标收到完全相同的计划；结果并列展示，由你人工评分。")
                            .font(.caption).foregroundStyle(Color(Design.Palette.stone)).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button { focusInput = true; toast = "已回到输入框，可继续修改原文" } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(Design.Palette.stone))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("回到输入框继续编辑原文")
                }

                VStack(alignment: .leading, spacing: 10) {
                    LXSectionLabel("选择任务")
                    LXFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(AssistantIntent.allCases) { intent in
                            selectionPill(intent.symbol, intent.title, isSelected: selectedIntent == intent,
                                           action: { selectedIntent = intent }, label: "任务 \(intent.title)")
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        LXSectionLabel("语气")
                        LXFlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(AssistantTone.allCases) { tone in
                                selectionPill(nil, tone.title, isSelected: selectedTone == tone,
                                              action: { selectedTone = tone }, label: "语气 \(tone.title)")
                            }
                        }
                    }
                }

                TextEditor(text: $inputText)
                    .focused($focusInput)
                    .scrollContentBackground(.hidden)
                    .font(.body)
                    .frame(minHeight: 108)
                    .padding(10)
                    .accessibilityLabel("任务输入内容")
                    .accessibilityIdentifier("quality.taskInput")

                TextField("目标（可选，如目标语言、字数、需要突出的重点）", text: $goalText)
                    .font(.subheadline)
                    .textInputAutocapitalization(.none)
                    .accessibilityLabel("任务目标，可留空")

                actionBar()
            }
        }
    }

    private func actionBar() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { cancelRun() } label: {
                    Text("取消").font(.footnote.weight(.semibold)).foregroundStyle(Color(Design.Palette.stone))
                }
                .buttonStyle(.plain).frame(minHeight: 44)
                .disabled(!isRunning)
                .accessibilityLabel("取消当前对比")

                if isRunning {
                    stopButton
                } else {
                    Button { runAll() } label: {
                        HStack(spacing: 6) { Image(systemName: "sparkles"); Text(results.isEmpty ? "运行全部目标" : "重新运行") }
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(Color(Design.Palette.accentText))
                    .background(Color(Design.Palette.accent), in: Capsule())
                    .disabled(!canRun)
                    .accessibilityLabel("按所选目标运行同一份任务")
                }
            }
            if selectedTargets.count != 2 && selectedTargets.count != 3 {
                Text(selectedTargets.count > 3 ? "最多选择 3 个目标" : "请选择 2 到 3 个互不相同的目标")
                    .font(.caption).foregroundStyle(Color(Design.Palette.warning))
            }
        }
    }

    private var stopButton: some View {
        Button { cancelRun() } label: {
            HStack(spacing: 6) { ProgressView(); Text("运行中") }.font(.footnote.weight(.semibold))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: 44)
        .foregroundStyle(Color(Design.Palette.error))
        .background(Color(Design.Palette.error), in: Capsule())
        .accessibilityLabel("停止全部目标")
    }

    /// 统一可选胶囊：选中态用主题色浅底 + 描边，热区不低于 44pt。
    private func selectionPill(_ icon: String?, _ title: String, isSelected: Bool,
                               action: @escaping () -> Void, label: String) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: icon == nil ? 0 : 4) {
                if let icon { Image(systemName: icon).font(.system(size: 13, weight: .semibold)) }
                Text(title).font(.caption.weight(.semibold))
            }
            .foregroundStyle(isSelected ? Color(Design.Palette.accent) : Color(Design.Palette.slate))
            .padding(.horizontal, 12)
            .padding(.vertical, icon == nil ? 7 : 8)
            .frame(minHeight: 44)
            .background(isSelected ? Color(Design.Palette.accentSoft) : Color(Design.Palette.surface), in: Capsule())
            .overlay(Capsule().stroke(isSelected ? Color(Design.Palette.accent) : Color(Design.Palette.hairline),
                                      lineWidth: isSelected ? 1 : 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 目标选择

    private var targetPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LXSectionLabel("选择对比目标（\(selectedTargets.count) / 3）")
                Spacer()
                if !candidates.isEmpty {
                    Button {
                        if selectedTargetKeys.count >= 3 { selectedTargetKeys.removeAll() }
                        else { selectedTargetKeys = Set(candidates.prefix(3).map(\.key)) }
                    } label: {
                        Text(selectedTargetKeys.isEmpty ? "选前 3 个" : "清空选择")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.accent))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }

            if candidates.isEmpty {
                LXEmptyState(icon: "server.rack", title: "没有可对比的目标",
                             message: "先在「助手」页添加服务并填写密钥，这里会自动列出活跃渠道与已存档案。")
            } else {
                LXGroupCard {
                    ForEach(candidates) { target in
                        Button { toggle(target) } label: { targetRow(target) }
                            .buttonStyle(.plain)
                            .disabled(isRunning)
                            .accessibilityLabel("对比目标 \(target.serviceName) \(target.model)")
                            .accessibilityAddTraits(selectedTargetKeys.contains(target.key) ? .isSelected : [])
                            .overlay(alignment: .bottom) { Divider().padding(.leading, 58) }
                    }
                }
            }

            NavigationLink { AIRouteBenchmarkSheet() } label: {
                Label("另开「全路由模型体检」看速度（与质量对比相互独立）", systemImage: "speedometer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.accent))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
    }

    private func targetRow(_ target: QualityTarget) -> some View {
        let selected = selectedTargetKeys.contains(target.key)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(selected ? Color(Design.Palette.accent) : Color(Design.Palette.muted))
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.serviceName).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.ink))
                Text(target.model).font(.caption.monospaced())
                    .foregroundStyle(Color(Design.Palette.stone)).lineLimit(1)
                Text("\(target.provider.shortName) · \(target.profileName)")
                    .font(.caption2).foregroundStyle(Color(Design.Palette.muted)).lineLimit(1)
            }
            Spacer(minLength: 8)
            LXTag(text: selected ? "已选" : "可对比")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 44, alignment: .leading)
        .background(selected ? Color(Design.Palette.accentSoft) : Color(Design.Palette.canvas))
        .contentShape(Rectangle())
    }

    private func toggle(_ target: QualityTarget) {
        if selectedTargetKeys.contains(target.key) {
            selectedTargetKeys.remove(target.key)
        } else if selectedTargetKeys.count < 3 {
            selectedTargetKeys.insert(target.key)
        } else {
            toast = "最多选择 3 个目标，先取消一个再添加"
        }
    }

    // MARK: - 提示与状态卡片

    private var configureNotice: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    LXIconTile(icon: "wrench.and.screwdriver", tint: Color(Design.Palette.warning), size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("还没有可用的 AI 服务").font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("保持输入与目标选择可用。添加服务并填写密钥后即可运行，不会自动发起任何请求。")
                            .font(.footnote).foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button {
                    appState.revealAIServices = true
                    appState.requestedTab = 2
                    dismiss()
                } label: {
                    Text("去配置 AI 服务").font(.footnote.weight(.semibold))
                }
                .buttonStyle(LXCapsuleButtonStyle(wide: true))
                .accessibilityLabel("前往 AI 服务配置页")
            }
        }
    }

    private var progressCard: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    ProgressView()
                    Text("正在逐个目标运行同一份任务")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                    Spacer(minLength: 8)
                }
                ForEach(selectedTargets) { target in
                    let status = self.status(for: perTargetStatus[target.key])
                    HStack(spacing: 8) {
                        Image(systemName: status.icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(status.color)
                            .frame(width: 18)
                        Text(status.text).font(.footnote).foregroundStyle(Color(Design.Palette.charcoal))
                        Spacer()
                        Text(target.serviceName).font(.caption).foregroundStyle(Color(Design.Palette.stone))
                    }
                }
                Text("身份在评分完成前不会显示；取消会立刻停止尚未开始的目标。")
                    .font(.caption).foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func status(for status: TargetRunStatus?) -> (icon: String, color: Color, text: String) {
        switch status {
        case .done: return ("checkmark.circle.fill", Color(Design.Palette.success), "已完成")
        case .failed: return ("xmark.octagon.fill", Color(Design.Palette.error), "失败")
        case .running: return ("arrow.triangle.2.circlepath", Color(Design.Palette.accent), "运行中")
        default: return ("circle", Color(Design.Palette.muted), "等待中")
        }
    }

    private func errorCard(_ message: String) -> some View {
        LXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    LXIconTile(icon: "exclamationmark.triangle", tint: Color(Design.Palette.error), size: 28)
                    Text(message).font(.footnote)
                        .foregroundStyle(Color(Design.Palette.ink))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("清除提示") { errorMessage = nil }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: false))
            }
        }
    }

    // MARK: - 结果与盲评

    // MARK: - 人工评分

    var ratingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            LXSectionLabel("人工评分（1-5 整数，无模型自评分）")
            LXGroupCard {
                ForEach(Array(results.enumerated()), id: \.offset) { index, result in
                    qualityRatingRow(result, blindLabel: blindLabel(for: index))
                }
            }
            HStack(spacing: 10) {
                Button { saveToHistory() } label: {
                    Text("保存评分到本机历史").font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(LXCapsuleButtonStyle())
                .disabled(!canSave)
                .accessibilityLabel("显式保存本次人工评分到本机历史")
                if let saved = savedNotice {
                    Text(saved).font(.caption).foregroundStyle(Color(Design.Palette.stone))
                }
            }
            Text("评分只在你点「保存评分」时写入本机最近历史，并会附上本次输入原文；未点保存前，输入与结果不会自动落盘，也不会上传。无痕模式下保存会被拒绝。")
                .font(.caption).foregroundStyle(Color(Design.Palette.muted))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 只有本轮结果有效（未过期）、该选项已结束（跑完或有明确错误）时才允许评分。
    func ratingDisabled(for blindLabel: String) -> Bool {
        isRunning || staleResult != nil || !results.contains(where: { $0.blindLabel == blindLabel })
            || !isTargetFinished(blindLabel: blindLabel)
    }

    func isTargetFinished(blindLabel: String) -> Bool {
        guard let result = results.first(where: { $0.blindLabel == blindLabel }) else { return false }
        return result.error != nil || perTargetStatus[result.targetKey] == .done
    }

    private var canSave: Bool { !results.isEmpty && ratings.values.contains(where: \.isComplete) }

    private var savedNotice: String? {
        results.isEmpty ? nil : (ratings.values.contains(where: \.isComplete) ? "仅在你显式保存后落盘" : "完成全部维度后可保存")
    }

    // MARK: - 导出

    private enum ExportKind { case json, csv }
    private var exportFilename: String { "lingxi-quality-\(Int(Date().timeIntervalSince1970))" }

    private var exportSection: some View {
        LXGroupCard {
            Label("导出对比记录", systemImage: "square.and.arrow.up")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(Design.Palette.ink))
            Text("导出 JSON 或 CSV，内容包含输入原文、各目标实际路由、结构化结果与人工评分。只在你点右上角导出后触发，导出内容由你选择保留位置。")
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.stone))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func beginExport(kind: ExportKind) {
        guard !results.isEmpty else { return }
        exportKind = kind
        let payload = buildExportPayload()
        switch kind {
        case .json:
            guard let data = try? JSONEncoder().encode(payload) else {
                toast = "导出失败：结果无法编码为 JSON"
                return
            }
            exportDocument = QualityExportDocument(data: data, filename: exportFilename + ".json")
        case .csv:
            exportDocument = QualityExportDocument(data: Self.qualityCSVData(payload), filename: exportFilename + ".csv")
        }
        confirmExport = false
        isExporting = true
    }

    /// 导出载荷只含输入原文、实际路由与人工评分；绝不包含任何 API Key 或本地配置。
    private func buildExportPayload() -> QualityExportPayload {
        var targets: [QualityExportTarget] = []
        for (index, result) in results.enumerated() {
            let label = blindLabel(for: index)
            targets.append(QualityExportTarget(
                blindLabel: label, serviceName: result.route?.serviceName ?? result.serviceName, profileName: result.profileName,
                provider: result.provider.rawValue, baseURL: result.baseURL, model: result.route?.model ?? result.model,
                ttftMs: result.ttftMs, totalMs: result.totalMs,
                title: result.result?.title ?? "", conclusion: result.result?.conclusion ?? "",
                drafts: result.result?.drafts ?? [], actions: result.result?.actions ?? [],
                error: result.error, unstructured: result.unstructured, rating: ratings[label]
            ))
        }
        return QualityExportPayload(
            format: "lingxi-flagship-quality", generatedAt: Date(),
            intent: selectedIntent.rawValue, goal: taskSnapshot.goal, tone: selectedTone.rawValue,
            inputText: taskSnapshot.text, targets: targets
        )
    }

        private static func isUserCancelled(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.userCancelled.rawValue
    }

    // MARK: - 动作

    private func runAll() {
        if isRunning { return }
        let targets = selectedTargets
        guard targets.count == 2 || targets.count == 3 else {
            errorMessage = "请选择 2 到 3 个互不相同的对比目标。"
            return
        }
        let text = taskSnapshot.text
        guard !text.isEmpty else {
            errorMessage = "先输入要处理的内容，再点运行。"
            return
        }
        guard isConfigured else {
            errorMessage = AIClientError.missingAPIKey.errorDescription ?? "还没有可用的 AI 服务。"
            return
        }

        cancelRun()

        // 冻结不可变输入快照与每个目标的配置快照；运行中改配置不影响本次。
        let generationID = UUID()
        let plan: AssistantTaskPlan
        do {
            plan = try AssistantTaskPlanner.makePlan(AssistantTaskInput(
                intent: selectedIntent, text: text, goal: taskSnapshot.goal, tone: selectedTone, personalContext: ""
            ))
        } catch {
            errorMessage = "无法为这次任务生成计划：\(error.localizedDescription)。请调整内容后重试。"
            return
        }

        activeGeneration = generationID
        runSnapshot = taskSnapshot
        results = []
        ratings = [:]
        revealed = false
        perTargetStatus = Dictionary(uniqueKeysWithValues: targets.map { ($0.key, TargetRunStatus.waiting) })
        errorMessage = nil
        isRunning = true

        let frozenTargets = targets
        task = Task { @MainActor in
            var ordered: [QualityTargetResult] = []
            var failedNames: [String] = []

            for (index, target) in frozenTargets.enumerated() {
                guard generationID == self.activeGeneration, !Task.isCancelled else { return }
                self.perTargetStatus[target.key] = .running

                var acc = ""
                var ttftMs: Int?
                var trace = AIRouteTrace()
                var overflowed = false
                let startedAt = Date()
                // 统一记录失败原因；为空表示请求正常结束，可继续尝试结构化解析。
                var failure: String?

                do {
                    for try await chunk in client.streamEvents(
                        prompt: plan.userPrompt,
                        systemInstruction: plan.systemInstruction,
                        config: target.config,
                        featureTag: plan.featureTag,
                        allowMarkdown: false,
                        includePersonalContext: false,
                        onRoute: { trace.record($0) }
                    ) {
                        if Task.isCancelled || generationID != self.activeGeneration { return }
                        if case .answer(let delta) = chunk, !delta.isEmpty {
                            if ttftMs == nil { ttftMs = Int(Date().timeIntervalSince(startedAt) * 1000) }
                            acc += delta
                            // 累积上限：超限立即停止接收并明确报错，绝不无限拼接
                            if acc.utf8.count > AssistantTaskResult.maxJSONBytes
                                || acc.count > AssistantTaskResult.maxJSONCharacters {
                                overflowed = true
                                break
                            }
                        }
                        // .thought 一律丢弃：不展示、不保存
                    }
                } catch {
                    failure = AIErrorPresenter.format(error, serviceName: target.serviceName)
                }
                guard generationID == self.activeGeneration, !Task.isCancelled else { return }

                if overflowed {
                    failure = AssistantTaskError.resultTooLarge.errorDescription ?? "结果超过可处理大小，已停止接收。"
                } else if failure == nil, acc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    failure = AIClientError.emptyResponse.errorDescription ?? "模型未返回有效内容。"
                }

                ordered.append(self.makeResult(target: target, blindLabel: blindLabel(for: index),
                                               ttftMs: ttftMs, elapsedMs: elapsed(startedAt),
                                               raw: acc, route: trace.report,
                                               error: failure, generationID: generationID))
                if failure != nil { failedNames.append(target.serviceName) }
            }

            guard generationID == self.activeGeneration, !Task.isCancelled else { return }
            let doneStatus = Dictionary(uniqueKeysWithValues: ordered.map { ($0.targetKey, TargetRunStatus.done) })
            self.perTargetStatus = doneStatus.merging(self.perTargetStatus, uniquingKeysWith: { _, old in old })
            for result in ordered where result.error != nil {
                self.perTargetStatus[result.targetKey] = .failed
            }
            self.results = ordered
            self.isRunning = false
            self.activeGeneration = nil
            if !failedNames.isEmpty {
                self.errorMessage = "以下目标未能完成：" + failedNames.joined(separator: "、")
            }
        }
    }

    private func elapsed(_ startedAt: Date) -> Int { Int(Date().timeIntervalSince(startedAt) * 1000) }

    /// 统一构造结果：解析成功用结构化结果，失败原样保留原文并标注，绝不冒充结构化成功。
    private func makeResult(target: QualityTarget, blindLabel: String, ttftMs: Int?, elapsedMs: Int,
                            raw: String, route: AIRouteReport?, error: String?, generationID: UUID)
    -> QualityTargetResult {
        let parsed: AssistantTaskResult? = {
            guard error == nil, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return try? AssistantTaskResult.parse(raw)
        }()
        return QualityTargetResult(
            targetKey: target.key, blindLabel: blindLabel, serviceName: target.serviceName,
            profileName: target.profileName, provider: target.provider, baseURL: target.baseURL,
            model: target.model, route: route,
            ttftMs: ttftMs, totalMs: elapsedMs, result: parsed,
            unstructured: parsed == nil && error == nil ? raw : nil,
            error: error, generationID: generationID
        )
    }

    func reveal() {
        revealed = true
        toast = "已显示各选项对应的实际服务与模型；这是本页内这一次任务的并列对比，不代表模型的通用质量结论"
    }

    private func saveToHistory() {
        guard canSave else { return }
        let rated = results.filter { ratings[$0.blindLabel]?.isComplete == true }
        guard !rated.isEmpty else {
            toast = "还没有完整的人工评分，未保存。"
            return
        }
        guard !LingxiSettings.load(force: true).incognitoModeEnabled else {
            toast = "无痕模式下不会保存评分与结果历史。"
            return
        }
        let summary = rated.map { result in
            let rating = ratings[result.blindLabel]
            return "\(result.blindLabel)"
                + QualityDimension.allCases.map { "\($0.displayTitle)：\(rating?.value(for: $0) ?? 0)" }
                .joined(separator: "；")
        }.joined(separator: "\n\n")
        guard AIRecentHistoryStore.record(
            title: "任务质量对比 · \(selectedIntent.title)", output: summary, prompt: taskSnapshot.text
        ) else {
            errorMessage = "保存失败：本机历史不可写或被隐私门拒绝。评分仍保留在界面上，未写入磁盘。"
            return
        }
        toast = "已保存本次人工评分到本机最近历史（仅在你显式点击后）"
    }

    private func cancelRun() {
        task?.cancel()
        task = nil
        activeGeneration = nil
        isRunning = false
        perTargetStatus = [:]
    }

    func copyText(_ text: String) {
        UIPasteboard.general.string = text
        toast = "已复制到剪贴板"
    }

    private var footnote: some View {
        Text("请求只在你点「运行全部目标」时发出；思考过程不展示、不保存，个人理解一律不注入。对比结果与评分仅在本页展示，不自动落盘。")
            .font(.caption2).foregroundStyle(Color(Design.Palette.muted))
            .fixedSize(horizontal: false, vertical: true)
    }
}
