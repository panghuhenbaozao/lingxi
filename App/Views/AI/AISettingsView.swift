import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// 连接与切换常驻首屏；全部 AI 功能按用途分组，避免入口藏在多层折叠里。
struct AISettingsView: View {
    private enum Destination: Hashable {
        case taskRoutes, generation, library, translation, writing, tone, linter
        case council, pipeline, parameters, prompts, memory, style, privacy, autopilot, insight, history, usage
    }

    private enum Sheet: Identifiable {
        case editor(AIProviderProfile?), switcher, workbench(Int, String?), action(AIPresetAction), benchmark
        case flagship(AssistantIntent), understanding, quality
        case incomingFlagship(FlagshipLaunch.Request)
        var id: String {
            switch self {
            case .editor(let service): return "editor-" + (service?.id ?? "new")
            case .switcher: return "switcher"
            case .workbench(let tab, _): return "workbench-\(tab)"
            case .action(let action): return action.rawValue
            case .benchmark: return "benchmark"
            case .flagship(let intent): return "flagship-" + intent.rawValue
            case .understanding: return "personal-understanding"
            case .quality: return "flagship-quality"
            case .incomingFlagship(let request): return "incoming-flagship-\(request.id.uuidString)"
            }
        }
    }

    @EnvironmentObject private var appState: AppState
    @State private var sheet: Sheet?
    @State private var sheetAwaitingDismissal = false
    @State private var destination: Destination?
    @State private var deletingService: AIProviderProfile?
    @State private var message: String?
    @State private var exportDocument: PromptsJSONDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var systemPresentationActive = false
    @State private var systemPresentationTransitionPending = false
    @ObservedObject private var balances = AIServiceBalanceStore.shared

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        currentAICard
                        flagshipSection
                        servicesSection.id("ai-services")
                        ConfigurationDeliveryCard()
                        LXGroupCard {
                            destinationRow(.taskRoutes, icon: "arrow.triangle.branch", title: "按任务选模型",
                                           value: "\(appState.aiConfig.taskRoutes.count) 项单独指定")
                        }
                        writingSection
                        conversationSection
                        perceptionSection
                        automationSection
                        personalizationSection
                        recordsSection
                        configurationSection
                    }
                    .lxReadableWidth()
                    .padding(.horizontal, Design.Spacing.md)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
                .background {
                    PresentationTransitionProbe(
                        isWaitingForDismissal: systemPresentationTransitionPending,
                        onPresentationStateChanged: { isPresented in
                            systemPresentationActive = isPresented
                        },
                        onDismissalCompleted: {
                            systemPresentationTransitionPending = false
                            presentPendingFlagshipIfPossible()
                        }
                    )
                    .frame(width: 0, height: 0)
                }
                .onChange(of: appState.revealAIServices) { reveal in
                    if reveal { proxy.scrollTo("ai-services", anchor: .top); appState.revealAIServices = false }
                }
                .onChange(of: appState.flagshipLaunch) { _ in
                    presentPendingFlagshipIfPossible()
                }
                .onChange(of: appState.flagshipLaunchRetryToken) { _ in
                    presentPendingFlagshipIfPossible()
                }
                .onChange(of: appState.aiConfig.activeService) { _ in
                    refreshActiveBalance()
                }
                .onChange(of: destination) { value in
                    if value == nil { markPresentationTransitionPending() }
                    else { presentPendingFlagshipIfPossible() }
                }
                .onChange(of: deletingService?.id) { id in
                    if id == nil { presentPendingFlagshipIfPossible() }
                }
                .onAppear {
                    appState.reloadAIConfigFromDisk()
                    presentPendingFlagshipIfPossible()
                    appState.reloadAIUsage()
                    refreshActiveBalance()
                    if appState.revealAIServices {
                        proxy.scrollTo("ai-services", anchor: .top)
                        appState.revealAIServices = false
                    }
                }
            }
            .background(Color(Design.Palette.page))
            .navigationTitle("助手")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { appState.showPermissionsCenter = true } label: {
                        Image(systemName: "checkmark.shield").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("权限与可用功能")
                }
                ToolbarItem(placement: .navigationBarTrailing) { AccountToolbarButton() }
            }
            .navigationDestination(isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } })) {
                destinationContent
            }
            .onChange(of: sheet?.id) { id in
                if id != nil { sheetAwaitingDismissal = true }
                else { markPresentationTransitionPending() }
            }
            .sheet(item: $sheet, onDismiss: {
                sheetAwaitingDismissal = false
                appState.reloadAIUsage()
                systemPresentationTransitionPending = true
            }) { item in
                switch item {
                case .editor(let service): AIServiceEditorView(initial: service)
                case .switcher: AIServiceSwitcherSheet()
                case .workbench(let tab, let draft): AIWorkbenchSheet(initialTab: tab, initialDraft: draft)
                case .action(let action): AIWorkbenchSheet(initialAction: action)
                case .benchmark: AIRouteBenchmarkSheet()
                case .flagship(let intent): FlagshipAssistantView(initialIntent: intent)
                case .understanding: PersonalUnderstandingView()
                case .quality: FlagshipQualityView()
                case .incomingFlagship(let request):
                    FlagshipAssistantView(initialIntent: AssistantIntent(rawValue: request.intentRaw) ?? .reply,
                                          initialText: request.text)
                        .onAppear { appState.clearFlagshipLaunch(ifID: request.id) }
                }
            }
            .confirmationDialog("删除「\(deletingService?.name ?? "")」？", isPresented: Binding(
                get: { deletingService != nil }, set: {
                    if !$0 {
                        deletingService = nil
                        systemPresentationTransitionPending = true
                    }
                }
            ), titleVisibility: .visible) {
                Button("删除服务", role: .destructive) {
                    if let service = deletingService { _ = appState.deleteAIService(id: service.id) }
                    deletingService = nil
                    systemPresentationTransitionPending = true
                }
                Button("取消", role: .cancel) {
                    deletingService = nil
                    systemPresentationTransitionPending = true
                }
            } message: {
                Text("需要重新填写 Key 才能恢复。个人签名隔离时，重新交接后键盘的服务列表才会更新。")
            }
            .fileExporter(isPresented: $showExporter, document: exportDocument, contentType: .json,
                          defaultFilename: "lingxi-ai-brain-nokey") { result in
                defer {
                    showExporter = false
                    systemPresentationTransitionPending = true
                }
                switch result {
                case .success: message = "已导出无密钥配置包"
                case .failure(let error):
                    let ns = error as NSError
                    if ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.userCancelled.rawValue { return }
                    message = "导出未完成"
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                defer {
                    showImporter = false
                    systemPresentationTransitionPending = true
                }
                switch result {
                case .failure(let error):
                    let ns = error as NSError
                    if ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.userCancelled.rawValue { return }
                    message = "导入未完成"
                case .success(let url):
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size <= 8 * 1024 * 1024, let data = try? Data(contentsOf: url) else {
                        message = "文件无法读取或超过 8 MB"; return
                    }
                    var updated = appState.aiConfig
                    guard let stats = updated.importBrainBundleJSON(data) else { message = "配置包无效"; return }
                    if appState.commitAIConfig(updated) { message = "已导入 \(stats.prompts) 个技能、\(stats.cards) 张知识卡" }
                }
            }
            .lxToast($message)
        }
    }

    private func presentPendingFlagshipIfPossible() {
        var blockers = Set<FlagshipLaunchPresentationPolicy.Blocker>()
        if sheet != nil { blockers.insert(.assistantSheet) }
        if sheetAwaitingDismissal { blockers.insert(.assistantSheetTransition) }
        if appState.activeModalSheet != nil { blockers.insert(.rootModal) }
        if appState.flagshipLaunchBlockedByRootModal { blockers.insert(.rootModalTransition) }
        if showImporter { blockers.insert(.importer) }
        if showExporter { blockers.insert(.exporter) }
        if deletingService != nil { blockers.insert(.deletingService) }
        if destination != nil { blockers.insert(.destination) }
        if systemPresentationActive || systemPresentationTransitionPending { blockers.insert(.presentationTransition) }

        guard let request = FlagshipLaunchPresentationPolicy.requestToPresent(
            pending: appState.flagshipLaunch,
            blockers: blockers
        ) else { return }
        sheetAwaitingDismissal = true
        sheet = .incomingFlagship(request)
    }

    private func markPresentationTransitionPending() {
        systemPresentationTransitionPending = true
    }

    private func refreshActiveBalance() {
        guard let service = appState.aiConfig.activeService,
              let key = service.apiKeys.first else { return }
        balances.refresh(service, key: key)
    }

    private var flagshipSection: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.md) {
            VStack(alignment: .leading, spacing: 8) {
                Text("说出目标，让灵犀接着做。")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Color(Design.Palette.ink))
                Text("从理解到成品：保留原文、分清依据与推测，再决定下一步。")
                    .font(.subheadline)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { sheet = .flagship(.analyze) } label: {
                Label("打开任务工作区", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
            LXGroupCard {
                ForEach(AssistantIntent.allCases) { intent in
                    Button { sheet = .flagship(intent) } label: {
                        LXCleanRow(icon: intent.symbol, title: intent.title)
                    }
                    .accessibilityHint(intent.subtitle)
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 58)
                }
            }
            LXGroupCard {
                Button { sheet = .quality } label: {
                    LXCleanRow(icon: "square.2.split.3x2", title: "对比模型结果质量")
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 58)
                Button { sheet = .understanding } label: {
                    LXCleanRow(icon: "person.crop.circle.badge.checkmark", title: "让灵犀更懂我",
                               value: "偏好 · 事实 · 项目")
                }
                .buttonStyle(.plain)
            }
            .buttonStyle(.plain)
            Text("只在你点击生成时请求 AI。个人背景由你选择；分析不会自动替你发送消息或执行外部操作。")
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.stone))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var currentAICard: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 16) {
                if let service = appState.aiConfig.activeService {
                    HStack(spacing: 12) {
                        AIServiceIconView(service: service, size: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前 AI").font(.caption).foregroundStyle(.secondary)
                            Text(service.name).font(.title2.weight(.bold))
                            Text(service.displayName(forModel: appState.aiConfig.activeModelName))
                                .font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button { sheet = .editor(service) } label: {
                            Image(systemName: "slider.horizontal.3").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("编辑当前 AI 服务")
                    }
                    healthLabel(for: service)
                    if let balance = balances.summary(for: service) {
                        Label(balance, systemImage: "creditcard")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let warning = budgetWarning(for: service) {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        Button { sheet = .workbench(0, nil) } label: {
                            Label("开始对话", systemImage: "bubble.left.and.bubble.right")
                        }.buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
                        Button { sheet = .switcher } label: {
                            Label("切换", systemImage: "arrow.triangle.swap")
                        }.buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                    }
                } else {
                    Label("还没有连接 AI", systemImage: "sparkles").font(.title2.weight(.bold))
                    Text("选一家服务商，粘贴 API Key，再选模型。配置只需做一次，之后可在 App 和键盘里切换。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button { sheet = .editor(nil) } label: {
                        Label("添加 AI 服务 · 填写密钥", systemImage: "plus.circle.fill")
                    }.buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
                    Text("无需登录灵犀；离线文字检查不需要模型密钥。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var servicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LXSectionLabel("AI 服务与密钥")
            LXGroupCard {
                ForEach(appState.aiConfig.profiles) { service in
                    Button { sheet = .editor(service) } label: {
                        HStack(spacing: 12) {
                            AIServiceIconView(service: service)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(service.name).font(.headline).foregroundStyle(Color(Design.Palette.ink))
                                Text("\(service.apiKeys.count) 个 Key · \(service.selectableModels.count) 个模型")
                                    .font(.caption).foregroundStyle(.secondary)
                                healthLabel(for: service)
                            }
                            Spacer()
                            if service.id == appState.aiConfig.activeProfileID {
                                Image(systemName: "checkmark.circle.fill").accessibilityLabel("当前服务")
                            }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.padding(16)
                    }
                    .contextMenu {
                        Button("设为当前") { _ = appState.switchAIService(to: AIRoute(serviceID: service.id, model: service.model)) }
                        Button("编辑 Key 和模型") { sheet = .editor(service) }
                        Button("删除服务", role: .destructive) { deletingService = service }
                    }
                    Divider().padding(.leading, 64)
                }
                Button { sheet = .editor(nil) } label: {
                    LXCleanRow(icon: "plus.circle", title: "添加服务", value: "填写 Key")
                }
                if appState.aiConfig.profiles.count > 1 {
                    Divider().padding(.leading, 58)
                    Menu {
                        Button("不使用备用服务") { appState.aiConfig.failoverProfileID = nil }
                        ForEach(appState.aiConfig.profiles.filter { $0.id != appState.aiConfig.activeProfileID }) { service in
                            Button(service.name) { appState.aiConfig.failoverProfileID = service.id }
                        }
                    } label: {
                        let failoverName = appState.aiConfig.profiles.first(where: {
                            $0.id == appState.aiConfig.failoverProfileID && $0.id != appState.aiConfig.activeProfileID
                        })?.name ?? "不使用"
                        LXCleanRow(icon: "arrow.triangle.branch", title: "出错时改用", value: failoverName)
                    }
                }
                Divider().padding(.leading, 58)
                Button { sheet = .benchmark } label: {
                    LXCleanRow(icon: "speedometer", title: "测试全部服务", value: "连接与速度")
                }.disabled(appState.aiConfig.profiles.isEmpty)
                Divider().padding(.leading, 58)
                destinationRow(.generation, icon: "slider.horizontal.3", title: "生成设置", value: "温度与唤起词")
            }.buttonStyle(.plain)
            Text("点击服务可修改 Key、地址与模型；长按可设为当前或删除。切换只影响跟随当前 AI 的任务。")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
        }
    }

    /// 本服务或全部服务本月参考费用到 80%、100% 时提醒（参考估算，以服务商账单为准）
    private func budgetWarning(for service: AIProviderProfile) -> String? {
        let calendar = TypingStatsDayKey.calendar(.current)
        let now = Date()
        let serviceLevel = AIUsageBudget.level(
            spentCNY: appState.aiUsage.monthCostCNY(serviceID: service.id, calendar: calendar, now: now),
            budgetCNY: service.monthlyBudgetCNY)
        let overallLevel = AIUsageBudget.level(
            spentCNY: appState.aiUsage.monthCostCNY(calendar: calendar, now: now),
            budgetCNY: appState.aiConfig.monthlyBudgetCNY)
        if serviceLevel == .exceeded { return "这个服务本月参考费用已超出预算" }
        if overallLevel == .exceeded { return "本月 AI 参考费用已超出总预算" }
        if serviceLevel == .nearLimit { return "这个服务本月参考费用已到预算的 80%" }
        if overallLevel == .nearLimit { return "本月 AI 参考费用已到总预算的 80%" }
        return nil
    }

    private func healthLabel(for service: AIProviderProfile) -> some View {
        Group {
            if let health = appState.aiServiceHealth[service.id],
               health.connectionID == AIServiceHealthStore.connectionID(for: service) {
                Label("上次测试：" + health.message + (health.ok ? " · \(health.latencyMs) ms" : ""),
                      systemImage: health.ok ? "checkmark.circle" : "exclamationmark.circle")
            } else { Label("未测试", systemImage: "circle.dashed") }
        }.font(.caption).foregroundStyle(.secondary)
    }

    private var writingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LXSectionLabel("写作与表达")
            LXGroupCard {
                Button { sheet = .action(.polish) } label: { LXCleanRow(icon: "pencil", title: "润色这段话", value: "保留原意") }
                Divider().padding(.leading, 58)
                Button { sheet = .action(.eqReply) } label: { LXCleanRow(icon: "bubble.left", title: "帮我想一句回复") }
                Divider().padding(.leading, 58)
                destinationRow(.translation, icon: "character.bubble", title: "翻译与对照")
                Divider().padding(.leading, 58)
                destinationRow(.library, icon: "doc.text.magnifyingglass", title: "文稿与项目资料")
                Divider().padding(.leading, 58)
                destinationRow(.writing, icon: "doc.badge.plus", title: "场景模板写作")
                Divider().padding(.leading, 58)
                destinationRow(.tone, icon: "slider.horizontal.3", title: "语气微调与对比")
                Divider().padding(.leading, 58)
                destinationRow(.linter, icon: "checkmark.shield", title: "离线文字检查", value: "无需密钥")
            }.buttonStyle(.plain)
        }
    }

    private var conversationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LXSectionLabel("对话与多模型")
            LXGroupCard {
                Button { sheet = .workbench(0, nil) } label: { LXCleanRow(icon: "bubble.left.and.bubble.right", title: "写作对话") }
                Divider().padding(.leading, 58)
                Button { sheet = .workbench(1, nil) } label: { LXCleanRow(icon: "brain.head.profile", title: "博弈军师") }
                Divider().padding(.leading, 58)
                Button { sheet = .workbench(2, nil) } label: { LXCleanRow(icon: "rectangle.split.2x1", title: "跨渠道 PK") }
                Divider().padding(.leading, 58)
                destinationRow(.council, icon: "person.3", title: "多模型圆桌", value: "多方回答再汇总")
            }.buttonStyle(.plain)
        }
    }

    private var perceptionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LXSectionLabel("看与听")
            LXGroupCard {
                Button { appState.showScreenshotVision = true } label: { LXCleanRow(icon: "viewfinder", title: "截屏识图") }
                Divider().padding(.leading, 58)
                Button { appState.showVoiceTranslator = true } label: { LXCleanRow(icon: "waveform", title: "实时语音同传") }
            }.buttonStyle(.plain)
        }
    }

    private var automationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LXSectionLabel("技能与自动化")
            LXGroupCard {
                destinationRow(.prompts, icon: "wand.and.stars", title: "键盘技能与指令")
                Divider().padding(.leading, 58)
                destinationRow(.parameters, icon: "curlybraces", title: "参数化模板")
                Divider().padding(.leading, 58)
                destinationRow(.pipeline, icon: "arrow.triangle.branch", title: "链式流水线")
            }.buttonStyle(.plain)
        }
    }

    private var personalizationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LXSectionLabel("个人记忆与输入调优")
            LXGroupCard {
                destinationRow(.memory, icon: "circle.hexagongrid", title: "双链记忆库")
                Divider().padding(.leading, 58)
                destinationRow(.style, icon: "doc.text", title: "文风与知识卡")
                Divider().padding(.leading, 58)
                destinationRow(.privacy, icon: "checkmark.shield", title: "隐私脱敏护盾")
                Divider().padding(.leading, 58)
                destinationRow(.autopilot, icon: "sparkles", title: "输入调优与托管")
                Divider().padding(.leading, 58)
                destinationRow(.insight, icon: "lightbulb", title: "智能画像诊断")
            }.buttonStyle(.plain)
        }
    }

    private var recordsSection: some View {
        LXGroupCard {
            destinationRow(.usage, icon: "chart.pie", title: "用量、费用与余额", value: "预算提醒")
            Divider().padding(.leading, 58)
            destinationRow(.history, icon: "clock", title: "生成历史", value: "本机记录")
        }
        .buttonStyle(.plain)
    }

    private var configurationSection: some View {
        LXGroupCard {
            Button {
                if let data = appState.aiConfig.exportBrainBundleJSON() {
                    exportDocument = PromptsJSONDocument(data: data); showExporter = true
                }
            } label: { LXCleanRow(icon: "square.and.arrow.up", title: "导出无密钥配置包") }
            Divider().padding(.leading, 58)
            Button { showImporter = true } label: { LXCleanRow(icon: "square.and.arrow.down", title: "导入配置包") }
        }.buttonStyle(.plain)
    }

    private func destinationRow(_ target: Destination, icon: String, title: String, value: String? = nil) -> some View {
        Button { destination = target } label: { LXCleanRow(icon: icon, title: title, value: value) }
    }

    @ViewBuilder private var destinationContent: some View {
        switch destination {
        case .taskRoutes: AITaskRoutingView()
        case .generation: AIGenerationSettingsView()
        case .library: WritingLibraryView()
        case .translation: AITranslationStudioView()
        case .writing: AIWritingStudioView { sheet = .workbench(0, $0) }
        case .tone: AIToneAndDiffStudioView { sheet = .workbench(0, $0) }
        case .linter: AIOfflineLinterView { sheet = .workbench(0, $0) }
        case .council: AIMultiModelCouncilView(onOpenInWorkbench: { sheet = .workbench(0, $0) })
        case .pipeline: AIPipelineStudioView { sheet = .workbench(0, $0) }
        case .parameters: AIParameterizedRunnerView(onOpenInWorkbench: { sheet = .workbench(0, $0) })
        case .prompts: AIPromptsWorkshopView()
        case .memory: ObsidianVaultGraphView()
        case .style: AIStyleAndContextView()
        case .privacy: AIPrivacyShieldView()
        case .autopilot: AIAutopilotHubView()
        case .insight: AIAutoInsightView()
        case .history: AIHistoryAndUsageView { sheet = .workbench(0, $0) }
        case .usage: AIUsageDashboardView()
        case nil: EmptyView()
        }
    }
}

private struct PresentationTransitionProbe: UIViewControllerRepresentable {
    let isWaitingForDismissal: Bool
    let onPresentationStateChanged: (Bool) -> Void
    let onDismissalCompleted: () -> Void

    func makeUIViewController(context: Context) -> ProbeViewController {
        let controller = ProbeViewController()
        controller.update(
            isWaitingForDismissal: isWaitingForDismissal,
            onPresentationStateChanged: onPresentationStateChanged,
            onDismissalCompleted: onDismissalCompleted
        )
        return controller
    }

    func updateUIViewController(_ controller: ProbeViewController, context: Context) {
        controller.update(
            isWaitingForDismissal: isWaitingForDismissal,
            onPresentationStateChanged: onPresentationStateChanged,
            onDismissalCompleted: onDismissalCompleted
        )
    }

    final class ProbeViewController: UIViewController {
        private var isWaitingForDismissal = false
        private var onPresentationStateChanged: ((Bool) -> Void)?
        private var onDismissalCompleted: (() -> Void)?
        private var isObservingTransition = false

        func update(
            isWaitingForDismissal: Bool,
            onPresentationStateChanged: @escaping (Bool) -> Void,
            onDismissalCompleted: @escaping () -> Void
        ) {
            self.isWaitingForDismissal = isWaitingForDismissal
            self.onPresentationStateChanged = onPresentationStateChanged
            self.onDismissalCompleted = onDismissalCompleted
            inspectPresentationState()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            inspectPresentationState()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            inspectPresentationState()
        }

        private func inspectPresentationState() {
            guard isViewLoaded, view.window != nil else { return }
            var presenter = view.window?.rootViewController
            var presented: UIViewController?
            while let current = presenter?.presentedViewController {
                presented = current
                presenter = current
            }
            onPresentationStateChanged?(presented != nil)

            if let coordinator = transitionCoordinatorForActivePresentation(presented: presented, presenter: presenter) {
                guard !isObservingTransition else { return }
                isObservingTransition = true
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    guard let self else { return }
                    self.isObservingTransition = false
                    self.inspectPresentationState()
                }
                return
            }

            if isWaitingForDismissal && presented == nil {
                isWaitingForDismissal = false
                onDismissalCompleted?()
            }
        }

        private func transitionCoordinatorForActivePresentation(
            presented: UIViewController?,
            presenter: UIViewController?
        ) -> UIViewControllerTransitionCoordinator? {
            var current: UIViewController? = presented ?? presenter
            while let controller = current {
                if let coordinator = controller.transitionCoordinator { return coordinator }
                current = controller.parent
            }
            current = self
            while let controller = current {
                if let coordinator = controller.transitionCoordinator { return coordinator }
                current = controller.parent
            }
            return nil
        }
    }
}
