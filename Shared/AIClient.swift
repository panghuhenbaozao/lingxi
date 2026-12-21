import Foundation
/// 零第三方依赖的全能流式 AI 客户端：
/// - 支持 Google Gemini（Interactions API + 自动降级兼容中转站 generateContent SSE）
/// - 支持 OpenAI 兼容全生态（DeepSeek / Qwen / OpenRouter / SiliconFlow / Ollama / 自定义中转）
/// - 支持动态拉取远端模型列表 (`fetchModels`) 与全协议思考模式 (`AIThinkingMode`)。
final class AIClient {
    /// 进程级共享连接池：彻底消除 SwiftUI 视图重绘与键盘扩展内频繁实例化 `AIClient` 造成的 `URLSession` 内存泄漏，
    /// 并自动复用 HTTP/2 与 TLS 会话以降低连续 AI 请求的首字延迟（TTFT）。
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 180
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private let timeout: TimeInterval
    var session: URLSession { Self.sharedSession }

    init(timeout: TimeInterval = 40) {
        self.timeout = max(5, timeout)
    }

    func makeRequest(url: URL, method: String = "POST") -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = method
        req.assumesHTTP3Capable = false
        return req
    }

    func performDataRequest(_ request: URLRequest, category: NetworkAuditCategory = .ai) async throws -> (Data, URLResponse) {
        NetworkAuditTracker.record(category)
        return try await session.data(for: request)
    }

    func performBytesRequest(_ request: URLRequest, category: NetworkAuditCategory = .ai) async throws -> (URLSession.AsyncBytes, URLResponse) {
        NetworkAuditTracker.record(category)
        return try await session.bytes(for: request)
    }

    // MARK: - 统一流式推理（分离思考过程与纯净正文，支持单轮与多轮对话）

    func streamEvents(
        prompt: String,
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "ai_assistant",
        preferFast: Bool = false,
        preferDeep: Bool = false,
        modelOverride: String? = nil,
        thinkingOverride: AIThinkingMode? = nil,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true,
        routeOverride: AIRoute? = nil,
        onRoute: ((AIRouteReport) -> Void)? = nil,
        onLedger: ((AIUsageLedgerEntry) -> Void)? = nil
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        streamConversationEvents(
            turns: [AIChatTurn(role: "user", content: prompt)],
            systemInstruction: systemInstruction,
            config: config,
            featureTag: featureTag,
            preferFast: preferFast,
            preferDeep: preferDeep,
            modelOverride: modelOverride,
            thinkingOverride: thinkingOverride,
            allowMarkdown: allowMarkdown,
            includePersonalContext: includePersonalContext,
            routeOverride: routeOverride,
            onRoute: onRoute,
            onLedger: onLedger
        )
    }

    /// 多轮流式推理入口：先按任务分配选出服务和模型，再交给底层请求。
    func streamConversationEvents(
        turns: [AIChatTurn],
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "ai_assistant",
        preferFast: Bool = false,
        preferDeep: Bool = false,
        modelOverride: String? = nil,
        thinkingOverride: AIThinkingMode? = nil,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true,
        routeOverride: AIRoute? = nil,
        onRoute: ((AIRouteReport) -> Void)? = nil,
        onLedger: ((AIUsageLedgerEntry) -> Void)? = nil
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let resolution = AITaskRouter.resolve(
            config: config,
            task: AITaskRouter.task(forFeatureTag: featureTag),
            preferDeep: preferDeep,
            override: routeOverride
        )
        return streamConversationEventsRouted(
            turns: turns,
            systemInstruction: systemInstruction,
            config: resolution.config,
            featureTag: featureTag,
            preferFast: preferFast,
            preferDeep: preferDeep,
            modelOverride: modelOverride ?? resolution.model,
            thinkingOverride: thinkingOverride,
            allowMarkdown: allowMarkdown,
            includePersonalContext: includePersonalContext,
            onRoute: onRoute,
            onLedger: onLedger
        )
    }

    /// 多轮流式推理（App 写作工作台与单轮技能共用底座，自动采集真实 Token 账本）。
    private func streamConversationEventsRouted(
        turns: [AIChatTurn],
        systemInstruction: String,
        config: AIConfig,
        featureTag: String,
        preferFast: Bool,
        preferDeep: Bool,
        modelOverride: String?,
        thinkingOverride: AIThinkingMode?,
        allowMarkdown: Bool,
        includePersonalContext: Bool,
        onRoute: ((AIRouteReport) -> Void)?,
        onLedger: ((AIUsageLedgerEntry) -> Void)?
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let startTime = Date()
                var firstTokenAt: Date?
                var answerChars = 0
                var receivedOutput = false
                var thoughtChars = 0
                var reportedUsage = AITokenUsage()
                let effectiveThinking = thinkingOverride ?? config.thinkingMode
                let chosenModel: String
                if let override = modelOverride, !override.isEmpty {
                    chosenModel = override
                } else {
                    chosenModel = config.resolvedModel(preferFast: preferFast, preferDeep: preferDeep)
                }
                let cleanedTurns = turns.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                let totalInputChars = cleanedTurns.reduce(0) { $0 + $1.content.count }
                let isIncognito = LingxiSettings.load().incognitoModeEnabled

                // 先合并系统提示（人设/知识卡/习惯/记忆/Obsidian/位置；无痕模式自动不注入），
                // 再对完整出网文本载荷统一脱敏：turns 与 system prompt 共享同一套占位符映射，避免冲突。
                let prepared = Self.prepareTextPayload(
                    turns: cleanedTurns,
                    systemInstruction: systemInstruction,
                    config: config,
                    allowMarkdown: allowMarkdown,
                    includePersonalContext: includePersonalContext
                )
                let shieldedTurns = prepared.turns
                let shieldedSystemBase = prepared.systemPrompt
                let shieldMapping = prepared.mapping
                let shieldCategories = prepared.hits.map(\.category)
                let personalContextIncluded = prepared.personalContextIncluded
                let fallbackPrompt = shieldedTurns.last?.content ?? ""
                let shouldRestore = config.privacyShieldEnabled && config.privacyAutoRestore && !shieldMapping.isEmpty
                var answerRestorer = AIPrivacyShield.StreamingRestoreBuffer(mapping: shouldRestore ? shieldMapping : [:])
                var thoughtRestorer = AIPrivacyShield.StreamingRestoreBuffer(mapping: shouldRestore ? shieldMapping : [:])

                let trackingYield: (AIStreamChunk) -> Void = { chunk in
                    if firstTokenAt == nil { firstTokenAt = Date() }
                    switch chunk {
                    case .thought(let t):
                        if !t.isEmpty { receivedOutput = true }
                        let restored = shouldRestore ? thoughtRestorer.push(t) : t
                        guard !restored.isEmpty else { return }
                        thoughtChars += restored.count
                        continuation.yield(.thought(restored))
                    case .answer(let a):
                        if !a.isEmpty { receivedOutput = true }
                        let restored = shouldRestore ? answerRestorer.push(a) : a
                        guard !restored.isEmpty else { return }
                        answerChars += restored.count
                        continuation.yield(.answer(restored))
                    }
                }

                let usageCollector: (AITokenUsage) -> Void = { u in
                    if let p = u.promptTokens { reportedUsage.promptTokens = p }
                    if let c = u.completionTokens { reportedUsage.completionTokens = c }
                    if let r = u.reasoningTokens { reportedUsage.reasoningTokens = r }
                }

                var activeProviderRaw = config.provider.rawValue
                var activeModelUsed = chosenModel
                var activeServiceID = config.activeProfileID
                var activeServiceName = config.activeServiceName

                func dispatchProvider(cfg: AIConfig, model: String, sysPrompt: String) async throws {
                    switch cfg.provider {
                    case .gemini:
                        try await self.streamGeminiWithFallback(
                            prompt: fallbackPrompt,
                            turns: shieldedTurns,
                            systemInstruction: sysPrompt,
                            model: model,
                            thinkingMode: thinkingOverride ?? cfg.thinkingMode,
                            config: cfg,
                            onUsage: usageCollector,
                            yield: trackingYield
                        )
                    case .openAICompatible:
                        try await self.streamOpenAICompatible(
                            prompt: fallbackPrompt,
                            turns: shieldedTurns,
                            systemInstruction: sysPrompt,
                            model: model,
                            thinkingMode: thinkingOverride ?? cfg.thinkingMode,
                            config: cfg,
                            onUsage: usageCollector,
                            yield: trackingYield
                        )
                    case .anthropic:
                        try await self.streamAnthropicWithFallback(
                            prompt: fallbackPrompt,
                            turns: shieldedTurns,
                            systemInstruction: sysPrompt,
                            model: model,
                            thinkingMode: thinkingOverride ?? cfg.thinkingMode,
                            config: cfg,
                            onUsage: usageCollector,
                            yield: trackingYield
                        )
                    }
                }

                func report(_ cfg: AIConfig, model: String, notice: String?) {
                    onRoute?(AIRouteReport(serviceID: cfg.activeProfileID, serviceName: cfg.activeServiceName, model: model, notice: notice))
                }

                var auditedEndpointKeys = Set<String>()
                func recordOutboundAudit(for cfg: AIConfig) {
                    let endpointKey = "\(cfg.provider.rawValue)|\(cfg.activeBaseURL)"
                    guard auditedEndpointKeys.insert(endpointKey).inserted else { return }
                    OutboundPrivacyAuditTrail.record(
                        endpointURL: cfg.activeBaseURL,
                        featureTag: featureTag,
                        shieldEnabled: config.privacyShieldEnabled,
                        redactedCategories: shieldCategories,
                        sanitizedText: fallbackPrompt,
                        isIncognito: isIncognito,
                        customTerms: config.privacyCustomTerms,
                        payloadScope: .text,
                        textRedacted: config.privacyShieldEnabled,
                        imageUnredacted: false,
                        audioUnredacted: false,
                        personalContextIncluded: personalContextIncluded
                    )
                }

                /// 同一服务的 Key 依次尝试：还没输出正文、且是 Key 本身的问题时才换下一个
                func dispatchWithKeys(cfg: AIConfig, model: String, sysPrompt: String) async throws {
                    recordOutboundAudit(for: cfg)
                    let keys = AIKeyRotation.orderedKeys(for: cfg, featureTag: featureTag)
                    for (index, key) in keys.enumerated() {
                        do {
                            try await dispatchProvider(cfg: cfg.withAPIKey(key), model: model, sysPrompt: sysPrompt)
                            return
                        } catch {
                            guard AIRequestRetryPolicy.canTryNextKey(error: error, receivedOutput: receivedOutput, attempt: index, keyCount: keys.count, featureTag: featureTag) else { throw error }
                            report(cfg, model: model, notice: "已换用第 \(index + 2) 个 Key")
                        }
                    }
                }

                /// 中途停止或流中断时，已生成的正文/思考同样会消耗 Token：按已生成部分记一笔账，避免用量与预算偏低。
                func recordPartialUsageIfNeeded() {
                    guard answerChars > 0 || thoughtChars > 0 else { return }
                    let now = Date()
                    let totalMs = max(10, Int(now.timeIntervalSince(startTime) * 1000))
                    let ttftMs = max(10, Int((firstTokenAt ?? now).timeIntervalSince(startTime) * 1000))
                    let entry = AIUsageLedgerEntry(
                        provider: activeProviderRaw,
                        model: activeModelUsed,
                        feature: featureTag,
                        thinkingMode: effectiveThinking.rawValue,
                        ttftMs: ttftMs,
                        totalMs: totalMs,
                        inputChars: totalInputChars,
                        outputChars: answerChars,
                        thoughtChars: thoughtChars,
                        promptTokens: reportedUsage.promptTokens,
                        completionTokens: reportedUsage.completionTokens,
                        reasoningTokens: reportedUsage.reasoningTokens,
                        serviceID: activeServiceID,
                        serviceName: activeServiceName
                    )
                    AIUsageLedgerStore.append(entry)
                    onLedger?(entry)
                }

                do {
                    guard config.isConfigured else {
                        throw AIClientError.missingAPIKey
                    }
                    guard !shieldedTurns.isEmpty else {
                        throw AIClientError.emptyResponse
                    }
                    var finalSystem = shieldedSystemBase
                    if !shieldMapping.isEmpty {
                        finalSystem += AIPrivacyShield.systemConstraint(style: config.privacyMaskingStyle, mapping: shieldMapping)
                    }

                    report(config, model: chosenModel, notice: nil)
                    do {
                        try await dispatchWithKeys(cfg: config, model: chosenModel, sysPrompt: finalSystem)
                    } catch {
                        // 生产级自动容灾切换：仅在尚未输出正文且遇到 402/429/5xx/网络超时时无缝切备用渠道档案
                        if !receivedOutput,
                           Self.shouldTriggerFailover(for: error, featureTag: featureTag),
                           let backup = config.resolvedFailoverConfig() {
                            if shouldRestore {
                                answerRestorer = AIPrivacyShield.StreamingRestoreBuffer(mapping: shieldMapping)
                                thoughtRestorer = AIPrivacyShield.StreamingRestoreBuffer(mapping: shieldMapping)
                            }
                            let backupModel = backup.config.resolvedModel(preferFast: preferFast, preferDeep: preferDeep)
                            activeProviderRaw = backup.config.provider.rawValue
                            activeServiceID = backup.config.activeProfileID
                            activeServiceName = backup.config.activeServiceName
                            activeModelUsed = backupModel
                            report(backup.config, model: backupModel, notice: "已改用 \(backup.profileName)")
                            try await dispatchWithKeys(cfg: backup.config, model: backupModel, sysPrompt: finalSystem)
                        } else {
                            throw error
                        }
                    }

                    if shouldRestore {
                        let tailThought = thoughtRestorer.finish()
                        if !tailThought.isEmpty {
                            thoughtChars += tailThought.count
                            continuation.yield(.thought(tailThought))
                        }
                        let tailAnswer = answerRestorer.finish()
                        if !tailAnswer.isEmpty {
                            answerChars += tailAnswer.count
                            continuation.yield(.answer(tailAnswer))
                        }
                    }

                    let now = Date()
                    let totalMs = max(10, Int(now.timeIntervalSince(startTime) * 1000))
                    let ttftMs = max(10, Int((firstTokenAt ?? now).timeIntervalSince(startTime) * 1000))
                    let settings = LingxiSettings.load()
                    if PrivacyGate.allows(
                        .recordAIUsage,
                        in: PrivacyContext(
                            isFullAccess: true,
                            isIncognito: settings.incognitoModeEnabled,
                            isTypingStatsEnabled: settings.typingStatsEnabled,
                            isAIConfigured: true
                        )
                    ) {
                        _ = TypingHabitTracker.shared.recordAIUsage(
                            AIAPIUsagePayload(
                                feature: featureTag,
                                provider: activeProviderRaw,
                                targetLang: settings.translateTargetLang,
                                formalTone: settings.translateFormalTone,
                                inputChars: totalInputChars,
                                outputChars: max(1, answerChars),
                                latencyMs: totalMs
                            )
                        )
                    }
                    let ledgerEntry = AIUsageLedgerEntry(
                        provider: activeProviderRaw,
                        model: activeModelUsed,
                        feature: featureTag,
                        thinkingMode: effectiveThinking.rawValue,
                        ttftMs: ttftMs,
                        totalMs: totalMs,
                        inputChars: totalInputChars,
                        outputChars: answerChars,
                        thoughtChars: thoughtChars,
                        promptTokens: reportedUsage.promptTokens,
                        completionTokens: reportedUsage.completionTokens,
                        reasoningTokens: reportedUsage.reasoningTokens,
                        serviceID: activeServiceID,
                        serviceName: activeServiceName
                    )
                    AIUsageLedgerStore.append(ledgerEntry)
                    onLedger?(ledgerEntry)
                    continuation.finish()
                } catch is CancellationError {
                    recordPartialUsageIfNeeded()
                    continuation.finish()
                } catch {
                    recordPartialUsageIfNeeded()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// 向后兼容纯正文流（自动剥离思考过程与 `<think>` 标签，严防思考草稿被直接插入宿主输入框）。
    func streamText(
        prompt: String,
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "ai_assistant",
        preferFast: Bool = false,
        preferDeep: Bool = false,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true,
        routeOverride: AIRoute? = nil,
        onLedger: ((AIUsageLedgerEntry) -> Void)? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in self.streamEvents(
                        prompt: prompt,
                        systemInstruction: systemInstruction,
                        config: config,
                        featureTag: featureTag,
                        preferFast: preferFast,
                        preferDeep: preferDeep,
                        allowMarkdown: allowMarkdown,
                        includePersonalContext: includePersonalContext,
                        routeOverride: routeOverride,
                        onLedger: onLedger
                    ) {
                        if case .answer(let text) = event, !text.isEmpty {
                            continuation.yield(text)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func testConnection(config: AIConfig) async throws -> String {
        var collected = ""
        for try await chunk in streamText(
            prompt: "请回复：灵犀AI连接成功",
            systemInstruction: "简短直接回复，不超过20字。",
            config: config,
            featureTag: "connectivity_test",
            includePersonalContext: false
        ) {
            collected += chunk
        }
        let trimmed = collected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIClientError.emptyResponse }
        return trimmed
    }

    /// 对单个路由槽位或已存渠道档案执行连通性与首字/吞吐基准测速。
    func benchmarkModel(
        config: AIConfig,
        slotLabel: String,
        profileName: String,
        modelOverride: String? = nil
    ) async -> AIModelBenchmarkResult {
        let trimmedOverride = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let chosen = trimmedOverride.isEmpty ? config.activeModelName : trimmedOverride
        let id = "\(slotLabel)|\(profileName)|\(chosen)"
        guard config.isConfigured else {
            return AIModelBenchmarkResult(
                id: id, slotLabel: slotLabel, profileName: profileName, model: chosen,
                provider: config.provider, ok: false, ttftMs: 0, totalMs: 0, outputChars: 0,
                errorMessage: "未配置 API Key"
            )
        }
        let start = Date()
        var firstMs: Int?
        var acc = ""
        do {
            for try await ev in streamEvents(
                prompt: "请用一句话介绍输入法效率提升的要点（约35字）。",
                systemInstruction: "简明扼要，直接输出正文。",
                config: config,
                featureTag: "connectivity_test",
                modelOverride: chosen,
                thinkingOverride: .off,
                includePersonalContext: false
            ) {
                if case .answer(let a) = ev, !a.isEmpty {
                    if firstMs == nil { firstMs = Int(Date().timeIntervalSince(start) * 1000) }
                    acc += a
                }
            }
            let total = max(10, Int(Date().timeIntervalSince(start) * 1000))
            let clean = AITextSanitizer.clean(acc, streaming: false)
            guard !clean.isEmpty else {
                return AIModelBenchmarkResult(
                    id: id, slotLabel: slotLabel, profileName: profileName, model: chosen,
                    provider: config.provider, ok: false, ttftMs: firstMs ?? total, totalMs: total, outputChars: 0,
                    errorMessage: "返回空内容"
                )
            }
            return AIModelBenchmarkResult(
                id: id, slotLabel: slotLabel, profileName: profileName, model: chosen,
                provider: config.provider, ok: true, ttftMs: firstMs ?? total, totalMs: total,
                outputChars: clean.count, errorMessage: nil
            )
        } catch {
            let total = max(10, Int(Date().timeIntervalSince(start) * 1000))
            return AIModelBenchmarkResult(
                id: id, slotLabel: slotLabel, profileName: profileName, model: chosen,
                provider: config.provider, ok: false, ttftMs: firstMs ?? 0, totalMs: total,
                outputChars: acc.count, errorMessage: error.localizedDescription
            )
        }
    }

    /// 纯函数：判断主渠道异常是否属于可容灾切备用的瞬时故障（402/429/5xx/网络超时）。
    // MARK: - 多模态截屏识图流式推理（同时兼容 Gemini inlineData 与 OpenAI Vision image_url）

    /// 识图请求入口：按「识图」任务分配选服务和模型。
    /// - Parameter confirmUnredactedImage: 护盾开启时，图片像素无法在本地脱敏；默认 `false` 会 fail-closed 拒绝发送，
    ///   调用方必须在 UI 中获得用户显式确认（并告知接收方）后传入 `true`。
    func streamVisionEvents(
        imageData: Data,
        mimeType: String = "image/jpeg",
        prompt: String,
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "screenshot_vision",
        thinkingOverride: AIThinkingMode? = .off,
        routeOverride: AIRoute? = nil,
        confirmUnredactedImage: Bool = false,
        onRoute: ((AIRouteReport) -> Void)? = nil,
        onLedger: ((AIUsageLedgerEntry) -> Void)? = nil
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let resolution = AITaskRouter.resolve(config: config, task: .vision, preferDeep: false, override: routeOverride)
        var routed = resolution.config
        if let model = resolution.model { routed.visionModel = model }
        return streamVisionEventsRouted(
            imageData: imageData,
            mimeType: mimeType,
            prompt: prompt,
            systemInstruction: systemInstruction,
            config: routed,
            featureTag: featureTag,
            thinkingOverride: thinkingOverride,
            confirmUnredactedImage: confirmUnredactedImage,
            onRoute: onRoute,
            onLedger: onLedger
        )
    }

    private func streamVisionEventsRouted(
        imageData: Data,
        mimeType: String,
        prompt: String,
        systemInstruction: String,
        config: AIConfig,
        featureTag: String,
        thinkingOverride: AIThinkingMode?,
        confirmUnredactedImage: Bool,
        onRoute: ((AIRouteReport) -> Void)?,
        onLedger: ((AIUsageLedgerEntry) -> Void)?
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let startTime = Date()
                var firstTokenAt: Date?
                var answerChars = 0
                var receivedOutput = false
                var thoughtChars = 0
                var reportedUsage = AITokenUsage()
                let effectiveThinking = thinkingOverride ?? config.thinkingMode
                let chosenModel = config.resolvedVisionModel()
                let base64 = imageData.base64EncodedString()
                let isIncognito = LingxiSettings.load().incognitoModeEnabled

                // 护盾 fail-closed：图片像素原样 base64 外发、无法在本地脱敏/遮挡。
                // 未获得显式确认前绝不发送，避免 UI/审计误以为像素也受护盾保护。
                if config.privacyShieldEnabled && !confirmUnredactedImage {
                    continuation.finish(throwing: AIPrivacyGuardError.unredactedImageNotConfirmed(provider: config.activeServiceName))
                    return
                }

                // 识图请求的提问词 + 合并后的系统提示（含个人上下文）在同一会话内统一脱敏。
                let preparedVision = Self.prepareTextPayload(
                    turns: [AIChatTurn(role: "user", content: prompt)],
                    systemInstruction: systemInstruction,
                    config: config
                )
                let shieldedPrompt = preparedVision.turns.first?.content ?? prompt
                let shieldedSystemBase = preparedVision.systemPrompt
                let shieldMapping = preparedVision.mapping
                let visionShieldCategories = preparedVision.hits.map(\.category)
                let visionPersonalContextIncluded = preparedVision.personalContextIncluded
                let shouldRestore = config.privacyShieldEnabled && config.privacyAutoRestore && !shieldMapping.isEmpty
                var thoughtRestorer = AIPrivacyShield.StreamingRestoreBuffer(mapping: shieldMapping)
                var answerRestorer = AIPrivacyShield.StreamingRestoreBuffer(mapping: shieldMapping)

                let trackingYield: (AIStreamChunk) -> Void = { chunk in
                    if firstTokenAt == nil { firstTokenAt = Date() }
                    switch chunk {
                    case .thought(let t):
                        if !t.isEmpty { receivedOutput = true }
                        let restored = shouldRestore ? thoughtRestorer.push(t) : t
                        guard !restored.isEmpty else { return }
                        thoughtChars += restored.count
                        continuation.yield(.thought(restored))
                    case .answer(let a):
                        if !a.isEmpty { receivedOutput = true }
                        let restored = shouldRestore ? answerRestorer.push(a) : a
                        guard !restored.isEmpty else { return }
                        answerChars += restored.count
                        continuation.yield(.answer(restored))
                    }
                }

                let usageCollector: (AITokenUsage) -> Void = { u in
                    if let p = u.promptTokens { reportedUsage.promptTokens = p }
                    if let c = u.completionTokens { reportedUsage.completionTokens = c }
                    if let r = u.reasoningTokens { reportedUsage.reasoningTokens = r }
                }

                var activeProviderRaw = config.provider.rawValue
                var activeModelUsed = chosenModel
                var activeServiceID = config.activeProfileID
                var activeServiceName = config.activeServiceName

                func dispatchVision(cfg: AIConfig, model: String, sysPrompt: String) async throws {
                    switch cfg.provider {
                    case .gemini:
                        try await self.streamGeminiVisionWithFallback(
                            base64Image: base64,
                            mimeType: mimeType,
                            prompt: shieldedPrompt,
                            systemInstruction: sysPrompt,
                            model: model,
                            thinkingMode: thinkingOverride ?? cfg.thinkingMode,
                            config: cfg,
                            onUsage: usageCollector,
                            yield: trackingYield
                        )
                    case .openAICompatible:
                        try await self.streamOpenAIVisionCompatible(
                            base64Image: base64,
                            mimeType: mimeType,
                            prompt: shieldedPrompt,
                            systemInstruction: sysPrompt,
                            model: model,
                            thinkingMode: thinkingOverride ?? cfg.thinkingMode,
                            config: cfg,
                            onUsage: usageCollector,
                            yield: trackingYield
                        )
                    case .anthropic:
                        try await self.streamAnthropicVision(
                            base64Image: base64,
                            mimeType: mimeType,
                            prompt: shieldedPrompt,
                            systemInstruction: sysPrompt,
                            model: model,
                            config: cfg,
                            onUsage: usageCollector,
                            yield: trackingYield
                        )
                    }
                }

                func report(_ cfg: AIConfig, model: String, notice: String?) {
                    onRoute?(AIRouteReport(serviceID: cfg.activeProfileID, serviceName: cfg.activeServiceName, model: model, notice: notice))
                }

                var visionAuditedEndpointKeys = Set<String>()
                func recordVisionAudit(for cfg: AIConfig) {
                    let endpointKey = "\(cfg.provider.rawValue)|\(cfg.activeBaseURL)"
                    guard visionAuditedEndpointKeys.insert(endpointKey).inserted else { return }
                    OutboundPrivacyAuditTrail.record(
                        endpointURL: cfg.activeBaseURL,
                        featureTag: "vision",
                        shieldEnabled: cfg.privacyShieldEnabled,
                        redactedCategories: visionShieldCategories,
                        sanitizedText: shieldedPrompt,
                        isIncognito: isIncognito,
                        customTerms: cfg.privacyCustomTerms,
                        payloadScope: .textAndImage,
                        textRedacted: cfg.privacyShieldEnabled,
                        imageUnredacted: true,
                        audioUnredacted: false,
                        personalContextIncluded: visionPersonalContextIncluded
                    )
                }

                func dispatchVisionWithKeys(cfg: AIConfig, model: String, sysPrompt: String) async throws {
                    recordVisionAudit(for: cfg)
                    let keys = AIKeyRotation.orderedKeys(for: cfg, featureTag: featureTag)
                    for (index, key) in keys.enumerated() {
                        do {
                            try await dispatchVision(cfg: cfg.withAPIKey(key), model: model, sysPrompt: sysPrompt)
                            return
                        } catch {
                            guard AIRequestRetryPolicy.canTryNextKey(error: error, receivedOutput: receivedOutput, attempt: index, keyCount: keys.count, featureTag: featureTag) else { throw error }
                            report(cfg, model: model, notice: "已换用其他 Key")
                        }
                    }
                }

                /// 识图中途停止/中断时按已生成部分记账，避免用量与预算偏低。
                func recordVisionPartialUsageIfNeeded() {
                    guard answerChars > 0 || thoughtChars > 0 else { return }
                    let now = Date()
                    let totalMs = max(10, Int(now.timeIntervalSince(startTime) * 1000))
                    let ttftMs = max(10, Int((firstTokenAt ?? now).timeIntervalSince(startTime) * 1000))
                    let entry = AIUsageLedgerEntry(
                        provider: activeProviderRaw,
                        model: activeModelUsed,
                        feature: featureTag,
                        thinkingMode: effectiveThinking.rawValue,
                        ttftMs: ttftMs,
                        totalMs: totalMs,
                        inputChars: prompt.count,
                        outputChars: answerChars,
                        thoughtChars: thoughtChars,
                        promptTokens: reportedUsage.promptTokens,
                        completionTokens: reportedUsage.completionTokens,
                        reasoningTokens: reportedUsage.reasoningTokens,
                        serviceID: activeServiceID,
                        serviceName: activeServiceName
                    )
                    AIUsageLedgerStore.append(entry)
                    onLedger?(entry)
                }

                do {
                    guard config.isConfigured else {
                        throw AIClientError.missingAPIKey
                    }
                    var finalSystem = shieldedSystemBase
                    if !shieldMapping.isEmpty {
                        finalSystem += AIPrivacyShield.systemConstraint(style: config.privacyMaskingStyle, mapping: shieldMapping)
                    }

                    report(config, model: chosenModel, notice: nil)
                    do {
                        try await dispatchVisionWithKeys(cfg: config, model: chosenModel, sysPrompt: finalSystem)
                    } catch {
                        // 多模态识图同样支持瞬时故障自动容灾切换（仅在备用通道支持视觉时切入）。
                        // 护盾开启时用户只确认了主服务商的未脱敏原图，禁止 failover 到未在确认中列名的备用服务商。
                        if !receivedOutput,
                           !(config.privacyShieldEnabled && confirmUnredactedImage),
                           Self.shouldTriggerFailover(for: error, featureTag: featureTag),
                           let backup = config.resolvedFailoverConfig() {
                            let backupModel = backup.config.resolvedVisionModel()
                            if ScreenshotOCRService.modelLikelySupportsVision(modelID: backupModel, provider: backup.config.provider) {
                                activeProviderRaw = backup.config.provider.rawValue
                                activeServiceID = backup.config.activeProfileID
                                activeServiceName = backup.config.activeServiceName
                                activeModelUsed = backupModel
                                report(backup.config, model: backupModel, notice: "已改用 \(backup.profileName)")
                                try await dispatchVisionWithKeys(cfg: backup.config, model: backupModel, sysPrompt: finalSystem)
                            } else {
                                throw error
                            }
                        } else {
                            throw error
                        }
                    }

                    if shouldRestore {
                        let tailThought = thoughtRestorer.finish()
                        if !tailThought.isEmpty {
                            thoughtChars += tailThought.count
                            continuation.yield(.thought(tailThought))
                        }
                        let tailAnswer = answerRestorer.finish()
                        if !tailAnswer.isEmpty {
                            answerChars += tailAnswer.count
                            continuation.yield(.answer(tailAnswer))
                        }
                    }

                    let now = Date()
                    let totalMs = max(10, Int(now.timeIntervalSince(startTime) * 1000))
                    let ttftMs = max(10, Int((firstTokenAt ?? now).timeIntervalSince(startTime) * 1000))
                    let settings = LingxiSettings.load()
                    if PrivacyGate.allows(
                        .recordAIUsage,
                        in: PrivacyContext(
                            isFullAccess: true,
                            isIncognito: settings.incognitoModeEnabled,
                            isTypingStatsEnabled: settings.typingStatsEnabled,
                            isAIConfigured: true
                        )
                    ) {
                        _ = TypingHabitTracker.shared.recordAIUsage(
                            AIAPIUsagePayload(
                                feature: featureTag,
                                provider: activeProviderRaw,
                                targetLang: settings.translateTargetLang,
                                formalTone: settings.translateFormalTone,
                                inputChars: prompt.count,
                                outputChars: max(1, answerChars),
                                latencyMs: totalMs
                            )
                        )
                    }
                    let ledgerEntry = AIUsageLedgerEntry(
                        provider: activeProviderRaw,
                        model: activeModelUsed,
                        feature: featureTag,
                        thinkingMode: effectiveThinking.rawValue,
                        ttftMs: ttftMs,
                        totalMs: totalMs,
                        inputChars: prompt.count,
                        outputChars: answerChars,
                        thoughtChars: thoughtChars,
                        promptTokens: reportedUsage.promptTokens,
                        completionTokens: reportedUsage.completionTokens,
                        reasoningTokens: reportedUsage.reasoningTokens,
                        serviceID: activeServiceID,
                        serviceName: activeServiceName
                    )
                    AIUsageLedgerStore.append(ledgerEntry)
                    onLedger?(ledgerEntry)
                    continuation.finish()
                } catch is CancellationError {
                    recordVisionPartialUsageIfNeeded()
                    continuation.finish()
                } catch {
                    recordVisionPartialUsageIfNeeded()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamGeminiVisionWithFallback(
        base64Image: String,
        mimeType: String,
        prompt: String,
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        config: AIConfig,
        onUsage: ((AITokenUsage) -> Void)? = nil,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        var base = config.geminiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = AIConfig.defaultGeminiBaseURL }
        while base.hasSuffix("/") { base.removeLast() }

        let parts: [[String: Any]] = [
            ["inlineData": ["mimeType": mimeType, "data": base64Image]],
            ["text": prompt],
        ]

        do {
            try await streamGeminiGenerateContentSSE(
                base: base,
                prompt: prompt,
                userPartsOverride: parts,
                systemInstruction: systemInstruction,
                model: model,
                thinkingMode: thinkingMode,
                includeThinkingConfig: false,
                useQueryKeyAuth: false,
                config: config,
                onUsage: onUsage,
                yield: yield
            )
            return
        } catch AIClientError.httpError(let code, _) where code == 401 || code == 403 {
            try await streamGeminiGenerateContentSSE(
                base: base,
                prompt: prompt,
                userPartsOverride: parts,
                systemInstruction: systemInstruction,
                model: model,
                thinkingMode: thinkingMode,
                includeThinkingConfig: false,
                useQueryKeyAuth: true,
                config: config,
                onUsage: onUsage,
                yield: yield
            )
        }
    }

    private func streamOpenAIVisionCompatible(
        base64Image: String,
        mimeType: String,
        prompt: String,
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        config: AIConfig,
        onUsage: ((AITokenUsage) -> Void)? = nil,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        var base = config.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let primaryEndpoint = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        let userContent: [[String: Any]] = [
            ["type": "text", "text": prompt],
            ["type": "image_url", "image_url": ["url": "data:\(mimeType);base64,\(base64Image)"]],
        ]

        do {
            try await performOpenAIChatStream(
                endpoint: primaryEndpoint,
                prompt: prompt,
                userContentOverride: userContent,
                systemInstruction: systemInstruction,
                model: model,
                extraBody: [:],
                config: config,
                onUsage: onUsage,
                yield: yield
            )
        } catch AIClientError.httpError(let code, _) where code == 404 {
            let lowerBase = base.lowercased()
            let hasVersion = lowerBase.contains("/v1") || lowerBase.contains("/v2") || lowerBase.contains("/v3") || lowerBase.contains("/v4") || lowerBase.hasSuffix("/chat/completions")
            guard !hasVersion else { throw AIClientError.httpError(code, "接口路径或当前模型不支持视觉识图") }
            try await performOpenAIChatStream(
                endpoint: "\(base)/v1/chat/completions",
                prompt: prompt,
                userContentOverride: userContent,
                systemInstruction: systemInstruction,
                model: model,
                extraBody: [:],
                config: config,
                onUsage: onUsage,
                yield: yield
            )
        }
    }

    // MARK: - 音频直接识别与双语转换（供键盘内 WKWebView 录音在离线语音权限未开时云端无缝兜底）

    /// 将键盘内录制好的 16kHz WAV 音频直接发给支持音频的模型（Gemini 原生音频理解 / OpenAI 兼容 `/audio/transcriptions`）完成转写与目标语种转换。
    /// - Parameter confirmUnredactedAudio: 护盾开启时原始录音无法在本地脱敏，默认 `false` 会 fail-closed 拒绝发送；
    ///   仅当用户已明确同意把原始音频发给当前服务商后才传 `true`。
    func transcribeAndTranslateAudio(
        wavData: Data,
        mode: VoiceTranslateMode,
        config: AIConfig = AIConfig.load(),
        confirmUnredactedAudio: Bool = false
    ) async throws -> (transcript: String, translated: String) {
        let resolution = AITaskRouter.resolve(config: config, task: .speech, preferDeep: false, override: nil)
        var routed = resolution.config
        if let model = resolution.model { routed.sttModel = model }
        // 隐私护盾 fail-closed：原始音频不可脱敏，未显式确认前不发送给任何云端服务商。
        if routed.privacyShieldEnabled && !confirmUnredactedAudio {
            throw AIPrivacyGuardError.unredactedAudioNotConfirmed(provider: routed.activeServiceName)
        }
        let keys = AIKeyRotation.orderedKeys(for: routed, featureTag: "in_keyboard_voice_audio_translate")
        guard !keys.isEmpty else { throw AIClientError.missingAPIKey }

        var transcriptionResult: (transcript: String, translated: String?)?
        for (index, key) in keys.enumerated() {
            do {
                transcriptionResult = try await transcribeAudioOnlyRouted(
                    wavData: wavData,
                    mode: mode,
                    config: routed.withAPIKey(key)
                )
                break
            } catch {
                guard index < keys.count - 1, Self.isKeyLevelFailure(error) else { throw error }
            }
        }
        guard let result = transcriptionResult else { throw AIClientError.missingAPIKey }
        if let alreadyTranslated = result.translated {
            return (result.transcript, alreadyTranslated)
        }
        // OpenAI 兼容通道在转写成功后才进入翻译，使用原始 config（按 .translate 任务路由，不再重传音频避免重复计费）
        var translatedAcc = ""
        for try await chunk in streamText(
            prompt: result.transcript,
            systemInstruction: mode.systemPrompt,
            config: config,
            featureTag: "in_keyboard_voice_translate",
            preferFast: true,
            includePersonalContext: false
        ) {
            translatedAcc += chunk
        }
        return (result.transcript, AITextSanitizer.clean(translatedAcc, streaming: false))
    }

    /// 仅执行音频转写（Gemini 一步完成听写+翻译返回 non-nil translated；OpenAI Whisper 在翻译模式返回 nil translated 交由外层统一走翻译路由）。
    private func transcribeAudioOnlyRouted(
        wavData: Data,
        mode: VoiceTranslateMode,
        config: AIConfig
    ) async throws -> (transcript: String, translated: String?) {
        guard config.isConfigured else {
            throw AIClientError.missingAPIKey
        }
        let audioStart = Date()
        switch config.provider {
        case .gemini:
            var base = config.geminiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if base.isEmpty { base = AIConfig.defaultGeminiBaseURL }
            while base.hasSuffix("/") { base.removeLast() }
            let model = config.sttModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? config.resolvedModel(preferFast: true, preferDeep: false)
                : config.sttModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let base64Audio = wavData.base64EncodedString()
            let prompt = """
            请听取这段语音，完成两件事并严格按下面两行格式输出（不要任何 Markdown、星号、引号或多余解释）：
            原文：<逐字听写用户说出的\(mode.sourceLanguageLabel)内容>
            结果：<按要求输出最终的\(mode.targetLanguageLabel)文本：\(mode.systemPrompt)>
            """
            let parts: [[String: Any]] = [
                ["inlineData": ["mimeType": "audio/wav", "data": base64Audio]],
                ["text": prompt],
            ]
            // 音频本身无法脱敏；系统提示也绝不附带个人上下文（人设/知识卡/习惯/记忆/Obsidian/位置）。
            let audioSystem = AIClient.mergeSystem(
                base: "你是精准的实时语音听写与双语翻译引擎。",
                config: config,
                includePersonalContext: false
            )
            recordAudioAudit(
                endpointURL: base,
                featureTag: "voice_audio_translate",
                config: config
            )
            var acc = ""
            var reportedUsage = AITokenUsage()
            let yieldHandler: (AIStreamChunk) -> Void = { chunk in
                if case .answer(let delta) = chunk { acc += delta }
            }
            let usageHandler: (AITokenUsage) -> Void = { u in
                if let p = u.promptTokens { reportedUsage.promptTokens = p }
                if let c = u.completionTokens { reportedUsage.completionTokens = c }
                if let r = u.reasoningTokens { reportedUsage.reasoningTokens = r }
            }
            do {
                try await streamGeminiGenerateContentSSE(
                    base: base,
                    prompt: prompt,
                    userPartsOverride: parts,
                    systemInstruction: audioSystem,
                    model: model,
                    thinkingMode: .off,
                    includeThinkingConfig: false,
                    useQueryKeyAuth: false,
                    config: config,
                    onUsage: usageHandler,
                    yield: yieldHandler
                )
            } catch AIClientError.httpError(let code, _) where code == 401 || code == 403 {
                acc = ""
                try await streamGeminiGenerateContentSSE(
                    base: base,
                    prompt: prompt,
                    userPartsOverride: parts,
                    systemInstruction: audioSystem,
                    model: model,
                    thinkingMode: .off,
                    includeThinkingConfig: false,
                    useQueryKeyAuth: true,
                    config: config,
                    onUsage: usageHandler,
                    yield: yieldHandler
                )
            }
            let cleaned = AITextSanitizer.clean(acc, streaming: false)
            var src = ""
            var dst = ""
            for line in cleaned.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("原文：") || t.hasPrefix("原文:") {
                    src = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                } else if t.hasPrefix("结果：") || t.hasPrefix("结果:") {
                    dst = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            }
            if dst.isEmpty { dst = cleaned }
            if src.isEmpty { src = dst }
            let elapsedMs = max(10, Int(Date().timeIntervalSince(audioStart) * 1000))
            let settings = LingxiSettings.load()
            if PrivacyGate.allows(
                .recordAIUsage,
                in: PrivacyContext(
                    isFullAccess: true,
                    isIncognito: settings.incognitoModeEnabled,
                    isTypingStatsEnabled: settings.typingStatsEnabled,
                    isAIConfigured: true
                )
            ) {
                _ = TypingHabitTracker.shared.recordAIUsage(
                    AIAPIUsagePayload(
                        feature: "voice_audio_translate",
                        provider: config.provider.rawValue,
                        targetLang: settings.translateTargetLang,
                        formalTone: settings.translateFormalTone,
                        inputChars: src.count,
                        outputChars: max(1, dst.count),
                        latencyMs: elapsedMs
                    )
                )
            }
            AIUsageLedgerStore.append(
                AIUsageLedgerEntry(
                    provider: config.provider.rawValue,
                    model: model,
                    feature: "voice_audio_translate",
                    thinkingMode: AIThinkingMode.off.rawValue,
                    ttftMs: elapsedMs,
                    totalMs: elapsedMs,
                    inputChars: src.count,
                    outputChars: dst.count,
                    thoughtChars: 0,
                    promptTokens: reportedUsage.promptTokens,
                    completionTokens: reportedUsage.completionTokens,
                    reasoningTokens: reportedUsage.reasoningTokens,
                    serviceID: config.activeProfileID,
                    serviceName: config.activeServiceName
                )
            )
            return (src, dst)

        case .anthropic:
            throw AIClientError.httpError(400, "Claude 原生接口暂不提供音频转写端点，建议在键盘内开启后台低延迟语音，或切换 Gemini / OpenAI 渠道进行云端听写。")

        case .openAICompatible:
            // 先调用 OpenAI 兼容 /audio/transcriptions（支持 OpenAI / SiliconFlow / Groq / OneAPI 等中转站）
            var base = config.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            while base.hasSuffix("/") { base.removeLast() }
            if base.hasSuffix("/chat/completions") {
                base = String(base.dropLast("/chat/completions".count))
            }
            let endpoint = "\(base)/audio/transcriptions"
            guard let url = URL(string: endpoint) else { throw AIClientError.invalidEndpoint }
            recordAudioAudit(endpointURL: base, featureTag: "voice_stt", config: config)

            let boundary = "LingxiAudio-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            var body = Data()
            func appendField(_ name: String, _ value: String) {
                body.append(Data("--\(boundary)\r\n".utf8))
                body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
                body.append(Data("\(value)\r\n".utf8))
            }
            let whisperModel = config.resolvedSTTModel(baseURL: base)
            let langCode = mode.sourceLocaleID.hasPrefix("en") ? "en" : (mode.sourceLocaleID.hasPrefix("ja") ? "ja" : "zh")
            appendField("model", whisperModel)
            appendField("language", langCode)
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\n".utf8))
            body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
            body.append(wavData)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))

            var req = makeRequest(url: url, method: "POST")
            if !config.activeAPIKey.isEmpty {
                req.setValue("Bearer \(config.activeAPIKey)", forHTTPHeaderField: "Authorization")
            }
            for (k, v) in config.customHeaders where !k.isEmpty {
                req.setValue(v, forHTTPHeaderField: k)
            }
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body

            let (data, resp) = try await performDataRequest(req)
            guard let http = resp as? HTTPURLResponse else { throw AIClientError.invalidEndpoint }
            guard (200..<300).contains(http.statusCode) else {
                let errTxt = String(data: data, encoding: .utf8) ?? ""
                throw AIClientError.httpError(http.statusCode, Self.extractErrorMessage(errTxt))
            }
            let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let transcript = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty else { throw AIClientError.emptyResponse }

            let elapsedMs = max(10, Int(Date().timeIntervalSince(audioStart) * 1000))
            let settings = LingxiSettings.load()
            if PrivacyGate.allows(
                .recordAIUsage,
                in: PrivacyContext(
                    isFullAccess: true,
                    isIncognito: settings.incognitoModeEnabled,
                    isTypingStatsEnabled: settings.typingStatsEnabled,
                    isAIConfigured: true
                )
            ) {
                _ = TypingHabitTracker.shared.recordAIUsage(
                    AIAPIUsagePayload(
                        feature: "voice_stt",
                        provider: config.provider.rawValue,
                        targetLang: settings.translateTargetLang,
                        formalTone: settings.translateFormalTone,
                        inputChars: max(1, wavData.count / 1024),
                        outputChars: max(1, transcript.count),
                        latencyMs: elapsedMs
                    )
                )
            }
            AIUsageLedgerStore.append(
                AIUsageLedgerEntry(
                    provider: config.provider.rawValue,
                    model: whisperModel,
                    feature: "voice_stt",
                    thinkingMode: AIThinkingMode.off.rawValue,
                    ttftMs: elapsedMs,
                    totalMs: elapsedMs,
                    inputChars: max(1, wavData.count / 1024),
                    outputChars: transcript.count,
                    thoughtChars: 0,
                    serviceID: config.activeProfileID,
                    serviceName: config.activeServiceName
                )
            )

            if !mode.isTranslationMode {
                return (transcript, AITextSanitizer.clean(transcript, streaming: false))
            }
            return (transcript, nil)
        }
    }

    // MARK: - Google Gemini（优先通用 streamGenerateContent SSE + 自动兼容中转站 ?key= 与降级重试）

    /// 音频外发审计：记录实际接收方，并明确标注 audioUnredacted（原始音频不可脱敏）与未附带个人上下文。
    private func recordAudioAudit(endpointURL: String, featureTag: String, config: AIConfig) {
        OutboundPrivacyAuditTrail.record(
            endpointURL: endpointURL,
            featureTag: featureTag,
            shieldEnabled: config.privacyShieldEnabled,
            redactedCategories: [],
            sanitizedText: "",
            isIncognito: LingxiSettings.load().incognitoModeEnabled,
            customTerms: config.privacyCustomTerms,
            payloadScope: .audio,
            textRedacted: false,
            imageUnredacted: false,
            audioUnredacted: true,
            personalContextIncluded: false
        )
    }

    private func streamGeminiWithFallback(
        prompt: String,
        turns: [AIChatTurn] = [],
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        config: AIConfig,
        onUsage: ((AITokenUsage) -> Void)? = nil,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        var base = config.geminiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = AIConfig.defaultGeminiBaseURL }
        while base.hasSuffix("/") { base.removeLast() }

        do {
            try await streamGeminiGenerateContentSSE(
                base: base,
                prompt: prompt,
                turns: turns,
                systemInstruction: systemInstruction,
                model: model,
                thinkingMode: thinkingMode,
                includeThinkingConfig: thinkingMode != .auto,
                useQueryKeyAuth: false,
                config: config,
                onUsage: onUsage,
                yield: yield
            )
            return
        } catch AIClientError.httpError(let code, _) where code == 400 && thinkingMode != .auto {
            // 部分非思考模型或中转站不识别 thinkingConfig，自动剥离重试一次
            try await streamGeminiGenerateContentSSE(
                base: base,
                prompt: prompt,
                turns: turns,
                systemInstruction: systemInstruction,
                model: model,
                thinkingMode: .off,
                includeThinkingConfig: false,
                useQueryKeyAuth: false,
                config: config,
                onUsage: onUsage,
                yield: yield
            )
            return
        } catch AIClientError.httpError(let code, _) where code == 401 || code == 403 {
            // 部分第三方 Gemini 中转站仅接受 ?key= 查询参数鉴权，自动降级重试一次
            try await streamGeminiGenerateContentSSE(
                base: base,
                prompt: prompt,
                turns: turns,
                systemInstruction: systemInstruction,
                model: model,
                thinkingMode: thinkingMode,
                includeThinkingConfig: thinkingMode != .auto,
                useQueryKeyAuth: true,
                config: config,
                onUsage: onUsage,
                yield: yield
            )
            return
        } catch AIClientError.httpError(let code, _) where (code == 404 || code == 405) && base.contains("generativelanguage.googleapis.com") && turns.count <= 1 {
            // 仅当官方端点明确返回 404/405 且单轮时兜底尝试 Interactions API
            try await streamGeminiInteractions(
                base: base,
                prompt: prompt,
                systemInstruction: systemInstruction,
                model: model,
                thinkingMode: thinkingMode,
                config: config,
                yield: yield
            )
        }
    }

    private func streamGeminiInteractions(
        base: String,
        prompt: String,
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        config: AIConfig,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        let endpoint = (base.hasSuffix("/v1beta") || base.hasSuffix("/v1")) ? "\(base)/interactions" : "\(base)/v1beta/interactions"
        guard let url = URL(string: endpoint) else { throw AIClientError.invalidEndpoint }
        var request = makeRequest(url: url, method: "POST")
        if !config.activeAPIKey.isEmpty {
            request.setValue(config.activeAPIKey, forHTTPHeaderField: "x-goog-api-key")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in config.customHeaders where !k.isEmpty {
            request.setValue(v, forHTTPHeaderField: k)
        }

        var genConfig: [String: Any] = [
            "temperature": config.temperature,
            "top_p": config.topP,
            "max_output_tokens": config.maxOutputTokens,
        ]
        for (k, v) in Self.geminiThinkingPayload(model: model, mode: thinkingMode, budget: config.thinkingBudget) {
            genConfig[k] = v
        }

        let payload: [String: Any] = [
            "model": model,
            "input": prompt,
            "system_instruction": systemInstruction,
            "generation_config": genConfig,
            "store": false,
            "stream": true,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await performBytesRequest(request)
        guard let http = response as? HTTPURLResponse else { throw AIClientError.invalidEndpoint }
        guard (200..<300).contains(http.statusCode) else {
            let errBody = try await readAllText(bytes)
            throw AIClientError.httpError(http.statusCode, Self.extractErrorMessage(errBody))
        }

        var yieldedAnswer = false
        var splitter = ThinkTagStreamSplitter()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            guard !jsonStr.isEmpty, jsonStr != "[DONE]",
                  let data = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            if let eventType = obj["event_type"] as? String {
                if eventType == "step.delta", let delta = obj["delta"] as? [String: Any] {
                    let dtype = delta["type"] as? String ?? ""
                    if dtype == "thought", let txt = (delta["thought"] as? String) ?? (delta["text"] as? String), !txt.isEmpty {
                        yield(.thought(txt))
                    } else if dtype == "text", let txt = delta["text"] as? String, !txt.isEmpty {
                        for item in splitter.push(txt) {
                            if case .answer = item { yieldedAnswer = true }
                            yield(item)
                        }
                    }
                } else if eventType == "error",
                          let err = obj["error"] as? [String: Any],
                          let msg = err["message"] as? String {
                    throw AIClientError.httpError(http.statusCode, msg)
                }
            }
        }
        for item in splitter.finish() {
            if case .answer = item { yieldedAnswer = true }
            yield(item)
        }
        if !yieldedAnswer { throw AIClientError.emptyResponse }
    }

    private func streamGeminiGenerateContentSSE(
        base: String,
        prompt: String,
        turns: [AIChatTurn] = [],
        userPartsOverride: [[String: Any]]? = nil,
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        includeThinkingConfig: Bool,
        useQueryKeyAuth: Bool,
        config: AIConfig,
        onUsage: ((AITokenUsage) -> Void)? = nil,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        let prefix = (base.hasSuffix("/v1beta") || base.hasSuffix("/v1")) ? base : "\(base)/v1beta"
        let cleanModel = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
        let encodedModel = cleanModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanModel
        guard var comps = URLComponents(string: "\(prefix)/models/\(encodedModel):streamGenerateContent") else {
            throw AIClientError.invalidEndpoint
        }
        var qItems = [URLQueryItem(name: "alt", value: "sse")]
        if useQueryKeyAuth && !config.activeAPIKey.isEmpty {
            qItems.append(URLQueryItem(name: "key", value: config.activeAPIKey))
        }
        comps.queryItems = qItems
        guard let url = comps.url else {
            throw AIClientError.invalidEndpoint
        }
        var request = makeRequest(url: url, method: "POST")
        if !config.activeAPIKey.isEmpty {
            request.setValue(config.activeAPIKey, forHTTPHeaderField: "x-goog-api-key")
        }
        if useQueryKeyAuth && !config.activeAPIKey.isEmpty {
            request.setValue("Bearer \(config.activeAPIKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in config.customHeaders where !k.isEmpty {
            request.setValue(v, forHTTPHeaderField: k)
        }

        var genConfig: [String: Any] = [
            "temperature": config.temperature,
            "topP": config.topP,
            "maxOutputTokens": config.maxOutputTokens,
        ]
        if includeThinkingConfig && thinkingMode != .auto {
            var tc: [String: Any] = ["includeThoughts": config.showThinkingProcess]
            let mapped = Self.geminiThinkingPayload(model: cleanModel, mode: thinkingMode, budget: config.thinkingBudget)
            if let lvl = mapped["thinking_level"] { tc["thinkingLevel"] = lvl }
            if let bdg = mapped["thinking_budget"] { tc["thinkingBudget"] = bdg }
            genConfig["thinkingConfig"] = tc
        }

        let contentsPayload: [[String: Any]]
        if let overrideParts = userPartsOverride {
            contentsPayload = [["role": "user", "parts": overrideParts]]
        } else if !turns.isEmpty {
            contentsPayload = turns.map { t in
                ["role": t.role == "assistant" ? "model" : "user", "parts": [["text": t.content]]]
            }
        } else {
            contentsPayload = [["role": "user", "parts": [["text": prompt]]]]
        }
        let payload: [String: Any] = [
            "systemInstruction": ["parts": [["text": systemInstruction]]],
            "contents": contentsPayload,
            "generationConfig": genConfig,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await performBytesRequest(request)
        guard let http = response as? HTTPURLResponse else { throw AIClientError.invalidEndpoint }
        guard (200..<300).contains(http.statusCode) else {
            let errBody = try await readAllText(bytes)
            throw AIClientError.httpError(http.statusCode, Self.extractErrorMessage(errBody))
        }

        var yieldedAnswer = false
        var sawSSELine = false
        var rawNonSSE = ""
        var splitter = ThinkTagStreamSplitter()

        func consumeGeminiCandidateObject(_ obj: [String: Any]) {
            if let usage = Self.parseGeminiUsage(from: obj) {
                onUsage?(usage)
            }
            guard let cands = obj["candidates"] as? [[String: Any]],
                  let content = cands.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else { return }
            for part in parts {
                guard let txt = part["text"] as? String, !txt.isEmpty else { continue }
                if part["thought"] as? Bool == true {
                    yield(.thought(txt))
                } else {
                    for item in splitter.push(txt) {
                        if case .answer = item { yieldedAnswer = true }
                        yield(item)
                    }
                }
            }
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.hasPrefix("data:") {
                sawSSELine = true
                let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                guard !jsonStr.isEmpty, jsonStr != "[DONE]",
                      let data = jsonStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let embedded = Self.extractEmbeddedStreamError(from: obj) {
                    throw AIClientError.httpError(embedded.code, embedded.message)
                }
                consumeGeminiCandidateObject(obj)
            } else if !sawSSELine && rawNonSSE.count < 65536 {
                rawNonSSE += line
            }
        }

        // 兜底：部分中转站忽略 alt=sse 直接返回普通 JSON 数组或单对象（含 HTTP 200 嵌入式 error）
        if !sawSSELine && !rawNonSSE.isEmpty, let rawData = rawNonSSE.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: rawData) {
            if let obj = parsed as? [String: Any] {
                if let embedded = Self.extractEmbeddedStreamError(from: obj) {
                    throw AIClientError.httpError(embedded.code, embedded.message)
                }
                consumeGeminiCandidateObject(obj)
            } else if let arr = parsed as? [[String: Any]] {
                for obj in arr {
                    if let embedded = Self.extractEmbeddedStreamError(from: obj) {
                        throw AIClientError.httpError(embedded.code, embedded.message)
                    }
                    consumeGeminiCandidateObject(obj)
                }
            }
        }

        for item in splitter.finish() {
            if case .answer = item { yieldedAnswer = true }
            yield(item)
        }
        if !yieldedAnswer { throw AIClientError.emptyResponse }
    }

    // MARK: - OpenAI Compatible Chat Completions (DeepSeek / Qwen / OpenAI / SiliconFlow / OpenRouter / Ollama)

    private func streamOpenAICompatible(
        prompt: String,
        turns: [AIChatTurn] = [],
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        config: AIConfig,
        onUsage: ((AITokenUsage) -> Void)? = nil,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        var base = config.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let primaryEndpoint = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        let extraThinking = Self.openAIThinkingExtraBody(model: model, baseURL: base, mode: thinkingMode, budget: config.thinkingBudget)

        do {
            try await performOpenAIChatStream(
                endpoint: primaryEndpoint,
                prompt: prompt,
                turns: turns,
                systemInstruction: systemInstruction,
                model: model,
                extraBody: extraThinking,
                config: config,
                stripSamplingParams: false,
                includeStreamUsage: true,
                onUsage: onUsage,
                yield: yield
            )
            return
        } catch AIClientError.httpError(let code, _) where code == 400 || code == 422 {
            // 部分中转站或推理模型不支持 enable_thinking / stream_options / temperature，自动降级为最简参数重试一次
            try await performOpenAIChatStream(
                endpoint: primaryEndpoint,
                prompt: prompt,
                turns: turns,
                systemInstruction: systemInstruction,
                model: model,
                extraBody: [:],
                config: config,
                stripSamplingParams: true,
                includeStreamUsage: false,
                onUsage: onUsage,
                yield: yield
            )
            return
        } catch AIClientError.httpError(let code, _) where code == 404 {
            let lowerBase = base.lowercased()
            let hasVersion = lowerBase.contains("/v1") || lowerBase.contains("/v2") || lowerBase.contains("/v3") || lowerBase.contains("/v4") || lowerBase.hasSuffix("/chat/completions")
            guard !hasVersion else { throw AIClientError.httpError(code, "接口路径或模型不存在") }
            try await performOpenAIChatStream(
                endpoint: "\(base)/v1/chat/completions",
                prompt: prompt,
                turns: turns,
                systemInstruction: systemInstruction,
                model: model,
                extraBody: extraThinking,
                config: config,
                stripSamplingParams: false,
                includeStreamUsage: true,
                onUsage: onUsage,
                yield: yield
            )
        }
    }

    private func performOpenAIChatStream(
        endpoint: String,
        prompt: String,
        turns: [AIChatTurn] = [],
        userContentOverride: Any? = nil,
        systemInstruction: String,
        model: String,
        extraBody: [String: Any],
        config: AIConfig,
        stripSamplingParams: Bool = false,
        includeStreamUsage: Bool = true,
        onUsage: ((AITokenUsage) -> Void)? = nil,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        guard let url = URL(string: endpoint) else { throw AIClientError.invalidEndpoint }

        var request = makeRequest(url: url, method: "POST")
        if !config.activeAPIKey.isEmpty {
            request.setValue("Bearer \(config.activeAPIKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in config.customHeaders where !k.isEmpty {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let payload = Self.buildOpenAIChatPayload(
            prompt: prompt,
            turns: turns,
            userContentOverride: userContentOverride,
            systemInstruction: systemInstruction,
            model: model,
            extraBody: extraBody,
            config: config,
            stripSamplingParams: stripSamplingParams,
            includeStreamUsage: includeStreamUsage
        )
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await performBytesRequest(request)
        guard let http = response as? HTTPURLResponse else { throw AIClientError.invalidEndpoint }
        guard (200..<300).contains(http.statusCode) else {
            let errBody = try await readAllText(bytes)
            throw AIClientError.httpError(http.statusCode, Self.extractErrorMessage(errBody))
        }

        var yieldedAnswer = false
        var sawSSELine = false
        var rawNonSSE = ""
        var splitter = ThinkTagStreamSplitter()

        func emitOpenAIMessage(_ dict: [String: Any]) {
            if let reason = (dict["reasoning_content"] as? String) ?? (dict["reasoning"] as? String), !reason.isEmpty {
                yield(.thought(reason))
            }
            if let text = dict["content"] as? String, !text.isEmpty {
                for item in splitter.push(text) {
                    if case .answer = item { yieldedAnswer = true }
                    yield(item)
                }
            }
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.hasPrefix("data:") {
                sawSSELine = true
                let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if jsonStr == "[DONE]" { break }
                guard let data = jsonStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let embedded = Self.extractEmbeddedStreamError(from: obj) {
                    throw AIClientError.httpError(embedded.code, embedded.message)
                }
                if let usage = Self.parseOpenAIUsage(from: obj) {
                    onUsage?(usage)
                }
                guard let choices = obj["choices"] as? [[String: Any]] else { continue }
                if let delta = choices.first?["delta"] as? [String: Any] {
                    emitOpenAIMessage(delta)
                } else if let msg = choices.first?["message"] as? [String: Any] {
                    emitOpenAIMessage(msg)
                }
            } else if !sawSSELine && rawNonSSE.count < 65536 {
                rawNonSSE += line
            }
        }

        // 兜底：部分中转站忽略 stream:true 直接返回非流式 JSON（含 HTTP 200 嵌入式 error）
        if !sawSSELine && !rawNonSSE.isEmpty,
           let data = rawNonSSE.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let embedded = Self.extractEmbeddedStreamError(from: obj) {
                throw AIClientError.httpError(embedded.code, embedded.message)
            }
            if let usage = Self.parseOpenAIUsage(from: obj) {
                onUsage?(usage)
            }
            if let choices = obj["choices"] as? [[String: Any]],
               let msg = choices.first?["message"] as? [String: Any] {
                emitOpenAIMessage(msg)
            }
        }

        for item in splitter.finish() {
            if case .answer = item { yieldedAnswer = true }
            yield(item)
        }
        if !yieldedAnswer { throw AIClientError.emptyResponse }
    }

    /// 纯函数：识别第三方中转站（OneAPI/NewAPI/OpenRouter/Gemini Relay）在 HTTP 200 响应体或 SSE 帧内嵌的 `{"error": ...}`，
    /// 映射出准确状态码以透出真实错误并正确触发 Auto-Failover 备用渠道切换。
    private func streamAnthropicWithFallback(
        prompt: String,
        turns: [AIChatTurn] = [],
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        config: AIConfig,
        onUsage: ((AITokenUsage) -> Void)? = nil,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        let wantThinking = thinkingMode != .off && thinkingMode != .auto
        do {
            try await performAnthropicMessagesStream(
                prompt: prompt,
                turns: turns,
                userContentBlocksOverride: nil,
                systemInstruction: systemInstruction,
                model: model,
                thinkingMode: thinkingMode,
                includeThinking: wantThinking,
                config: config,
                onUsage: onUsage,
                yield: yield
            )
        } catch AIClientError.httpError(let code, _) where code == 400 && wantThinking {
            // 部分旧 Claude 模型不支持 Extended Thinking，自动剥离 thinking 字段重试
            try await performAnthropicMessagesStream(
                prompt: prompt,
                turns: turns,
                userContentBlocksOverride: nil,
                systemInstruction: systemInstruction,
                model: model,
                thinkingMode: .off,
                includeThinking: false,
                config: config,
                onUsage: onUsage,
                yield: yield
            )
        }
    }

    private func streamAnthropicVision(
        base64Image: String,
        mimeType: String,
        prompt: String,
        systemInstruction: String,
        model: String,
        config: AIConfig,
        onUsage: ((AITokenUsage) -> Void)? = nil,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        let blocks: [[String: Any]] = [
            [
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": mimeType,
                    "data": base64Image,
                ],
            ],
            ["type": "text", "text": prompt],
        ]
        try await performAnthropicMessagesStream(
            prompt: prompt,
            turns: [],
            userContentBlocksOverride: blocks,
            systemInstruction: systemInstruction,
            model: model,
            thinkingMode: .off,
            includeThinking: false,
            config: config,
            onUsage: onUsage,
            yield: yield
        )
    }

    private func performAnthropicMessagesStream(
        prompt: String,
        turns: [AIChatTurn],
        userContentBlocksOverride: [[String: Any]]?,
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        includeThinking: Bool,
        config: AIConfig,
        onUsage: ((AITokenUsage) -> Void)?,
        yield: @escaping (AIStreamChunk) -> Void
    ) async throws {
        var base = config.anthropicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = AIConfig.defaultAnthropicBaseURL }
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint: String
        if base.hasSuffix("/messages") {
            endpoint = base
        } else if base.hasSuffix("/v1") {
            endpoint = "\(base)/messages"
        } else {
            endpoint = "\(base)/v1/messages"
        }
        guard let url = URL(string: endpoint) else { throw AIClientError.invalidEndpoint }

        var request = makeRequest(url: url, method: "POST")
        if !config.activeAPIKey.isEmpty {
            request.setValue(config.activeAPIKey, forHTTPHeaderField: "x-api-key")
        }
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in config.customHeaders where !k.isEmpty {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let payload = Self.buildAnthropicMessagesPayload(
            prompt: prompt,
            turns: turns,
            userContentBlocksOverride: userContentBlocksOverride,
            systemInstruction: systemInstruction,
            model: model,
            thinkingMode: thinkingMode,
            includeThinking: includeThinking,
            config: config
        )
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await performBytesRequest(request)
        guard let http = response as? HTTPURLResponse else { throw AIClientError.invalidEndpoint }
        guard (200..<300).contains(http.statusCode) else {
            let errBody = try await readAllText(bytes)
            throw AIClientError.httpError(http.statusCode, Self.extractErrorMessage(errBody))
        }

        var yieldedAnswer = false
        var sawSSE = false
        var rawNonSSE = ""
        var splitter = ThinkTagStreamSplitter()

        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.hasPrefix("data:") {
                sawSSE = true
                let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                guard !jsonStr.isEmpty, jsonStr != "[DONE]",
                      let data = jsonStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let usage = Self.parseAnthropicUsage(from: obj) {
                    onUsage?(usage)
                }
                let evType = (obj["type"] as? String) ?? ""
                if evType == "content_block_delta", let delta = obj["delta"] as? [String: Any] {
                    let dtype = (delta["type"] as? String) ?? ""
                    if dtype == "thinking_delta", let th = delta["thinking"] as? String, !th.isEmpty {
                        yield(.thought(th))
                    } else if dtype == "text_delta", let txt = delta["text"] as? String, !txt.isEmpty {
                        for item in splitter.push(txt) {
                            if case .answer = item { yieldedAnswer = true }
                            yield(item)
                        }
                    }
                } else if let embedded = Self.extractEmbeddedStreamError(from: obj) {
                    throw AIClientError.httpError(embedded.code, embedded.message)
                }
            } else if !sawSSE && rawNonSSE.count < 65536 {
                rawNonSSE += line
            }
        }

        // 兜底：部分代理忽略 stream:true 直接返回非流式 Messages JSON
        if !sawSSE && !rawNonSSE.isEmpty,
           let data = rawNonSSE.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let embedded = Self.extractEmbeddedStreamError(from: obj) {
                throw AIClientError.httpError(embedded.code, embedded.message)
            }
            if let usage = Self.parseAnthropicUsage(from: obj) {
                onUsage?(usage)
            }
            if let blocks = obj["content"] as? [[String: Any]] {
                for b in blocks {
                    let btype = (b["type"] as? String) ?? ""
                    if btype == "thinking", let th = b["thinking"] as? String, !th.isEmpty {
                        yield(.thought(th))
                    } else if btype == "text", let txt = b["text"] as? String, !txt.isEmpty {
                        for item in splitter.push(txt) {
                            if case .answer = item { yieldedAnswer = true }
                            yield(item)
                        }
                    }
                }
            }
        }

        for item in splitter.finish() {
            if case .answer = item { yieldedAnswer = true }
            yield(item)
        }
        if !yieldedAnswer { throw AIClientError.emptyResponse }
    }

    func readAllText(_ bytes: URLSession.AsyncBytes) async throws -> String {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > 4096 { break }
        }
        // 使用有容错 UTF-8 解码，避免中文错误报文在 4096 字节处截断多字节序列时整段退化为空串
        return String(decoding: data, as: UTF8.self)
    }

    static func extractErrorMessage(_ body: String) -> String {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return body.isEmpty ? "未知错误" : String(body.prefix(160))
        }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            return msg
        }
        if let msg = obj["message"] as? String {
            return msg
        }
        return body.isEmpty ? "未知错误" : String(body.prefix(160))
    }
}
