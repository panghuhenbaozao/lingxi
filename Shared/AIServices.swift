import Foundation

// MARK: - 服务：多个 Key 与模型显示名

extension AIProviderProfile {
    /// 全部 Key（第一个兼容旧版本写在 apiKey），已去掉空白和空值
    var apiKeys: [String] {
        var seen = Set<String>()
        return ([apiKey] + additionalAPIKeys)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    mutating func setAPIKeys(_ keys: [String]) {
        var seen = Set<String>()
        let clean = keys
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        apiKey = clean.first ?? ""
        additionalAPIKeys = Array(clean.dropFirst())
    }

    /// 切换列表里能选的模型：勾选的模型，默认模型一定在内
    var selectableModels: [String] {
        var seen = Set<String>()
        var ids = enabledModels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let current = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty && !ids.contains(current) { ids.insert(current, at: 0) }
        return ids
    }

    func displayName(forModel id: String) -> String {
        let alias = modelAliases[id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alias.isEmpty ? id : alias
    }
}

// MARK: - 服务列表：读取、增删改、写回与迁移

extension AIConfig {
    var activeService: AIProviderProfile? {
        guard let activeID = activeProfileID else { return nil }
        return profiles.first(where: { $0.id == activeID })
    }

    var activeServiceName: String { activeService?.name ?? provider.shortName }

    func service(id: String) -> AIProviderProfile? {
        profiles.first(where: { $0.id == id })
    }

    /// 快捷指令按名称找服务：先精确匹配，再按包含匹配
    func service(matchingName raw: String) -> AIProviderProfile? {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return nil }
        if let exact = profiles.first(where: { $0.name.lowercased() == query }) { return exact }
        return profiles.first(where: { $0.name.lowercased().contains(query) })
    }

    func displayName(forModel id: String, serviceID: String? = nil) -> String {
        guard let targetID = serviceID ?? activeProfileID, let match = service(id: targetID) else { return id }
        return match.displayName(forModel: id)
    }

    /// 当前服务的全部 Key，工作副本里正在用的排第一
    var activeServiceKeys: [String] {
        let working = activeAPIKey
        guard let stored = activeService,
              stored.provider == provider,
              Self.normalizedServiceURL(stored.baseURL) == Self.normalizedServiceURL(activeBaseURL),
              stored.apiKeys.contains(working) || (working.isEmpty && stored.apiKeys.isEmpty) else {
            return working.isEmpty ? [] : [working]
        }
        var keys = stored.apiKeys
        if !working.isEmpty {
            keys.removeAll { $0 == working }
            keys.insert(working, at: 0)
        }
        return keys
    }

    /// 只换了 Key 的副本，用于同一服务依次尝试多个 Key
    func withAPIKey(_ key: String) -> AIConfig {
        var copy = self
        switch provider {
        case .gemini: copy.geminiAPIKey = key
        case .openAICompatible: copy.openAIAPIKey = key
        case .anthropic: copy.anthropicAPIKey = key
        }
        return copy
    }

    func uniqueServiceName(_ base: String, excludingID: String? = nil) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = trimmed.isEmpty ? "AI 服务" : trimmed
        let taken = Set(profiles.filter { $0.id != excludingID }.map(\.name))
        guard taken.contains(root) else { return root }
        var index = 2
        while taken.contains("\(root) \(index)") { index += 1 }
        return "\(root) \(index)"
    }

    /// 新服务追加到末尾；第一个服务一定设为当前
    mutating func addService(_ service: AIProviderProfile, activate: Bool) {
        syncActiveServiceFromWorkingCopy()
        var added = service
        if profiles.contains(where: { $0.id == added.id }) { added.id = UUID().uuidString }
        profiles.append(added)
        if activate || activeProfileID == nil { activateProfile(added) }
    }

    @discardableResult
    mutating func updateService(_ service: AIProviderProfile) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == service.id }) else { return false }
        profiles[index] = service
        if activeProfileID == service.id { activateProfile(service) }
        return true
    }

    @discardableResult
    mutating func activateService(id: String) -> Bool {
        guard service(id: id) != nil else { return false }
        syncActiveServiceFromWorkingCopy()
        guard let target = service(id: id) else { return false }
        activateProfile(target)
        return true
    }

    /// 删除当前服务时切到下一个，没有下一个就切到上一个；删光后清空连接
    @discardableResult
    mutating func deleteService(id: String) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return false }
        let wasActive = activeProfileID == id
        profiles.remove(at: index)
        if failoverProfileID == id { failoverProfileID = nil }
        guard wasActive else { return true }
        if profiles.isEmpty {
            clearWorkingConnection()
        } else {
            activateProfile(profiles[min(index, profiles.count - 1)])
        }
        return true
    }

    mutating func clearWorkingConnection() {
        activeProfileID = nil
        geminiAPIKey = ""
        openAIAPIKey = ""
        anthropicAPIKey = ""
        geminiBaseURL = Self.defaultGeminiBaseURL
        openAIBaseURL = "https://api.deepseek.com/v1"
        anthropicBaseURL = Self.defaultAnthropicBaseURL
        fastModel = ""
        deepModel = ""
        visionModel = ""
        sttModel = ""
        customHeaders = [:]
        fetchedModels = []
        fetchedModelsSourceKey = ""
        failoverProfileID = nil
    }

    /// 工作副本里当前协议的模型字段（不带默认值兜底）
    var workingModelField: String {
        switch provider {
        case .gemini: return geminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .openAICompatible: return openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .anthropic: return anthropicModel.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 把工作副本里的模型和参数写回当前服务。地址和 Key 平时只在服务编辑页改，只有迁移时一起写回。
    mutating func syncActiveServiceFromWorkingCopy(includeConnection: Bool = false) {
        guard let activeID = activeProfileID,
              let index = profiles.firstIndex(where: { $0.id == activeID }),
              profiles[index].provider == provider else { return }
        var updated = profiles[index]
        if includeConnection {
            updated.baseURL = activeBaseURL
            let workingKey = activeAPIKey
            if !workingKey.isEmpty && updated.apiKeys.first != workingKey {
                updated.setAPIKeys([workingKey] + updated.additionalAPIKeys)
            }
        }
        let currentModel = workingModelField
        if !currentModel.isEmpty { updated.model = currentModel }
        updated.fastModel = fastModel
        updated.deepModel = deepModel
        updated.visionModel = visionModel
        updated.sttModel = sttModel
        updated.thinkingMode = thinkingMode
        updated.thinkingBudget = thinkingBudget
        updated.customHeaders = customHeaders
        if !fetchedModels.isEmpty,
           fetchedModelsSourceKey.isEmpty || fetchedModelsSourceKey == currentModelsSourceKey {
            updated.fetchedModels = fetchedModels
        }
        if !updated.model.isEmpty && !updated.enabledModels.contains(updated.model) {
            updated.enabledModels.append(updated.model)
        }
        if updated != profiles[index] { profiles[index] = updated }
    }

    /// 旧版本把配置直接存在按协议分开的字段里。读到旧数据时整理成服务列表；执行多次结果不变。
    @discardableResult
    mutating func migrateServicesIfNeeded() -> Bool {
        guard servicesSchemaVersion < Self.currentServicesSchemaVersion else { return false }
        servicesSchemaVersion = Self.currentServicesSchemaVersion

        // 1. 当前档案不存在或协议对不上，视为没有当前服务；对得上就用工作副本写回
        if let activeID = activeProfileID {
            if service(id: activeID)?.provider == provider {
                syncActiveServiceFromWorkingCopy(includeConnection: true)
            } else {
                activeProfileID = nil
            }
        }

        // 2. 没有当前服务但工作副本能用：沿用相同的服务，没有就新建
        if activeProfileID == nil && isConfigured {
            let workingKey = activeAPIKey
            let workingURL = Self.normalizedServiceURL(activeBaseURL)
            if let match = profiles.first(where: {
                $0.provider == provider && Self.normalizedServiceURL($0.baseURL) == workingURL
                    && ($0.apiKeys.contains(workingKey) || (workingKey.isEmpty && $0.apiKeys.isEmpty))
            }) {
                activeProfileID = match.id
            } else {
                let created = makeLegacyService(provider: provider, baseURL: activeBaseURL, key: workingKey, model: activeModelName)
                profiles.append(created)
                activeProfileID = created.id
            }
            syncActiveServiceFromWorkingCopy(includeConnection: true)
        }

        // 3. 其他协议字段里还留着的 Key 各建一个服务
        let activeProvider: AIProvider? = activeProfileID == nil ? nil : provider
        for other in AIProvider.allCases where other != activeProvider {
            let key = legacyKey(for: other)
            guard !key.isEmpty else { continue }
            let url = legacyBaseURL(for: other)
            let normalized = Self.normalizedServiceURL(url)
            let exists = profiles.contains(where: {
                $0.provider == other && Self.normalizedServiceURL($0.baseURL) == normalized && $0.apiKeys.contains(key)
            })
            if !exists {
                profiles.append(makeLegacyService(provider: other, baseURL: url, key: key, model: legacyModel(for: other)))
            }
        }

        // 4. 有服务就一定有当前服务；工作副本只留当前服务的 Key
        if let current = activeService {
            activateProfile(current)
        } else if let first = profiles.first {
            activateProfile(first)
        }
        return true
    }

    static func normalizedServiceURL(_ raw: String) -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    private func legacyKey(for target: AIProvider) -> String {
        switch target {
        case .gemini: return geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .openAICompatible: return openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .anthropic: return anthropicAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func legacyBaseURL(for target: AIProvider) -> String {
        switch target {
        case .gemini:
            let url = geminiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            return url.isEmpty ? Self.defaultGeminiBaseURL : url
        case .openAICompatible:
            return openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        case .anthropic:
            let url = anthropicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            return url.isEmpty ? Self.defaultAnthropicBaseURL : url
        }
    }

    private func legacyModel(for target: AIProvider) -> String {
        switch target {
        case .gemini:
            let name = geminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? GeminiModelOption.flash25.rawValue : name
        case .openAICompatible:
            let name = openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "deepseek-chat" : name
        case .anthropic:
            let name = anthropicModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? Self.defaultAnthropicModel : name
        }
    }

    /// id 固定为 legacy-<协议>，App 和键盘同时迁移时得到相同结果
    private func makeLegacyService(provider target: AIProvider, baseURL: String, key: String, model: String) -> AIProviderProfile {
        let baseID = "legacy-\(target.rawValue)"
        var newID = baseID
        var suffix = 2
        while profiles.contains(where: { $0.id == newID }) {
            newID = "\(baseID)-\(suffix)"
            suffix += 1
        }
        let preset = AIServicePreset.matching(provider: target, baseURL: baseURL)
        var created = AIProviderProfile(
            id: newID,
            name: uniqueServiceName(preset?.title ?? target.shortName),
            provider: target,
            baseURL: baseURL,
            apiKey: key,
            model: model
        )
        created.presetID = preset?.id ?? ""
        if !model.isEmpty { created.enabledModels = [model] }
        return created
    }
}

// MARK: - 地址判断

enum AIEndpointClassifier {
    static func host(of raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed), let host = components.host, !host.isEmpty else { return nil }
        return host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    /// 本机、局域网私有网段或 .local 主机名；只有这些地址可以不填 Key
    static func isLocal(_ raw: String) -> Bool {
        guard let host = host(of: raw) else { return false }
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".")
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 4, numbers.count == 4, numbers.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (numbers[0], numbers[1]) {
        case (127, _), (10, _), (192, 168):
            return true
        case (172, let second) where (16...31).contains(second):
            return true
        default:
            return false
        }
    }

    /// 不加密的远程地址：Key 和内容会明文传输
    static func isInsecureRemote(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://") && !isLocal(raw)
    }
}

// MARK: - 表单校验与错误原因

enum AIServiceValidator {
    static let missingName = "请填写名称"
    static let invalidAddress = "地址需要以 https://（局域网可用 http://）开头，并包含主机名"
    static let insecureRemoteAddress = "公网接口必须使用 https://（iOS 会阻止明文 http://；局域网/本机仍支持 http://）"
    static let missingKey = "至少填写一个 API Key（局域网地址可以不填）"
    static let missingModel = "请选择或填写默认模型"

    static func issues(name: String, baseURL: String, keys: [String], defaultModel: String) -> [String] {
        var found: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { found.append(missingName) }
        let lower = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        if !hasScheme || AIEndpointClassifier.host(of: baseURL) == nil {
            found.append(invalidAddress)
        } else if AIEndpointClassifier.isInsecureRemote(baseURL) {
            found.append(insecureRemoteAddress)
        }
        let hasKey = keys.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !hasKey && !AIEndpointClassifier.isLocal(baseURL) { found.append(missingKey) }
        if defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { found.append(missingModel) }
        return found
    }
}

enum AIServiceErrorText {
    /// 测试结果和服务行里显示的一句话原因
    static func reason(for error: Error) -> String {
        if let clientError = error as? AIClientError {
            switch clientError {
            case .missingAPIKey: return "还没有填写 Key"
            case .invalidEndpoint: return "地址格式不对"
            case .insecureEndpoint: return "公网接口必须使用 https://"
            case .emptyResponse: return "模型没有返回内容"
            case .httpError(let code, _):
                switch code {
                case 401: return "Key 无效"
                case 402: return "余额不足"
                case 403: return "没有权限或余额不足"
                case 404: return "地址不对或模型不存在"
                case 429: return "被限流或额度用完"
                case 500...599: return "服务暂时不可用"
                default: return "请求失败（\(code)）"
                }
            }
        }
        if error is URLError { return "网络不通" }
        return "连接未完成，请检查接口设置"
    }
}

// MARK: - 模型分类（编辑页按类型分组）

enum AIModelKind: String, CaseIterable, Identifiable {
    case chat
    case thinking
    case vision
    case speech
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: return "对话"
        case .thinking: return "深度思考"
        case .vision: return "识图"
        case .speech: return "语音转写"
        case .other: return "其他"
        }
    }

    static func of(_ model: AIModelInfo, provider: AIProvider) -> AIModelKind {
        let lower = model.id.lowercased()
        if ["whisper", "sensevoice", "paraformer", "transcribe", "-asr"].contains(where: { lower.contains($0) }) { return .speech }
        if !model.isChatModel { return .other }
        if model.supportsThinking || AIClient.modelLikelySupportsThinking(model.id) { return .thinking }
        if ScreenshotOCRService.modelLikelySupportsVision(modelID: model.id, provider: provider) { return .vision }
        return .chat
    }
}

// MARK: - 多个 Key 的使用顺序

/// 按顺序用 Key；开了「轮流使用」时每次请求从下一个开始。位置只记在当前进程内存里，不写盘。
enum AIKeyRotation {
    private static let lock = NSLock()
    private static var cursors: [String: Int] = [:]

    static func orderedKeys(for config: AIConfig, featureTag: String) -> [String] {
        if featureTag == AITaskRouter.connectivityTestTag { return [config.activeAPIKey] }
        let keys = config.activeServiceKeys
        guard !keys.isEmpty else { return [config.activeAPIKey] }
        guard keys.count > 1, let service = config.activeService, service.rotateKeys else { return keys }
        lock.lock()
        let start = (cursors[service.id] ?? 0) % keys.count
        cursors[service.id] = start + 1
        lock.unlock()
        return Array(keys[start...]) + Array(keys[..<start])
    }

    static func resetForTesting() {
        lock.lock()
        cursors = [:]
        lock.unlock()
    }
}

/// 只在没有收到任何输出、不是连通性测试时，才允许尝试同服务的下一个 Key。
enum AIRequestRetryPolicy {
    static func canTryNextKey(error: Error, receivedOutput: Bool, attempt: Int, keyCount: Int, featureTag: String) -> Bool {
        !receivedOutput && featureTag != AITaskRouter.connectivityTestTag
            && attempt + 1 < keyCount && AIClient.isKeyLevelFailure(error)
    }
}
