import SwiftUI
import SafariServices

/// 添加/编辑只改草稿，保存成功才更新全局配置。
struct AIServiceEditorView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let initial: AIProviderProfile?
    @State private var draft: AIProviderProfile
    @State private var keys: [String]
    @State private var budgetText: String
    @State private var hasSelectedPreset: Bool
    @State private var activateOnSave = true
    @State private var revealKeys = false
    @State private var showAdvanced = false
    @State private var showModels = false
    @State private var showHeaders = false
    @State private var showDiscard = false
    @State private var showDelete = false
    @State private var website: URL?
    @State private var errorMessage: String?
    @State private var connectionMessage: String?
    @State private var isChecking = false
    @State private var isFetching = false
    @State private var probeID = UUID()
    @State private var pasteID = 0
    @State private var pastedKey = ""
    @State private var networkTask: Task<Void, Never>?
    @ObservedObject private var balances = AIServiceBalanceStore.shared

    init(initial: AIProviderProfile? = nil) {
        self.initial = initial
        let empty = AIProviderProfile(name: "", provider: .openAICompatible, baseURL: "https://", model: "")
        _draft = State(initialValue: initial ?? empty)
        let savedKeys = initial?.apiKeys ?? []
        _keys = State(initialValue: savedKeys.isEmpty ? [""] : savedKeys)
        let budget = initial?.monthlyBudgetCNY ?? 0
        _budgetText = State(initialValue: budget > 0 ? Self.formatBudgetInput(budget) : "")
        _hasSelectedPreset = State(initialValue: initial != nil)
        _activateOnSave = State(initialValue: initial == nil)
    }

    private static func formatBudgetInput(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(format: "%.2f", value)
    }

    private static func parseBudgetInput(_ raw: String) -> Double {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "，", with: ".").replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty, let parsed = Double(cleaned) else { return 0 }
        return AIUsageBudget.sanitized(parsed)
    }

    private var serviceDraft: AIProviderProfile {
        var copy = draft
        copy.setAPIKeys(keys)
        copy.monthlyBudgetCNY = Self.parseBudgetInput(budgetText)
        return copy
    }

    private var validation: [String] {
        AIServiceValidator.issues(name: draft.name, baseURL: draft.baseURL, keys: keys, defaultModel: draft.model)
    }

    private var canConnect: Bool {
        validation.allSatisfy { $0 == AIServiceValidator.missingModel || $0 == AIServiceValidator.missingName }
    }

    private var isDirty: Bool {
        if let initial { return serviceDraft != initial }
        return hasSelectedPreset
    }

    var body: some View {
        NavigationStack {
            Group {
                if hasSelectedPreset { editorForm } else { providerList }
            }
            .navigationTitle(hasSelectedPreset ? (initial == nil ? "添加 AI 服务" : "编辑 AI 服务") : "选择服务商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { if isDirty { showDiscard = true } else { dismiss() } }
                }
                if hasSelectedPreset {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save() }.fontWeight(.semibold)
                            .disabled(!validation.isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(isDirty)
            .confirmationDialog("放弃未保存的修改？", isPresented: $showDiscard, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
            }
            .confirmationDialog("删除这个 AI 服务？", isPresented: $showDelete, titleVisibility: .visible) {
                Button("删除服务", role: .destructive) {
                    if appState.deleteAIService(id: draft.id) { dismiss() }
                    else { errorMessage = "删除未保存，请重试。" }
                }
            } message: { Text("Key 和模型配置将从 App 删除。没有共享目录时，需要重新交接给键盘；单独指定到这个服务的任务会跟随当前 AI。") }
            .sheet(isPresented: $showModels) {
                AIServiceModelBrowser(service: $draft)
            }
            .sheet(isPresented: $showHeaders) {
                AICustomHeadersSheet(headers: $draft.customHeaders) { connectionMessage = $0 }
            }
            .sheet(isPresented: Binding(get: { website != nil }, set: { if !$0 { website = nil } })) {
                if let website { LXSafariView(url: website) }
            }
            .onChange(of: draft.baseURL) { _ in invalidateConnection(clearCache: true) }
            .onChange(of: draft.provider) { _ in invalidateConnection(clearCache: true) }
            .onChange(of: keys) { _ in invalidateConnection(clearCache: true) }
            .onChange(of: draft.model) { _ in invalidateConnection(clearCache: false) }
            .onChange(of: draft.customHeaders) { _ in invalidateConnection(clearCache: true) }
            .task(id: pasteID) {
                guard pasteID > 0 else { return }
                await Task.yield()
                if canConnect { checkPastedKey() }
            }
            .onDisappear { networkTask?.cancel(); probeID = UUID() }
            .onAppear {
                if initial != nil { for key in serviceDraft.apiKeys { balances.refresh(serviceDraft, key: key) } }
            }
        }
    }

    private var providerList: some View {
        List {
            Section {
                Text("Key 在服务商的平台获取，灵犀不会向你收取模型费用。每家服务单独保存密钥，可随时切换。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(AIServicePreset.Category.allCases) { category in
                Section(category.title) {
                    ForEach(AIServicePreset.all.filter { $0.category == category }) { preset in
                        Button {
                            draft = preset.makeService(name: appState.aiConfig.uniqueServiceName(preset.title))
                            keys = [""]
                            hasSelectedPreset = true
                            showAdvanced = preset.category == .local
                        } label: {
                            HStack(spacing: 12) {
                                AIServiceIconView(service: preset.makeService(name: preset.title))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.title).foregroundStyle(Color(Design.Palette.ink))
                                    Text(preset.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
        }
    }

    private var editorForm: some View {
        Form {
            Section("服务") {
                TextField("名称，例如个人 DeepSeek", text: $draft.name)
                HStack {
                    AIServiceIconView(service: draft, size: 28)
                    Text(AIServicePreset.preset(id: draft.presetID)?.title ?? draft.provider.shortName)
                    Spacer()
                    Text(draft.provider.shortName).font(.caption).foregroundStyle(.secondary)
                }
            }
            keySection
            Section {
                TextField("https://api.example.com/v1", text: $draft.baseURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.subheadline.monospaced())
                if AIEndpointClassifier.isInsecureRemote(draft.baseURL) {
                    Label("公网 http:// 会被 iOS 安全策略直接拦截，请改用 https://（局域网 IP 仍支持 http://）。", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.red)
                }
                if AIEndpointClassifier.isLocal(draft.baseURL) {
                    Text("电脑上的本地模型请填电脑的局域网 IP，手机上的 localhost 不是电脑。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("接口地址") }
            Section("模型") {
                TextField("默认模型 ID", text: $draft.model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().font(.subheadline.monospaced())
                Button { showModels = true } label: {
                    HStack { Text("选择模型与显示名"); Spacer(); Text("\(draft.selectableModels.count) 个").foregroundStyle(.secondary) }
                }
                Button { fetchModels() } label: {
                    HStack { if isFetching { ProgressView() }; Text(isFetching ? "正在拉取…" : "从接口拉取模型列表") }
                }.disabled(!canConnect || isChecking || isFetching)
            }
            Section {
                Button { testAllKeys() } label: {
                    HStack { if isChecking { ProgressView() }; Label(isChecking ? "正在测试…" : "测试连接", systemImage: "network") }
                }.disabled(!canConnect || draft.model.isEmpty || isChecking || isFetching)
                if let connectionMessage { Text(connectionMessage).font(.footnote).foregroundStyle(.secondary) }
                if let errorMessage { Text(errorMessage).font(.footnote).foregroundStyle(.red) }
            } footer: {
                Text("测试会向你填写的接口发一条短请求，可能产生少量费用。只测试这条服务和当前 Key，不借用备用服务。")
            }
            Section {
                DisclosureGroup("高级设置", isExpanded: $showAdvanced) {
                    Picker("协议", selection: $draft.provider) {
                        ForEach(AIProvider.allCases) { provider in Text(provider.shortName).tag(provider) }
                    }
                    modelField("快速模型（可选）", text: $draft.fastModel)
                    modelField("深度模型（可选）", text: $draft.deepModel)
                    modelField("识图模型（可选）", text: $draft.visionModel)
                    modelField("语音转写模型（可选）", text: $draft.sttModel)
                    Picker("思考模式", selection: $draft.thinkingMode) {
                        ForEach(AIThinkingMode.allCases) { mode in Text(mode.displayName).tag(mode) }
                    }
                    Toggle("轮流使用多个 Key", isOn: $draft.rotateKeys)
                    HStack {
                        Text("每月预算")
                        Spacer()
                        TextField("不设", text: $budgetText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 110)
                            .accessibilityLabel("每月预算（单位元，留空表示不设）")
                        Text("元").foregroundStyle(.secondary)
                    }
                    Button("自定义 HTTP Headers（\(draft.customHeaders.count) 项）") { showHeaders = true }
                }
            }
            if initial == nil {
                Section { Toggle("保存后切换到这个服务", isOn: $activateOnSave) }
            } else {
                Section {
                    if appState.aiConfig.activeProfileID != draft.id {
                        Button("保存并设为当前 AI") { save(activate: true) }
                            .disabled(!validation.isEmpty)
                    }
                    Button("删除这个服务", role: .destructive) { showDelete = true }
                }
            }
            if !validation.isEmpty {
                Section { ForEach(validation, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) } }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var keySection: some View {
        Section {
            ForEach(Array(keys.enumerated()), id: \.offset) { index, key in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Group {
                            if revealKeys { TextField("API Key \(index + 1)", text: keyBinding(at: index)) }
                            else { SecureField("API Key \(index + 1)", text: keyBinding(at: index)) }
                        }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.subheadline.monospaced())
                        PasteButton(payloadType: String.self) { values in
                            guard keys.indices.contains(index), let key = values.first else { return }
                            keys[index] = key.trimmingCharacters(in: .whitespacesAndNewlines)
                            pastedKey = keys[index]
                            pasteID += 1
                        }.labelStyle(.iconOnly)
                        if keys.count > 1 {
                            Button(role: .destructive) { if keys.indices.contains(index) { keys.remove(at: index) } } label: {
                                Image(systemName: "minus.circle")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .accessibilityLabel("删除这个 Key")
                            }.buttonStyle(.borderless)
                        }
                    }
                    if let health = AIServiceHealthStore.lookup(in: appState.aiServiceHealth, serviceID: draft.id, key: key),
                       health.connectionID == AIServiceHealthStore.connectionID(for: serviceDraft) {
                        Label(health.message + (health.ok ? " · \(health.latencyMs) ms" : ""),
                              systemImage: health.ok ? "checkmark.circle" : "exclamationmark.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let balance = AIServiceBalanceStore.describe(balances.status(for: serviceDraft, key: key)) {
                        Label(balance, systemImage: "creditcard")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.vertical, 4)
            }
            Button("再添加一个 Key") { keys.append("") }
            Toggle("显示密钥", isOn: $revealKeys)
            if let raw = AIServicePreset.preset(id: draft.presetID)?.keyURL,
               let url = URL(string: raw), !raw.isEmpty {
                Button { website = url } label: { Label("去哪里获取 Key", systemImage: "arrow.up.right.square") }
            }
        } header: { Text("API 密钥") } footer: {
            Text("密钥保存在本机，不随普通云同步上传。个人签名隔离时，通过限时配置交接传给键盘。")
        }
    }

    private func keyBinding(at index: Int) -> Binding<String> {
        Binding(get: { keys.indices.contains(index) ? keys[index] : "" },
                set: { value in if keys.indices.contains(index) { keys[index] = value } })
    }

    private func checkPastedKey() {
        networkTask?.cancel()
        let snapshot = serviceDraft
        let testKey = pastedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var fetchSnapshot = snapshot
        fetchSnapshot.setAPIKeys(testKey.isEmpty ? [] : [testKey])
        let batch = UUID()
        probeID = batch
        isFetching = true
        errorMessage = nil
        networkTask = Task { @MainActor in
            var models: [AIModelInfo] = []
            var fetchError: String?
            do { models = try await appState.fetchModels(for: fetchSnapshot) }
            catch { fetchError = AIServiceErrorText.reason(for: error) }
            guard !Task.isCancelled, probeID == batch else { return }
            draft.fetchedModels = models
            isFetching = false
            if snapshot.model.isEmpty {
                connectionMessage = models.isEmpty ? "未拉到模型，请手动填写模型 ID。" : "已拉取 \(models.count) 个模型，请选择默认模型后测试。"
                return
            }
            isChecking = true
            let result = await appState.testAIService(snapshot, key: testKey)
            guard !Task.isCancelled, probeID == batch else { return }
            connectionMessage = "连接：" + result.message + " · \(models.count) 个远端模型"
            if let fetchError { errorMessage = "模型列表：" + fetchError + "；可以手动填写。" }
            isChecking = false
            balances.refresh(snapshot, key: testKey)
        }
    }

    private func modelField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text).textInputAutocapitalization(.never).autocorrectionDisabled()
            .font(.footnote.monospaced())
    }

    private func invalidateConnection(clearCache: Bool) {
        networkTask?.cancel()
        probeID = UUID()
        isChecking = false
        isFetching = false
        connectionMessage = nil
        if clearCache { draft.fetchedModels = [] }
    }

    private func fetchModels() {
        let snapshot = serviceDraft
        let batch = UUID()
        probeID = batch
        isFetching = true
        errorMessage = nil
        networkTask = Task { @MainActor in
            do {
                let models = try await appState.fetchModels(for: snapshot)
                guard !Task.isCancelled, probeID == batch else { return }
                draft.fetchedModels = models
                connectionMessage = "已拉取 \(models.count) 个模型，点「选择模型」勾选。"
                showModels = true
            } catch {
                guard !Task.isCancelled, probeID == batch else { return }
                errorMessage = AIServiceErrorText.reason(for: error) + "；也可以手动填写模型 ID。"
            }
            if probeID == batch { isFetching = false }
        }
    }

    private func testAllKeys() {
        let snapshot = serviceDraft
        let batch = UUID()
        probeID = batch
        isChecking = true
        errorMessage = nil
        networkTask = Task { @MainActor in
            let testKeys = snapshot.apiKeys.isEmpty ? [""] : snapshot.apiKeys
            var good = 0
            for key in testKeys {
                guard !Task.isCancelled, probeID == batch else { return }
                let result = await appState.testAIService(snapshot, key: key)
                guard !Task.isCancelled, probeID == batch else { return }
                if result.ok { good += 1 }
            }
            connectionMessage = "\(good)/\(testKeys.count) 个 Key 测试可用。结果仅代表本次连接。"
            isChecking = false
            for key in snapshot.apiKeys { balances.refresh(snapshot, key: key) }
        }
    }

    private func save(activate: Bool? = nil) {
        guard validation.isEmpty else { return }
        let shouldActivate = activate ?? activateOnSave
        var updated = appState.aiConfig
        var saved = serviceDraft
        saved.name = saved.name.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.baseURL = saved.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.model = saved.model.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.monthlyBudgetCNY = Self.parseBudgetInput(budgetText)
        if !saved.enabledModels.contains(saved.model) { saved.enabledModels.insert(saved.model, at: 0) }
        if initial == nil { updated.addService(saved, activate: shouldActivate) }
        else {
            guard updated.updateService(saved) else { errorMessage = "这个服务已被删除，请取消后重新添加。"; return }
            if shouldActivate { updated.activateService(id: saved.id) }
        }
        if appState.commitAIConfig(updated) { dismiss() }
        else { errorMessage = "保存失败，填写内容仍在。检查可用空间后重试。" }
    }
}

private struct LXSafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
