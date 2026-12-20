import SwiftUI
import UIKit

/// 旗舰任务助手（batch 1）：一个任务优先的输入框 → 六种意图工作流 →
/// 结构化「结论 / 证据 / 假设 / 草稿 / 动作」。
///
/// 约束：只走 `AIClient.streamEvents(... includePersonalContext: false)`，个人理解只在显式勾选时
/// 显式拼入任务计划；思考过程只丢弃、不展示、不落盘；每次生成带独立 UUID 与不可变输入快照，
/// 输入/任务/目标/语气/上下文/无痕态任一变化即作废旧结果并取消在途请求；仅「保存」显式写最近历史。
struct FlagshipAssistantView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private let initialIntent: AssistantIntent
    private let initialText: String

    @State private var inputText: String
    @State private var selectedIntent: AssistantIntent
    @State private var goalText: String = ""
    @State private var selectedTone: AssistantTone = .natural
    @State private var includePersonalContext: Bool = false

    // 个人理解档案只在 onAppear 读盘，body 只用它做纯函数拼接
    @State private var personalProfile: PersonalUnderstandingProfile = PersonalUnderstandingProfile()
    @State private var incognitoMode: Bool = false

    @State private var activeGeneration: UUID?
    @State private var isRunning = false
    @State private var streamingPreview = ""
    @State private var receivedChars = 0
    @State private var errorMessage: String?
    @State private var routeReport: AIRouteReport?
    @State private var latestOutcome: RunOutcome?
    @State private var task: Task<Void, Never>?
    @State private var settingsObserver: AppGroupNotifications.Observer?
    @State private var toast: String?
    @FocusState private var focusInput: Bool

    /// 一次生成的完整结果及其生成时的不可变输入快照。
    struct RunOutcome: Identifiable {
        let generationID: UUID
        let snapshot: TaskSnapshot
        let intent: AssistantIntent
        let result: AssistantTaskResult?
        let unstructured: String?
        let route: AIRouteReport?

        var id: UUID { generationID }
        var isUnstructured: Bool { result == nil }
    }

    /// 完整、可比较的输入快照：值类型比较，避免字符串拼接的分隔符歧义。
    struct TaskSnapshot: Equatable {
        let intent: AssistantIntent
        let text: String
        let goal: String
        let tone: AssistantTone
        let includePersonal: Bool
        let personalContext: String
        let incognito: Bool
    }

    init(initialIntent: AssistantIntent = .reply, initialText: String = "") {
        self.initialIntent = initialIntent
        self.initialText = initialText
        _inputText = State(initialValue: initialText)
        _selectedIntent = State(initialValue: initialIntent)
    }

    // MARK: - 派生状态

    /// 任务 / 正文 / 目标 / 语气 / 是否勾选上下文 / 实际上下文 / 无痕态任一变化都会产生新快照。
    private var taskSnapshot: TaskSnapshot {
        TaskSnapshot(
            intent: selectedIntent,
            text: inputText.trimmingCharacters(in: .whitespacesAndNewlines),
            goal: goalText.trimmingCharacters(in: .whitespacesAndNewlines),
            tone: selectedTone,
            includePersonal: includePersonalContext && !incognitoMode && personalProfile.personalizationEnabled,
            personalContext: currentContextText,
            incognito: incognitoMode
        )
    }

    /// 显式、纯函数拼接：未勾选或无痕时为空，绝不读取隐藏存储、绝不自动注入。
    private var currentContextText: String {
        guard includePersonalContext, !incognitoMode, personalProfile.personalizationEnabled else { return "" }
        return PersonalUnderstandingStore.context(for: personalProfile, isIncognito: incognitoMode)
    }

    private var currentConfig: AIConfig { appState.aiConfig }
    private var isConfigured: Bool { currentConfig.isConfigured }

    private var currentServiceLabel: String {
        let model = currentConfig.resolvedModel()
        let name = currentConfig.activeServiceName
        return model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? name : "\(name) · \(model)"
    }

    /// 旧结果：快照与当前不一致，保留展示但禁用，绝不覆盖新结果。
    private var staleOutcome: RunOutcome? {
        guard let outcome = latestOutcome, outcome.snapshot != taskSnapshot else { return nil }
        return outcome
    }

    /// 本次输入对应的最新可用结果（过期或未生成时为 nil）。
    private var activeOutcome: RunOutcome? {
        guard let outcome = latestOutcome, outcome.snapshot == taskSnapshot else { return nil }
        return outcome
    }

    private var canGenerate: Bool { isConfigured && !isRunning && !taskSnapshot.text.isEmpty }

    // MARK: - 生命周期

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    composer
                    if !isConfigured { configureNotice }
                    if isRunning {
                        streamingCard
                    } else if let error = errorMessage {
                        errorCard(error)
                    }
                    if let stale = staleOutcome { resultCard(stale, isStale: true) }
                    if let active = activeOutcome { resultCard(active, isStale: false) }
                    if !isRunning, latestOutcome == nil, activeOutcome == nil, staleOutcome == nil {
                        emptyState
                    }
                    footnote
                }
                .lxReadableWidth()
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 36)
            }
            .background(Color(Design.Palette.page))
            .navigationTitle("任务助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("完成") { dismiss() } }
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                applyIncognito(LingxiSettings.load(force: true).incognitoModeEnabled)
                refreshProfile()
            }
            .onDisappear {
                cancelRun()
                settingsObserver = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                applyIncognito(LingxiSettings.load(force: true).incognitoModeEnabled)
                refreshProfile()
            }
            .task {
                guard settingsObserver == nil else { return }
                settingsObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.settingsChanged) {
                    applyIncognito(LingxiSettings.load(force: true).incognitoModeEnabled)
                }
            }
            // 输入任何变化：取消在途请求，旧结果自动变为过期并被隔离
            .onChange(of: taskSnapshot) { _ in cancelRun() }
            // 无痕态变化：立即停用上下文并作废旧结果，绝不在无痕下沿用旧上下文
            .onChange(of: appState.settings.incognitoModeEnabled) { newValue in applyIncognito(newValue) }
            .lxToast($toast)
        }
    }

    /// 按最新无痕态立即收敛：开启无痕时取消勾选并取消在途请求，状态变化后重新取盘，
    /// 避免把陈旧档案当作新请求的上下文。
    private func applyIncognito(_ enabled: Bool) {
        let previous = incognitoMode
        incognitoMode = enabled
        if enabled && !includePersonalContext {
            // 已在无痕：无需重新读盘，保持 UI 快照一致。
            refreshProfile()
        } else {
            if enabled { includePersonalContext = false }
            if !includePersonalContext { refreshProfile() }
        }
        if previous != enabled {
            cancelRun()
            refreshProfile()
        }
    }

    private func refreshProfile() { personalProfile = PersonalUnderstandingStore.load() }

    // MARK: - 输入区（任务优先）

    @ViewBuilder
    private var composer: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    LXIconTile(icon: selectedIntent.symbol, tint: Color(Design.Palette.accent), size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedIntent.title).font(.headline).foregroundStyle(Color(Design.Palette.ink))
                        Text(selectedIntent.subtitle)
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button {
                        focusInput = true
                        toast = "已回到输入框，可继续修改原文"
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(Design.Palette.stone))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("回到输入框继续编辑原文")
                }

                intentPicker
                taskInput
                goalAndTone
                personalContextToggle
                actionBar

                if isConfigured {
                    Text("当前服务：\(currentServiceLabel)").font(.caption2).foregroundStyle(Color(Design.Palette.muted))
                }
            }
        }
    }

    @ViewBuilder
    private var actionBar: some View {
        HStack(spacing: 10) {
            Button { cancelRun() } label: {
                Text("取消").font(.footnote.weight(.semibold)).foregroundStyle(Color(Design.Palette.stone))
            }
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .disabled(!isRunning)
            .accessibilityLabel("取消当前生成")

            Button { generate() } label: {
                HStack(spacing: 6) {
                    if isRunning {
                        ProgressView()
                        Text("生成中")
                    } else {
                        Image(systemName: "sparkles")
                        Text("生成")
                    }
                }
                .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(Color(Design.Palette.accentText))
            .background(Color(Design.Palette.accent), in: Capsule())
            .disabled(!canGenerate)
            .accessibilityLabel("按当前任务生成结构化结果")
        }
    }

    private var intentPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            LXSectionLabel("选择任务")
            LXFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(AssistantIntent.allCases) { intent in
                    selectionPill(
                        intent.symbol, intent.title, isSelected: selectedIntent == intent,
                        action: { selectedIntent = intent }, label: "任务 \(intent.title)"
                    )
                }
            }
        }
    }

    private var taskInput: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $inputText)
                .focused($focusInput)
                .scrollContentBackground(.hidden)
                .font(.body)
                .frame(minHeight: 120)
                .padding(10)
                .accessibilityLabel("任务输入内容")
                .accessibilityIdentifier("flagship.taskInput")
            if inputText.isEmpty {
                Text("输入要处理的内容，例如要回复、润色、翻译或整理的原文…")
                    .font(.body)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .padding(15)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input))
        .overlay(
            RoundedRectangle(cornerRadius: Design.Radius.input)
                .stroke(Color(Design.Palette.hairline), lineWidth: 0.5)
        )
    }

    private var goalAndTone: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("目标（可选，说明希望达到的结果，如目标语言、字数）", text: $goalText)
                .font(.subheadline)
                .textInputAutocapitalization(.none)
                .accessibilityLabel("任务目标，可留空")
            VStack(alignment: .leading, spacing: 8) {
                LXSectionLabel("语气")
                LXFlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(AssistantTone.allCases) { tone in
                        selectionPill(
                            nil, tone.title, isSelected: selectedTone == tone,
                            action: { selectedTone = tone }, label: "语气 \(tone.title)"
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var personalContextToggle: some View {
        let enabled = includePersonalContext && !incognitoMode && personalProfile.personalizationEnabled
        let subtitle = enabled
            ? "已显式附带已确认且未过期的个人理解；仅进入本次任务计划，不进入隐藏认知上下文。"
            : "默认不注入；勾选后仅在任务计划中显式带上已确认的本地理解。"
        LXToggleRow("附带个人理解", subtitle: subtitle, isOn: $includePersonalContext)
            .disabled(incognitoMode || !personalProfile.personalizationEnabled)
        if incognitoMode {
            Text("无痕模式下不会附加任何个人理解上下文。")
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.stone))
        } else if !personalProfile.personalizationEnabled {
            Text("在「个人理解」页开启个性化并保存后，可显式附带已确认的本地理解；默认不注入。")
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.stone))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 统一的可选胶囊按钮：选中态用主题色浅底 + 描边，热区不低于 44pt。
    private func selectionPill(_ icon: String?, _ title: String, isSelected: Bool,
                               action: @escaping () -> Void, label: String) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: icon == nil ? 0 : 4) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                }
                Text(title).font(.caption.weight(.semibold))
            }
            .foregroundStyle(isSelected ? Color(Design.Palette.accent) : Color(Design.Palette.slate))
            .padding(.horizontal, 12)
            .padding(.vertical, icon == nil ? 7 : 8)
            .frame(minHeight: 44)
            .background(isSelected ? Color(Design.Palette.accentSoft) : Color(Design.Palette.surface), in: Capsule())
            .overlay(
                Capsule().stroke(
                    isSelected ? Color(Design.Palette.accent) : Color(Design.Palette.hairline),
                    lineWidth: isSelected ? 1 : 0.5
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 未配置提示

    private var configureNotice: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    LXIconTile(icon: "wrench.and.screwdriver", tint: Color(Design.Palette.warning), size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("还没有可用的 AI 服务")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("保持输入框可用。添加服务并填写密钥后即可生成，不会自动发起任何请求。")
                            .font(.footnote)
                            .foregroundStyle(Color(Design.Palette.stone))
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

    // MARK: - 流式与错误

    private var streamingCard: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    ProgressView()
                    Text("正在生成 · 已接收 \(receivedChars) 字符")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                    Spacer(minLength: 8)
                    Button { cancelRun() } label: {
                        Image(systemName: "stop.fill")
                            .foregroundStyle(Color(Design.Palette.error))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("停止当前生成")
                }
                if streamingPreview.isEmpty {
                    Text("等待模型返回首个字符…流式内容未经解析，不作为已完成的结构化分析。")
                        .font(.footnote).foregroundStyle(Color(Design.Palette.stone))
                } else {
                    Text("原始流式片段（未经解析，仅供确认在返回）：\(streamingPreview)")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.charcoal))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func errorCard(_ message: String) -> some View {
        LXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    LXIconTile(icon: "exclamationmark.triangle", tint: Color(Design.Palette.error), size: 28)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.ink))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Button("重试") { generate() }
                        .buttonStyle(LXCapsuleButtonStyle())
                        .disabled(!canGenerate)
                        .accessibilityLabel("重试本次生成")
                    Button("清除提示") { errorMessage = nil }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                }
            }
        }
    }

    // MARK: - 结果展示

    private func resultCard(_ outcome: RunOutcome, isStale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            resultHeader(outcome)
            if let result = outcome.result {
                LXCard { resultBody(result, copy: { copyText($0, outcome: outcome) }) }
            } else if let raw = outcome.unstructured {
                LXCard { unstructuredBody(raw, outcome: outcome) }
            }
            if isStale {
                staleBanner
            } else {
                resultActionBar(outcome)
            }
        }
        .opacity(isStale ? 0.55 : 1)
        .disabled(isStale)
    }

    private var staleBanner: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 8) {
                LXIconTile(icon: "clock.arrow.circlepath", tint: Color(Design.Palette.stone), size: 24)
                Text("输入、任务、目标、语气或上下文已变化，以上结果仅作留档，已被禁用，不会被当作新结果使用。")
                    .font(.caption)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func resultHeader(_ outcome: RunOutcome) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(outcome.intent.title)
                    .font(.headline)
                    .foregroundStyle(Color(Design.Palette.ink))
                if outcome.isUnstructured {
                    LXTag(text: "未结构化", icon: "exclamationmark.triangle", tint: Color(Design.Palette.warning), filled: true)
                } else {
                    LXTag(text: "结构化", icon: "checkmark.circle", tint: Color(Design.Palette.success), filled: true)
                }
            }
            if let route = outcome.route {
                Text(routeLabel(route)).font(.caption2).foregroundStyle(Color(Design.Palette.muted))
            }
        }
    }

    private func routeLabel(_ route: AIRouteReport) -> String {
        let base = "由 \(route.serviceName) · \(route.model) 生成"
        return route.notice?.isEmpty == false ? "\(base)（\(route.notice ?? "")）" : base
    }

    @ViewBuilder
    private func resultBody(_ result: AssistantTaskResult, copy: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(result.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "任务结果" : result.title)
                .font(.headline)
                .foregroundStyle(Color(Design.Palette.ink))

            labeledSection("结论", items: [result.conclusion], icon: "checkmark.circle", tint: Color(Design.Palette.success))
            labeledSection("证据", items: result.evidence, icon: "list.bullet", tint: Color(Design.Palette.slate))
            labeledSection("假设", items: result.assumptions, icon: "questionmark.circle", tint: Color(Design.Palette.warning))
            labeledSection("草稿", items: result.drafts, icon: "doc.plaintext", tint: Color(Design.Palette.accent), withCopy: copy)
            labeledSection("动作建议", items: result.actions, icon: "checklist", tint: Color(Design.Palette.slate))

            noteAboutNoExecution
        }
    }

    private func labeledSection(
        _ title: String, items: [String], icon: String, tint: Color, withCopy: ((String) -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Color(Design.Palette.charcoal))
            }
            if items.isEmpty {
                Text("（无）").font(.caption).foregroundStyle(Color(Design.Palette.muted))
            } else {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 4) {
                        if let copy = withCopy {
                            HStack(alignment: .top, spacing: 8) {
                                Text(item)
                                    .font(.footnote)
                                    .foregroundStyle(Color(Design.Palette.charcoal))
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 6)
                                Button { copy(item) } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color(Design.Palette.stone))
                                        .frame(minWidth: 44, minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("复制这条草稿")
                            }
                        } else {
                            Text(item)
                                .font(.footnote)
                                .foregroundStyle(Color(Design.Palette.charcoal))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 6)
                    .overlay(alignment: .bottom) {
                        if index < items.count - 1 { Divider().padding(.top, 6) }
                    }
                }
            }
        }
    }

    private func unstructuredBody(_ raw: String, outcome: RunOutcome) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                LXIconTile(icon: "text.document.plaintext", tint: Color(Design.Palette.warning), size: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text("模型没有按约定格式返回结构化结果")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                    Text("以下为未经解析的原始输出，仅供参考，未被当作已完成的结构化分析，也不会自动保存。")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(raw)
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.charcoal))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(12)
                .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input))
            HStack(spacing: 10) {
                Button { copyText(raw) } label: {
                    Text("复制原文").font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(LXCapsuleButtonStyle())
                Button { generate() } label: {
                    Text("重试").font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                .disabled(!canGenerate)
            }
        }
    }

    private var noteAboutNoExecution: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(Design.Palette.muted))
            Text("结果仅提供结论与建议，不会代你执行任务，也不会插入其它 App 的输入。")
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.muted))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func resultActionBar(_ outcome: RunOutcome) -> some View {
        HStack(spacing: 10) {
            Button {
                focusInput = true
                toast = "已回到输入框，可基于原文继续修改"
            } label: {
                Text("继续编辑原文").font(.footnote.weight(.semibold)).frame(minHeight: 44)
            }
            .buttonStyle(LXCapsuleButtonStyle(prominent: false))

            if let result = outcome.result {
                Button { copyText(result.markdown, outcome: outcome) } label: {
                    Text("复制全部").font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: false))

                Button { saveResult(outcome, result) } label: {
                    Text("保存到历史").font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(LXCapsuleButtonStyle())
                .accessibilityLabel("显式保存本次结果到历史记录")
            }
        }
    }

    private var emptyState: some View {
        LXCard {
            LXEmptyState(
                icon: "sparkles.rectangle",
                title: "还没有结果",
                message: "选择任务、填入要处理的内容，点「生成」即可得到结构化的结论、证据、假设、草稿与动作建议。"
            )
        }
    }

    private var footnote: some View {
        Text("所有请求仅在你点「生成」时发出；思考过程不展示、不保存，个人理解只在显式勾选时进入本次计划。")
            .font(.caption2).foregroundStyle(Color(Design.Palette.muted)).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 动作

    private func generate() {
        if isRunning { return }
        let text = taskSnapshot.text
        guard !text.isEmpty else {
            errorMessage = "先输入要处理的内容，再点生成。"
            return
        }
        guard isConfigured else {
            errorMessage = AIClientError.missingAPIKey.errorDescription ?? "还没有可用的 AI 服务。"
            return
        }

        cancelRun()

        // 冻结不可变输入快照与当前配置快照
        let generationID = UUID()
        // 每次生成重新裁决键盘/其他页面刚改变的无痕态，不依赖视图缓存。
        let latestIncognito = LingxiSettings.load(force: true).incognitoModeEnabled
        incognitoMode = latestIncognito
        if latestIncognito { includePersonalContext = false }
        refreshProfile()
        let snapshot = taskSnapshot
        let configSnapshot = appState.aiConfig

        let plan: AssistantTaskPlan
        do {
            let input = AssistantTaskInput(intent: snapshot.intent, text: text, goal: snapshot.goal,
                                           tone: snapshot.tone, personalContext: snapshot.personalContext)
            plan = try AssistantTaskPlanner.makePlan(input)
        } catch {
            errorMessage = "无法为这次任务生成计划：\(error.localizedDescription)。请调整内容后重试。"
            return
        }

        isRunning = true
        streamingPreview = ""
        receivedChars = 0
        errorMessage = nil
        routeReport = nil
        activeGeneration = generationID

        let client = AIClient()
        task = Task { @MainActor in
            var acc = ""
            var trace = AIRouteTrace()
            var overflowed = false
            do {
                for try await chunk in client.streamEvents(
                    prompt: plan.userPrompt,
                    systemInstruction: plan.systemInstruction,
                    config: configSnapshot,
                    featureTag: plan.featureTag,
                    allowMarkdown: false,
                    includePersonalContext: false,
                    onRoute: { trace.record($0) }
                ) {
                    if Task.isCancelled { return }
                    // 只有当前代次才允许写回，避免过期任务覆盖新结果
                    if generationID != self.activeGeneration { return }
                    if case .answer(let delta) = chunk, !delta.isEmpty {
                        acc += delta
                        self.receivedChars = acc.count
                        self.streamingPreview = rawTail(acc)
                        // 累积上限：超限立即停止接收并明确报错，绝不无限拼接
                        if acc.utf8.count > AssistantTaskResult.maxJSONBytes ||
                            acc.count > AssistantTaskResult.maxJSONCharacters {
                            overflowed = true
                            break
                        }
                    }
                    // .thought 一律丢弃：不展示、不保存
                }
            } catch {
                // 取消或出错：仅当前代次仍有效时才清理状态；取消时不展示错误
                guard generationID == self.activeGeneration else { return }
                self.isRunning = false
                self.activeGeneration = nil
                self.streamingPreview = ""
                self.receivedChars = 0
                self.errorMessage = AIErrorPresenter.format(error, serviceName: configSnapshot.activeServiceName)
                return
            }
            if overflowed {
                self.isRunning = false
                self.activeGeneration = nil
                self.streamingPreview = ""
                self.receivedChars = 0
                self.errorMessage = AssistantTaskError.resultTooLarge.errorDescription ?? "结果超过可处理大小，已停止接收。"
                return
            }
            if Task.isCancelled { return }
            if generationID != self.activeGeneration { return }

            let finalText = acc
            self.streamingPreview = ""
            self.receivedChars = 0
            self.isRunning = false
            self.activeGeneration = nil
            if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.errorMessage = AIClientError.emptyResponse.errorDescription ?? "模型未返回有效内容。"
                return
            }
            let report = trace.report
            self.routeReport = report
            self.latestOutcome = { () -> RunOutcome in
                do {
                    return RunOutcome(generationID: generationID, snapshot: snapshot, intent: snapshot.intent,
                                      result: try AssistantTaskResult.parse(finalText), unstructured: nil, route: report)
                } catch {
                    // 解析失败：原样展示，明确标注为未结构化，不冒充成功
                    return RunOutcome(generationID: generationID, snapshot: snapshot, intent: snapshot.intent,
                                      result: nil, unstructured: finalText, route: report)
                }
            }()
        }
    }

    /// 流式预览只保留尾部片段，仅用于确认「在返回」，绝不当作已完成分析。
    private func rawTail(_ text: String) -> String { text.count <= 400 ? text : "…" + String(text.suffix(400)) }

    private func cancelRun() {
        task?.cancel()
        task = nil
        activeGeneration = nil
        isRunning = false
        streamingPreview = ""
        receivedChars = 0
    }

    private func saveResult(_ outcome: RunOutcome, _ result: AssistantTaskResult) {
        // 过期结果或无痕态下都不写盘，绝不谎报成功
        guard outcome.snapshot == taskSnapshot else {
            toast = "这次结果已过期，未保存；请用当前输入重新生成。"
            return
        }
        guard !LingxiSettings.load(force: true).incognitoModeEnabled else {
            toast = "无痕模式下不会保存结果历史。"
            return
        }
        guard AIRecentHistoryStore.record(
            title: "任务 · \(outcome.intent.title)",
            output: result.markdown,
            prompt: taskSnapshot.text
        ) else {
            errorMessage = "保存到最近历史失败：存储不可写或未通过隐私限制，结果仍保留在界面上。"
            return
        }
        toast = "已保存到最近历史（仅本机）"
    }

    private func copyText(_ text: String, outcome: RunOutcome? = nil) {
        UIPasteboard.general.string = text
        toast = "已复制到剪贴板"
        guard let outcome, outcome.snapshot == taskSnapshot, !outcome.snapshot.incognito,
              !LingxiSettings.load(force: true).incognitoModeEnabled,
              !ClipboardClassifier.isSensitiveContent(text) else { return }
        // App 端采纳闭环：把用户真正复制/采用的 AI 结果记入本地认知记忆（无痕或含敏感凭证时不记）。
        appState.recordAcceptedAIInteractionAndMaybeLearn(
            featureTag: outcome.intent.featureTag,
            scene: "flagship_\(outcome.intent.rawValue)",
            outcome: "accepted_copy",
            deltaNote: "采纳 \(text.count) 字：\(String(text.prefix(48)))"
        )
    }
}
