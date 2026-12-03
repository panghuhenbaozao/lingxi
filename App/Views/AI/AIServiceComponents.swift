import SwiftUI

struct AIServiceIconView: View {
    let service: AIProviderProfile
    var size: CGFloat = 36

    private var preset: AIServicePreset? {
        AIServicePreset.preset(id: service.presetID)
            ?? AIServicePreset.matching(provider: service.provider, baseURL: service.baseURL)
    }

    var body: some View {
        Text(String((preset?.title ?? service.name).prefix(1)))
            .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
            .foregroundStyle(Color(Design.Palette.ink))
            .frame(width: size, height: size)
            .background(Color(Design.Palette.surfaceSoft), in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

/// 全局、任务、技能和单个对话共用的服务与模型列表。
struct AIRoutePickerList: View {
    let config: AIConfig
    let selection: AIRoute?
    var allowsFollowing = true
    var speechOnly = false
    let onSelect: (AIRoute?) -> Void
    @State private var query = ""

    private var services: [AIProviderProfile] {
        config.profiles.filter { !speechOnly || $0.provider != .anthropic }
    }

    private func matches(_ model: String, in service: AIProviderProfile) -> Bool {
        query.isEmpty || "\(service.name) \(model) \(service.displayName(forModel: model))"
            .localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        List {
            if allowsFollowing {
                Section {
                    Button { onSelect(nil) } label: {
                        HStack {
                            Label("跟随当前 AI", systemImage: "arrow.triangle.branch")
                            Spacer()
                            if selection == nil { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            ForEach(services) { service in
                let models = service.selectableModels.filter { matches($0, in: service) }
                if !models.isEmpty {
                    Section(service.name) {
                        ForEach(models, id: \.self) { model in
                            Button { onSelect(AIRoute(serviceID: service.id, model: model)) } label: {
                                HStack(spacing: 12) {
                                    AIServiceIconView(service: service, size: 30)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(service.displayName(forModel: model))
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(Color(Design.Palette.ink))
                                        Text(model).font(.caption.monospaced())
                                            .foregroundStyle(Color(Design.Palette.stone))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 8)
                                    if selection == AIRoute(serviceID: service.id, model: model) {
                                        Image(systemName: "checkmark").accessibilityLabel("已选中")
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
            }
            if services.isEmpty {
                Section {
                    LXEmptyState(icon: "network", title: "还没有可选服务",
                                 message: speechOnly ? "先添加 Gemini 或支持语音转写的 OpenAI 兼容服务。" : "在助手页点「添加 AI 服务」，填 Key 并选择模型。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "搜索服务或模型")
    }
}

struct AIServiceSwitcherSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AIRoutePickerList(config: appState.aiConfig,
                              selection: appState.aiConfig.activeProfileID.map { AIRoute(serviceID: $0, model: appState.aiConfig.activeModelName) },
                              allowsFollowing: false) { route in
                if let route, appState.switchAIService(to: route) { dismiss() }
            }
            .navigationTitle("切换 AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}

struct AITaskRoutingView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        List {
            Section {
                ForEach(AITask.allCases) { task in
                    NavigationLink {
                        AITaskRoutePicker(task: task)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(task.title, systemImage: task.icon).font(.headline)
                            Text(AITaskRouter.summary(for: appState.aiConfig.taskRoutes[task.rawValue], in: appState.aiConfig))
                                .font(.subheadline).foregroundStyle(Color(Design.Palette.stone))
                            Text(task.detail).font(.caption).foregroundStyle(Color(Design.Palette.stone))
                        }
                        .padding(.vertical, 5)
                    }
                }
            } footer: {
                Text("单独指定的任务不会跟着「当前 AI」切换。技能和单个对话的选择优先；没有指定的任务跟随当前 AI。模型能力由服务商决定，语音转写不支持 Claude 原生协议。")
            }
        }
        .navigationTitle("按任务选模型")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AITaskRoutePicker: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let task: AITask

    var body: some View {
        AIRoutePickerList(config: appState.aiConfig,
                          selection: appState.aiConfig.taskRoutes[task.rawValue],
                          speechOnly: task == .speech) { route in
            var updated = appState.aiConfig
            updated.taskRoutes[task.rawValue] = route
            if appState.commitAIConfig(updated) { dismiss() }
        }
        .navigationTitle(task.title)
    }
}

struct AIGenerationSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var prefixDraft: String = ""

    private var trimmedPrefix: String {
        prefixDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section("生成设置") {
                HStack {
                    Text("温度")
                    Spacer()
                    Text(String(format: "%.1f", appState.aiConfig.temperature)).monospacedDigit()
                }
                Slider(value: $appState.aiConfig.temperature, in: 0...1.5, step: 0.1)
                Text("低温度更稳定，高温度更多样；部分模型会忽略这个参数。")
                    .font(.footnote).foregroundStyle(.secondary)
                Stepper("最大输出 \(appState.aiConfig.maxOutputTokens) Token",
                        value: $appState.aiConfig.maxOutputTokens, in: 256...16384, step: 256)
                Toggle("显示思考过程", isOn: $appState.aiConfig.showThinkingProcess)
            }
            Section {
                HStack(spacing: 8) {
                    TextField("@ai", text: $prefixDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: prefixDraft) { newValue in
                            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty {
                                appState.aiConfig.aiTriggerPrefix = clean
                            }
                        }
                    if appState.aiConfig.aiTriggerPrefix != "@ai" || prefixDraft != "@ai" {
                        Button("恢复 @ai") {
                            prefixDraft = "@ai"
                            appState.aiConfig.aiTriggerPrefix = "@ai"
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
                if trimmedPrefix.isEmpty {
                    Text("触发前缀不能为空，已保持上一个有效前缀（\(appState.aiConfig.aiTriggerPrefix)）。")
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.warning))
                }
            } header: {
                Text("键盘唤起")
            } footer: {
                Text("在任意输入框键入「\(appState.aiConfig.aiTriggerPrefix) + 指令」即可在顶栏一键唤起 AI。")
            }
        }
        .navigationTitle("生成设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            prefixDraft = appState.aiConfig.aiTriggerPrefix
        }
    }
}

/// 统一未配置 AI 提示横幅：在各 AI 工作室顶部提供清晰的引导与一键跳转配置，替代沉默置灰按钮。
struct LXAINeedsSetupBanner: View {
    @EnvironmentObject private var appState: AppState
    var featureName: String = "这项 AI 能力"

    var body: some View {
        if !appState.aiConfig.isConfigured {
            LXCard {
                HStack(alignment: .center, spacing: 12) {
                    LXIconTile(icon: "key.fill", tint: Color(Design.Palette.warning), size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("尚未配置 AI 服务")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("先在「助手 → AI 服务」添加密钥并启用模型，即可使用\(featureName)。")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("去配置") {
                        appState.revealAIServices = true
                        appState.requestedTab = 2
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: true))
                }
            }
        }
    }
}
