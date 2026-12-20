import Foundation

extension AIClient {
    /// 纯函数：解析 Anthropic `GET /v1/models` 响应体。
    static func parseAnthropicModelsPayload(_ data: Data) -> [AIModelInfo] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var out: [AIModelInfo] = []
        for item in list {
            let id = ((item["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            let display = ((item["display_name"] as? String) ?? id).trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(AIModelInfo(
                id: id,
                displayName: display.isEmpty ? id : display,
                supportsThinking: Self.modelLikelySupportsThinking(id),
                contextLength: 200_000,
                provider: .anthropic,
                isChatModel: true,
                ownedBy: "Anthropic"
            ))
        }
        return out
    }

    static func sortFetchedModels(_ models: [AIModelInfo], preferDescendingID: Bool) -> [AIModelInfo] {
        models.sorted { a, b in
            if a.isChatModel != b.isChatModel { return a.isChatModel }
            if a.supportsThinking != b.supportsThinking { return a.supportsThinking }
            return preferDescendingID
                ? a.id.localizedStandardCompare(b.id) == .orderedDescending
                : a.id.localizedStandardCompare(b.id) == .orderedAscending
        }
    }

    static func isLikelyNonChatModel(_ modelID: String) -> Bool {
        let lower = modelID.lowercased()
        let nonChatMarkers = [
            "embedding", "embed-", "-embed", "bge-", "gte-", "e5-", "rerank",
            "whisper", "transcribe", "dall-e", "flux", "stable-diffusion", "sdxl", "kolors",
            "moderation", "aqa", "imagen", "veo", "sora", "midjourney",
            "tts-", "-tts", "cosyvoice", "fish-speech", "sensevoice", "funasr"
        ]
        if lower == "tts-1" || lower == "tts-1-hd" { return true }
        return nonChatMarkers.contains { lower.contains($0) }
    }

    static func parseGeminiModelsPage(_ data: Data, includeNonChat: Bool = true) -> ModelPageResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return ModelPageResult(models: [], nextPageToken: nil, hasMore: false, lastID: nil, nextURL: nil)
        }
        guard let obj = root as? [String: Any] else {
            // 某些代理直接返回顶层数组
            return parseOpenAIModelsPage(data, includeNonChat: includeNonChat)
        }
        guard let list = obj["models"] as? [[String: Any]] else {
            // 兼容部分 Gemini 中转站返回 OpenAI 风格的 {"data": [...]} 结构
            if obj["data"] != nil {
                let openAIPage = parseOpenAIModelsPage(data, includeNonChat: includeNonChat)
                let remapped = openAIPage.models.map { m in
                    AIModelInfo(
                        id: m.id,
                        displayName: m.displayName,
                        supportsThinking: m.supportsThinking,
                        contextLength: m.contextLength,
                        provider: .gemini,
                        isChatModel: m.isChatModel,
                        ownedBy: m.ownedBy
                    )
                }
                return ModelPageResult(
                    models: remapped,
                    nextPageToken: openAIPage.nextPageToken,
                    hasMore: openAIPage.hasMore,
                    lastID: openAIPage.lastID,
                    nextURL: openAIPage.nextURL
                )
            }
            return ModelPageResult(models: [], nextPageToken: nil, hasMore: false, lastID: nil, nextURL: nil)
        }

        var seen = Set<String>()
        var results: [AIModelInfo] = []
        for item in list {
            let rawName = (item["name"] as? String) ?? (item["id"] as? String) ?? ""
            let trimmedRaw = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedRaw.isEmpty else { continue }
            let cleanID = trimmedRaw.hasPrefix("models/") ? String(trimmedRaw.dropFirst("models/".count)) : trimmedRaw
            guard !cleanID.isEmpty, seen.insert(cleanID).inserted else { continue }

            var isChat = !Self.isLikelyNonChatModel(cleanID)
            if let methods = item["supportedGenerationMethods"] as? [String], !methods.isEmpty {
                let supportsGen = methods.contains("generateContent") || methods.contains("bidiGenerateContent")
                if !supportsGen { isChat = false }
            }
            if !includeNonChat && !isChat { continue }

            let display = (item["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let inputLimit = (item["inputTokenLimit"] as? Int) ?? (item["context_length"] as? Int)
            let supportsThinking = Self.modelLikelySupportsThinking(cleanID) || (item["thinking"] as? Bool == true)
            results.append(AIModelInfo(
                id: cleanID,
                displayName: (display?.isEmpty == false) ? display! : cleanID,
                supportsThinking: supportsThinking,
                contextLength: inputLimit,
                provider: .gemini,
                isChatModel: isChat,
                ownedBy: "Google"
            ))
        }

        let nextToken = (obj["nextPageToken"] as? String) ?? (obj["next_page_token"] as? String)
        return ModelPageResult(
            models: results,
            nextPageToken: (nextToken?.isEmpty == false) ? nextToken : nil,
            hasMore: (nextToken?.isEmpty == false),
            lastID: results.last?.id,
            nextURL: nil
        )
    }

    static func parseGeminiModelsPayload(_ data: Data, includeNonChat: Bool = false) -> [AIModelInfo] {
        let page = parseGeminiModelsPage(data, includeNonChat: includeNonChat)
        return sortFetchedModels(page.models, preferDescendingID: true)
    }

    static func parseOpenAIModelsPage(_ data: Data, includeNonChat: Bool = true) -> ModelPageResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return ModelPageResult(models: [], nextPageToken: nil, hasMore: false, lastID: nil, nextURL: nil)
        }

        var rawItems: [Any] = []
        var obj: [String: Any] = [:]

        if let dict = root as? [String: Any] {
            obj = dict
            if let arr = dict["data"] as? [Any] {
                rawItems = arr
            } else if let nested = dict["data"] as? [String: Any] {
                rawItems = (nested["models"] as? [Any])
                    ?? (nested["list"] as? [Any])
                    ?? (nested["items"] as? [Any])
                    ?? (nested["data"] as? [Any])
                    ?? []
            } else if let arr = dict["models"] as? [Any] {
                rawItems = arr
            } else if let arr = dict["items"] as? [Any] {
                rawItems = arr
            } else if let arr = dict["list"] as? [Any] {
                rawItems = arr
            } else if let arr = dict["result"] as? [Any] {
                rawItems = arr
            } else if let arr = dict["results"] as? [Any] {
                rawItems = arr
            }
        } else if let arr = root as? [Any] {
            rawItems = arr
        }

        var seen = Set<String>()
        var results: [AIModelInfo] = []
        for entry in rawItems {
            if let strID = entry as? String {
                let id = strID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, seen.insert(id).inserted else { continue }
                let isChat = !Self.isLikelyNonChatModel(id)
                if !includeNonChat && !isChat { continue }
                results.append(AIModelInfo(
                    id: id,
                    displayName: id,
                    supportsThinking: Self.modelLikelySupportsThinking(id),
                    contextLength: nil,
                    provider: .openAICompatible,
                    isChatModel: isChat,
                    ownedBy: nil
                ))
                continue
            }

            guard let item = entry as? [String: Any] else { continue }
            let rawID = (item["id"] as? String)
                ?? (item["model"] as? String)
                ?? (item["name"] as? String)
                ?? ""
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }

            let isChat = !Self.isLikelyNonChatModel(id)
            if !includeNonChat && !isChat { continue }

            let rawDisplay = (item["name"] as? String)
                ?? (item["display_name"] as? String)
                ?? (item["displayName"] as? String)
                ?? (item["title"] as? String)
            let display = (rawDisplay?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? rawDisplay!.trimmingCharacters(in: .whitespacesAndNewlines)
                : id

            let ownedBy = (item["owned_by"] as? String)
                ?? (item["provider"] as? String)
                ?? (item["organization"] as? String)

            let topProvider = item["top_provider"] as? [String: Any]
            let ctx = (item["context_length"] as? Int)
                ?? (item["max_model_len"] as? Int)
                ?? (item["context_window"] as? Int)
                ?? (item["max_context_length"] as? Int)
                ?? (item["input_token_limit"] as? Int)
                ?? (topProvider?["context_length"] as? Int)

            let supportedParams = (item["supported_parameters"] as? [String]) ?? []
            let paramThinking = supportedParams.contains("reasoning") || supportedParams.contains("include_reasoning")
            let supportsThinking = Self.modelLikelySupportsThinking(id)
                || Self.modelLikelySupportsThinking(display)
                || (item["reasoning"] as? Bool == true)
                || paramThinking

            results.append(AIModelInfo(
                id: id,
                displayName: display,
                supportsThinking: supportsThinking,
                contextLength: ctx,
                provider: .openAICompatible,
                isChatModel: isChat,
                ownedBy: ownedBy
            ))
        }

        let nextToken = (obj["next_page_token"] as? String)
            ?? (obj["nextPageToken"] as? String)
            ?? (obj["next_cursor"] as? String)
            ?? (obj["nextCursor"] as? String)
        let hasMore = (obj["has_more"] as? Bool) ?? (obj["hasMore"] as? Bool) ?? false
        let lastID = (obj["last_id"] as? String) ?? (obj["lastId"] as? String) ?? results.last?.id
        let nextURL = obj["next"] as? String
        return ModelPageResult(
            models: results,
            nextPageToken: (nextToken?.isEmpty == false) ? nextToken : nil,
            hasMore: hasMore,
            lastID: lastID,
            nextURL: (nextURL?.isEmpty == false) ? nextURL : nil
        )
    }

    static func parseOpenAIModelsPayload(_ data: Data, includeNonChat: Bool = false) -> [AIModelInfo] {
        let page = parseOpenAIModelsPage(data, includeNonChat: includeNonChat)
        return page.models.sorted { $0.id < $1.id }
    }

    static func parseOllamaTagsPayload(_ data: Data) -> [AIModelInfo] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["models"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { item in
            let name = ((item["name"] as? String) ?? (item["model"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let isChat = !Self.isLikelyNonChatModel(name)
            return AIModelInfo(
                id: name,
                displayName: name,
                supportsThinking: Self.modelLikelySupportsThinking(name),
                contextLength: nil,
                provider: .openAICompatible,
                isChatModel: isChat,
                ownedBy: "Ollama"
            )
        }
    }

    static func modelLikelySupportsThinking(_ modelID: String) -> Bool {
        let lower = modelID.lowercased()
        let hints = ["reasoner", "-r1", "qwq", "thinking", "qwen3", "gemini-2.5", "gemini-3", "gemini-4", "o1", "o3", "o4", "gpt-5", "claude-3-7", "claude-sonnet-4", "claude-opus-4", "claude-4", "glm-z1", "hunyuan-t1", "kimi-k2-thinking", "doubao-seed-1-6-thinking"]
        return hints.contains { lower.contains($0) }
    }

    static func shouldTriggerFailover(for error: Error, featureTag: String = "") -> Bool {
        // 连接测试只测被测的服务，不能让备用服务替它回答
        if featureTag == AITaskRouter.connectivityTestTag { return false }
        if error is CancellationError { return false }
        if case let AIClientError.httpError(code, _) = error {
            return code == 402 || code == 429 || (500...599).contains(code)
        }
        if error is URLError { return true }
        return false
    }


    /// Key 本身的问题（无效、余额不足、没有权限、被限流）：同一服务换下一个 Key 可能就好了
    static func isKeyLevelFailure(_ error: Error) -> Bool {
        if case let AIClientError.httpError(code, _) = error {
            return code == 401 || code == 402 || code == 403 || code == 429
        }
        return false
    }

    static func mergeSystem(base: String, custom: String, allowMarkdown: Bool = false) -> String {
        var cfg = AIConfig.load()
        cfg.customPersonaPrompt = custom
        return mergeSystem(base: base, userPrompt: "", config: cfg, allowMarkdown: allowMarkdown)
    }

    static func mergeSystem(base: String, config: AIConfig, allowMarkdown: Bool = false, includePersonalContext: Bool = true) -> String {
        mergeSystem(base: base, userPrompt: "", config: config, allowMarkdown: allowMarkdown, includePersonalContext: includePersonalContext)
    }

    /// 合并结果：最终系统提示词 + 本次是否真的注入了个人上下文（供出网审计区分）。
    struct MergedSystemPayload: Equatable {
        let text: String
        let personalContextIncluded: Bool
    }

    static func mergeSystem(
        base: String,
        userPrompt: String,
        config: AIConfig,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true
    ) -> String {
        mergedSystem(
            base: base,
            userPrompt: userPrompt,
            config: config,
            allowMarkdown: allowMarkdown,
            includePersonalContext: includePersonalContext
        ).text
    }

    static func mergedSystem(
        base: String,
        userPrompt: String,
        config: AIConfig,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true
    ) -> MergedSystemPayload {
        let outputRule = "\n" + (allowMarkdown ? AITextSanitizer.richMarkdownOutputRule : AITextSanitizer.plainTextOutputRule)
        // 无痕模式：即使 .callAI 仍被允许发起显式请求，也绝不附带人设、知识卡、习惯、认知记忆、Obsidian 回忆或时空位置等个人上下文。
        let isIncognito = LingxiSettings.load().incognitoModeEnabled
        if !includePersonalContext || isIncognito {
            return MergedSystemPayload(text: base + outputRule, personalContextIncluded: false)
        }
        let settingsSnapshot = LingxiSettings.load()
        let geoAllowed = settingsSnapshot.aiGeoContextEnabled
        let templateHasSensitiveVar = base.contains("{{剪贴板}}") || base.contains("{{当前")
        var result = DynamicTemplateEngine.containsVariables(base)
            ? DynamicTemplateEngine.render(base, allowClipboard: true, allowGeo: geoAllowed)
            : base
        var didAppendPersonalContext = templateHasSensitiveVar && result != base
        let sceneRule = config.activeScenePersona.systemRule
        if !sceneRule.isEmpty {
            result += "\n【当前沟通对象与场景】\(sceneRule)"
            didAppendPersonalContext = true
        }
        let extra = config.customPersonaPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty {
            result += "\n【用户附加人设偏好】\(extra)"
            didAppendPersonalContext = true
        }
        let dnaBlock = config.styleDNA.promptConstraintBlock()
        if !dnaBlock.isEmpty {
            result += "\n【个人文风 DNA 约束】\n\(dnaBlock)"
            didAppendPersonalContext = true
        }
        // 端侧 RAG-Lite：结合当前沟通场景与用户提问关键词相关性动态筛选 Top-4 知识卡，既精准又省 Token
        let matchedCards = PersonalContextCard.selectRelevantCards(
            from: config.contextCards,
            query: userPrompt,
            scene: config.activeScenePersona,
            limit: 4
        )
        if !matchedCards.isEmpty {
            let cardsText = matchedCards.map { "[\($0.card.title)] \($0.card.content)" }.joined(separator: "\n")
            result += "\n【用户背景知识卡片（按相关性动态检索）】\n\(cardsText)"
            didAppendPersonalContext = true
        }
        let habitSuffix = TypingHabitTracker.shared.personalHabitSystemPromptSuffix()
        if !habitSuffix.isEmpty {
            result += "\n\(habitSuffix)"
            didAppendPersonalContext = true
        }
        let cognitiveBlock = AICognitiveMemoryDB.shared.promptContextBlock(limit: 6)
        if !cognitiveBlock.isEmpty {
            result += "\n【灵犀 AI 本地 SQLite 长期认知记忆库（懂你档案）】\n\(cognitiveBlock)"
            didAppendPersonalContext = true
        }
        let obsidianGraphBlock = ObsidianMemoryVaultEngine.recallPromptContextBlock(
            query: userPrompt,
            scene: config.activeScenePersona.shortTitle,
            db: .shared,
            limit: 6
        )
        if !obsidianGraphBlock.isEmpty {
            result += "\n【Obsidian 双链知识图谱按需召回记忆（2-Hop Graph-RAG）】\n\(obsidianGraphBlock)"
            didAppendPersonalContext = true
        }
        if LingxiSettings.load().aiGeoContextEnabled {
            let geoSuffix = GeoLocationContext.load().aiTimeLocationPromptSuffix()
            if !geoSuffix.isEmpty {
                result += "\n\(geoSuffix)"
                didAppendPersonalContext = true
            }
        }
        // 按场景区分输出格式规则：键盘聊天直发强制纯文本，App 富文本工作台则放行标题/代码块等 Markdown 结构
        return MergedSystemPayload(text: result + outputRule, personalContextIncluded: didAppendPersonalContext)
    }

    /// 最终出网文本载荷：经过完整系统提示合并（含个人上下文，无痕模式自动省略）与护盾统一脱敏后的结果。
    struct OutboundTextPayload: Equatable {
        let turns: [AIChatTurn]
        let systemPrompt: String
        let mapping: [String: String]
        let hits: [AIPrivacyShield.RedactionHit]
        let personalContextIncluded: Bool
    }

    /// 文本对话出网前处理：先合并系统提示，再让 turns 与 system prompt 在同一护盾会话内共享占位符映射。
    static func prepareTextPayload(
        turns: [AIChatTurn],
        systemInstruction: String,
        config: AIConfig,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true,
        userPromptOverride: String? = nil
    ) -> OutboundTextPayload {
        let userPrompt = userPromptOverride ?? turns.last?.content ?? ""
        let merged = mergedSystem(
            base: systemInstruction,
            userPrompt: userPrompt,
            config: config,
            allowMarkdown: allowMarkdown,
            includePersonalContext: includePersonalContext
        )
        guard config.privacyShieldEnabled else {
            return OutboundTextPayload(
                turns: turns,
                systemPrompt: merged.text,
                mapping: [:],
                hits: [],
                personalContextIncluded: merged.personalContextIncluded
            )
        }
        let redacted = AIPrivacyShield.sanitizePayload(
            turns: turns,
            systemPrompt: merged.text,
            customTerms: config.privacyCustomTerms,
            style: config.privacyMaskingStyle
        )
        return OutboundTextPayload(
            turns: redacted.turns,
            systemPrompt: redacted.systemPrompt,
            mapping: redacted.mapping,
            hits: redacted.hits,
            personalContextIncluded: merged.personalContextIncluded
        )
    }

    // MARK: - 跨协议思考参数组装器（纯函数，可直接单元测试）

    static func geminiThinkingPayload(model: String, mode: AIThinkingMode, budget: Int) -> [String: Any] {
        let lower = model.lowercased()
        let isLegacy25 = lower.contains("gemini-2.5") || lower.contains("2.0-flash-thinking")
        if isLegacy25 {
            switch mode {
            case .off: return ["thinking_budget": 0]
            case .auto: return ["thinking_budget": -1]
            case .minimal: return ["thinking_budget": 512]
            case .low: return ["thinking_budget": 1024]
            case .medium: return ["thinking_budget": 4096]
            case .high: return ["thinking_budget": 8192]
            case .customBudget: return ["thinking_budget": max(0, min(24576, budget))]
            }
        } else {
            switch mode {
            case .off: return ["thinking_level": "minimal"]
            case .auto:
                if let known = GeminiModelOption(rawValue: model) {
                    return ["thinking_level": known.defaultThinkingLevel]
                }
                return [:]
            case .minimal: return ["thinking_level": "minimal"]
            case .low: return ["thinking_level": "low"]
            case .medium: return ["thinking_level": "medium"]
            case .high: return ["thinking_level": "high"]
            case .customBudget:
                let mapped = budget <= 1024 ? "low" : (budget <= 4096 ? "medium" : "high")
                return ["thinking_level": mapped]
            }
        }
    }

    static func openAIThinkingExtraBody(model: String, baseURL: String, mode: AIThinkingMode, budget: Int) -> [String: Any] {
        guard mode != .auto else { return [:] }
        let lowerModel = model.lowercased()
        let lowerURL = baseURL.lowercased()

        // OpenAI o1 / o3 / o4 / gpt-5 或 Gemini OpenAI 兼容层
        if lowerModel.hasPrefix("o1") || lowerModel.hasPrefix("o3") || lowerModel.hasPrefix("o4") || lowerModel.contains("gpt-5") || lowerURL.contains("googleapis.com") {
            switch mode {
            case .off, .minimal: return ["reasoning_effort": "low"]
            case .low: return ["reasoning_effort": "low"]
            case .medium: return ["reasoning_effort": "medium"]
            case .high, .customBudget: return ["reasoning_effort": "high"]
            case .auto: return [:]
            }
        }

        // Qwen / DashScope / SiliconFlow / 本地 Ollama
        if lowerModel.contains("qwen") || lowerModel.contains("qwq") || lowerURL.contains("dashscope") || lowerURL.contains("siliconflow") {
            if mode == .off {
                return ["enable_thinking": false]
            }
            var extra: [String: Any] = ["enable_thinking": true]
            if mode == .customBudget {
                extra["thinking_budget"] = max(256, min(32768, budget))
            }
            return extra
        }

        return [:]
    }

    /// 判断是否为 OpenAI o1/o3/o4/gpt-5 等推理模型（要求使用 `max_completion_tokens` 且可能拒绝 `temperature`/`top_p`）。
    static func isOpenAIReasoningModel(_ model: String) -> Bool {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = lower.split(separator: "/").last.map(String.init) ?? lower
        return tail.hasPrefix("o1") || tail.hasPrefix("o3") || tail.hasPrefix("o4") || tail.hasPrefix("gpt-5")
    }

    /// 纯函数：解析 OpenAI 响应体中的真实 Token 统计（供账本与单测使用）。
    static func parseOpenAIUsage(from obj: [String: Any]) -> AITokenUsage? {
        guard let usage = obj["usage"] as? [String: Any] else { return nil }
        let p = usage["prompt_tokens"] as? Int
        let c = usage["completion_tokens"] as? Int
        let details = usage["completion_tokens_details"] as? [String: Any]
        let r = details?["reasoning_tokens"] as? Int
        if p == nil && c == nil && r == nil { return nil }
        return AITokenUsage(promptTokens: p, completionTokens: c, reasoningTokens: r)
    }

    /// 纯函数：解析 Gemini `usageMetadata` 中的真实 Token 统计（供账本与单测使用）。
    static func parseGeminiUsage(from obj: [String: Any]) -> AITokenUsage? {
        guard let meta = obj["usageMetadata"] as? [String: Any] else { return nil }
        let p = meta["promptTokenCount"] as? Int
        let c = meta["candidatesTokenCount"] as? Int
        let r = meta["thoughtsTokenCount"] as? Int
        if p == nil && c == nil && r == nil { return nil }
        return AITokenUsage(promptTokens: p, completionTokens: c, reasoningTokens: r)
    }

    /// 纯函数：构建 OpenAI Chat Completions 请求载荷，自动适配 o1/o3/o4/gpt-5 推理模型与多轮对话。
    static func buildOpenAIChatPayload(
        prompt: String,
        turns: [AIChatTurn] = [],
        userContentOverride: Any? = nil,
        systemInstruction: String,
        model: String,
        extraBody: [String: Any],
        config: AIConfig,
        stripSamplingParams: Bool = false,
        includeStreamUsage: Bool = true
    ) -> [String: Any] {
        let resolvedModel = model.isEmpty ? "deepseek-chat" : model
        let reasoningModel = isOpenAIReasoningModel(resolvedModel)
        var messages: [[String: Any]] = [
            ["role": reasoningModel ? "developer" : "system", "content": systemInstruction]
        ]
        if let override = userContentOverride {
            messages.append(["role": "user", "content": override])
        } else if !turns.isEmpty {
            for t in turns {
                let role = (t.role == "assistant") ? "assistant" : "user"
                messages.append(["role": role, "content": t.content])
            }
        } else {
            messages.append(["role": "user", "content": prompt])
        }

        var payload: [String: Any] = [
            "model": resolvedModel,
            "messages": messages,
            "stream": true,
        ]
        if includeStreamUsage {
            payload["stream_options"] = ["include_usage": true]
        }
        if reasoningModel {
            payload["max_completion_tokens"] = config.maxOutputTokens
        } else {
            payload["max_tokens"] = config.maxOutputTokens
            if !stripSamplingParams {
                payload["temperature"] = config.temperature
                payload["top_p"] = config.topP
            }
        }
        for (k, v) in extraBody {
            payload[k] = v
        }
        return payload
    }

    static func extractEmbeddedStreamError(from obj: [String: Any]) -> (code: Int, message: String)? {
        guard let err = obj["error"] as? [String: Any] else { return nil }
        let msg = ((err["message"] as? String) ?? (err["msg"] as? String) ?? (err["type"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty || err["code"] != nil else { return nil }
        if let intCode = err["code"] as? Int, (400...599).contains(intCode) {
            return (intCode, msg.isEmpty ? "上游返回错误 (\(intCode))" : msg)
        }
        if let strCode = err["code"] as? String, let intCode = Int(strCode), (400...599).contains(intCode) {
            return (intCode, msg.isEmpty ? "上游返回错误 (\(intCode))" : msg)
        }
        let lower = (msg + " " + ((err["type"] as? String) ?? "") + " " + ((err["status"] as? String) ?? "")).lowercased()
        let inferredCode: Int
        if lower.contains("rate_limit") || lower.contains("rate limit") || lower.contains("resource_exhausted") || lower.contains("too many") || lower.contains("限流") {
            inferredCode = 429
        } else if lower.contains("insufficient") || lower.contains("quota") || lower.contains("balance") || lower.contains("billing") || lower.contains("余额不足") || lower.contains("额度") {
            inferredCode = 402
        } else if lower.contains("overloaded") || lower.contains("unavailable") || lower.contains("service_unavailable") || lower.contains("过载") {
            inferredCode = 503
        } else if lower.contains("bad_gateway") || lower.contains("upstream") || lower.contains("timeout") || lower.contains("超时") {
            inferredCode = 502
        } else if lower.contains("unauthorized") || lower.contains("invalid_api_key") || lower.contains("authentication") {
            inferredCode = 401
        } else {
            inferredCode = 500
        }
        return (inferredCode, msg.isEmpty ? "上游通道异常" : msg)
    }

    // MARK: - Anthropic Claude 原生 Messages API（/v1/messages + Extended Thinking + 原生 Vision）

    /// 纯函数：解析 Anthropic SSE (`message_start` / `message_delta`) 的 Token 消耗。
    static func parseAnthropicUsage(from obj: [String: Any]) -> AITokenUsage? {
        if let msg = obj["message"] as? [String: Any],
           let usage = msg["usage"] as? [String: Any] {
            let input = usage["input_tokens"] as? Int
            let output = usage["output_tokens"] as? Int
            if input != nil || output != nil {
                return AITokenUsage(promptTokens: input, completionTokens: output, reasoningTokens: nil)
            }
        }
        if let usage = obj["usage"] as? [String: Any] {
            let input = usage["input_tokens"] as? Int
            let output = usage["output_tokens"] as? Int
            if input != nil || output != nil {
                return AITokenUsage(promptTokens: input, completionTokens: output, reasoningTokens: nil)
            }
        }
        return nil
    }

    /// 纯函数：构造 Anthropic `/v1/messages` 请求体（严格遵守连续同角色合并、Extended Thinking 预算与温度互斥规则）。
    static func buildAnthropicMessagesPayload(
        prompt: String,
        turns: [AIChatTurn] = [],
        userContentBlocksOverride: [[String: Any]]? = nil,
        systemInstruction: String,
        model: String,
        thinkingMode: AIThinkingMode,
        includeThinking: Bool,
        config: AIConfig
    ) -> [String: Any] {
        let resolvedModel = model.isEmpty ? AIConfig.defaultAnthropicModel : model
        var messages: [[String: Any]] = []

        if let blocks = userContentBlocksOverride {
            messages.append(["role": "user", "content": blocks])
        } else if !turns.isEmpty {
            for t in turns {
                let role = (t.role == "assistant") ? "assistant" : "user"
                if let last = messages.last,
                   (last["role"] as? String) == role,
                   let prevText = last["content"] as? String {
                    messages[messages.count - 1]["content"] = prevText + "\n\n" + t.content
                } else {
                    messages.append(["role": role, "content": t.content])
                }
            }
            if (messages.first?["role"] as? String) != "user" {
                messages.insert(["role": "user", "content": prompt.isEmpty ? "请继续" : prompt], at: 0)
            }
        } else {
            messages.append(["role": "user", "content": prompt])
        }

        let budget: Int? = {
            guard includeThinking else { return nil }
            switch thinkingMode {
            case .off, .auto: return nil
            case .minimal: return 1024
            case .low: return 1536
            case .medium: return 4096
            case .high: return 8192
            case .customBudget: return max(1024, min(24576, config.thinkingBudget))
            }
        }()

        var maxTok = max(256, config.maxOutputTokens)
        var payload: [String: Any] = [
            "model": resolvedModel,
            "system": systemInstruction,
            "messages": messages,
            "stream": true,
        ]
        if let budget {
            maxTok = max(maxTok, budget + 1024)
            payload["thinking"] = ["type": "enabled", "budget_tokens": budget]
            // Anthropic API 规范：启用 Extended Thinking 时不可同时传自定义 temperature / top_p
        } else {
            payload["temperature"] = min(1.0, max(0.0, config.temperature))
        }
        payload["max_tokens"] = maxTok
        return payload
    }
}
