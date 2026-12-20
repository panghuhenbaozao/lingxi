import Foundation

extension AIClient {
    // MARK: - 动态拉取可用模型列表（全分页 + 全协议格式 + 100% 保留完整模型 ID 与显示名）

    struct ModelPageResult: Equatable {
        let models: [AIModelInfo]
        let nextPageToken: String?
        let hasMore: Bool
        let lastID: String?
        let nextURL: String?
    }

    func fetchModels(config: AIConfig = AIConfig.load()) async throws -> [AIModelInfo] {
        guard config.isConfigured else {
            throw AIClientError.missingAPIKey
        }
        switch config.provider {
        case .gemini:
            return try await fetchGeminiModels(config: config)
        case .openAICompatible:
            return try await fetchOpenAICompatibleModels(config: config)
        case .anthropic:
            return try await fetchAnthropicModels(config: config)
        }
    }

    private func fetchGeminiModels(config: AIConfig) async throws -> [AIModelInfo] {
        var base = config.geminiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = AIConfig.defaultGeminiBaseURL }
        while base.hasSuffix("/") { base.removeLast() }
        let baseEndpoint: String
        if base.hasSuffix("/models") {
            baseEndpoint = base
        } else if base.hasSuffix("/v1beta") || base.hasSuffix("/v1") {
            baseEndpoint = "\(base)/models"
        } else {
            baseEndpoint = "\(base)/v1beta/models"
        }

        var useQueryKeyAuth = false
        var pageToken: String? = nil
        var seenTokens = Set<String>()
        var seenIDs = Set<String>()
        var collected: [AIModelInfo] = []

        for pageIndex in 0..<15 {
            guard var comps = URLComponents(string: baseEndpoint) else {
                throw AIClientError.invalidEndpoint
            }
            var items = comps.queryItems ?? []
            items.removeAll { $0.name == "pageSize" || $0.name == "pageToken" || $0.name == "key" }
            items.append(URLQueryItem(name: "pageSize", value: "1000"))
            if let token = pageToken, !token.isEmpty {
                items.append(URLQueryItem(name: "pageToken", value: token))
            }
            if useQueryKeyAuth && !config.activeAPIKey.isEmpty {
                items.append(URLQueryItem(name: "key", value: config.activeAPIKey))
            }
            comps.queryItems = items
            guard let url = comps.url else { throw AIClientError.invalidEndpoint }

            var request = makeRequest(url: url, method: "GET")
            if !config.activeAPIKey.isEmpty {
                request.setValue(config.activeAPIKey, forHTTPHeaderField: "x-goog-api-key")
            }
            if useQueryKeyAuth && !config.activeAPIKey.isEmpty {
                request.setValue("Bearer \(config.activeAPIKey)", forHTTPHeaderField: "Authorization")
            }
            for (k, v) in config.customHeaders where !k.isEmpty {
                request.setValue(v, forHTTPHeaderField: k)
            }

            let (data, response) = try await performDataRequest(request, category: .modelDiscovery)
            guard let http = response as? HTTPURLResponse else {
                throw AIClientError.invalidEndpoint
            }
            if !(200..<300).contains(http.statusCode) {
                // 部分第三方 Gemini 中转站仅接受 ?key= 或 Authorization: Bearer 鉴权，首页 401/403 自动降级重试一次
                if pageIndex == 0 && !useQueryKeyAuth && (http.statusCode == 401 || http.statusCode == 403) {
                    useQueryKeyAuth = true
                    var retryComps = comps
                    var retryItems = retryComps.queryItems ?? []
                    retryItems.append(URLQueryItem(name: "key", value: config.activeAPIKey))
                    retryComps.queryItems = retryItems
                    if let retryURL = retryComps.url {
                        var retryReq = makeRequest(url: retryURL, method: "GET")
                        if !config.activeAPIKey.isEmpty {
                            retryReq.setValue(config.activeAPIKey, forHTTPHeaderField: "x-goog-api-key")
                            retryReq.setValue("Bearer \(config.activeAPIKey)", forHTTPHeaderField: "Authorization")
                        }
                        for (k, v) in config.customHeaders where !k.isEmpty {
                            retryReq.setValue(v, forHTTPHeaderField: k)
                        }
                        let (retryData, retryResp) = try await performDataRequest(retryReq, category: .modelDiscovery)
                        if let retryHTTP = retryResp as? HTTPURLResponse, (200..<300).contains(retryHTTP.statusCode) {
                            let page = Self.parseGeminiModelsPage(retryData, includeNonChat: true)
                            for m in page.models where seenIDs.insert(m.id).inserted {
                                collected.append(m)
                            }
                            if let next = page.nextPageToken, !next.isEmpty, seenTokens.insert(next).inserted {
                                pageToken = next
                                continue
                            }
                            break
                        }
                    }
                }
                if collected.isEmpty {
                    let body = String(data: data, encoding: .utf8) ?? ""
                    throw AIClientError.httpError(http.statusCode, Self.extractErrorMessage(body))
                }
                break
            }

            let page = Self.parseGeminiModelsPage(data, includeNonChat: true)
            for m in page.models where seenIDs.insert(m.id).inserted {
                collected.append(m)
            }
            if let next = page.nextPageToken, !next.isEmpty, seenTokens.insert(next).inserted {
                pageToken = next
            } else {
                break
            }
        }

        return Self.sortFetchedModels(collected, preferDescendingID: true)
    }

    private func fetchOpenAICompatibleModels(config: AIConfig) async throws -> [AIModelInfo] {
        var base = config.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") {
            base = String(base.dropLast("/chat/completions".count))
        }
        let primaryEndpoint = base.hasSuffix("/models") ? base : "\(base)/models"
        var candidateEndpoints = [primaryEndpoint]
        let lowerBase = base.lowercased()
        let hasVersionSegment = lowerBase.contains("/v1") || lowerBase.contains("/v2") || lowerBase.contains("/v3") || lowerBase.contains("/v4") || lowerBase.hasSuffix("/models")
        if !hasVersionSegment {
            candidateEndpoints.append("\(base)/v1/models")
        }

        var lastHTTPCode = 0
        var lastErrorBody = ""

        for endpoint in candidateEndpoints {
            var seenIDs = Set<String>()
            var seenCursors = Set<String>()
            var collected: [AIModelInfo] = []
            var nextRequestURL = URL(string: endpoint)
            var endpointSucceeded = false

            for _ in 0..<15 {
                guard let url = nextRequestURL else { break }
                var request = makeRequest(url: url, method: "GET")
                if !config.activeAPIKey.isEmpty {
                    request.setValue("Bearer \(config.activeAPIKey)", forHTTPHeaderField: "Authorization")
                }
                for (k, v) in config.customHeaders where !k.isEmpty {
                    request.setValue(v, forHTTPHeaderField: k)
                }

                let (data, response) = try await performDataRequest(request, category: .modelDiscovery)
                guard let http = response as? HTTPURLResponse else {
                    throw AIClientError.invalidEndpoint
                }
                lastHTTPCode = http.statusCode
                guard (200..<300).contains(http.statusCode) else {
                    lastErrorBody = String(data: data, encoding: .utf8) ?? ""
                    break
                }

                let page = Self.parseOpenAIModelsPage(data, includeNonChat: true)
                endpointSucceeded = true
                var addedOnThisPage = 0
                for m in page.models where seenIDs.insert(m.id).inserted {
                    collected.append(m)
                    addedOnThisPage += 1
                }

                // 自动翻页（严守同源校验，防止恶意中转通过 next URL 跨源窃取 API Key 与自定义请求头）
                if let explicitNext = page.nextURL, !explicitNext.isEmpty, seenCursors.insert(explicitNext).inserted {
                    if let resolved = URL(string: explicitNext, relativeTo: url)?.absoluteURL,
                       resolved.scheme?.lowercased() == url.scheme?.lowercased(),
                       resolved.host?.lowercased() == url.host?.lowercased(),
                       resolved.port == url.port {
                        nextRequestURL = resolved
                        continue
                    }
                }
                if let token = page.nextPageToken, !token.isEmpty, seenCursors.insert("tok:\(token)").inserted {
                    if var comps = URLComponents(string: endpoint) {
                        var q = comps.queryItems ?? []
                        q.removeAll { $0.name == "page_token" || $0.name == "pageToken" || $0.name == "cursor" }
                        q.append(URLQueryItem(name: "page_token", value: token))
                        comps.queryItems = q
                        nextRequestURL = comps.url
                        continue
                    }
                }
                if page.hasMore, addedOnThisPage > 0, let afterID = page.lastID ?? page.models.last?.id, !afterID.isEmpty,
                   seenCursors.insert("after:\(afterID)").inserted {
                    if var comps = URLComponents(string: endpoint) {
                        var q = comps.queryItems ?? []
                        q.removeAll { $0.name == "after" }
                        q.append(URLQueryItem(name: "after", value: afterID))
                        comps.queryItems = q
                        nextRequestURL = comps.url
                        continue
                    }
                }
                break
            }

            if !collected.isEmpty {
                return Self.sortFetchedModels(collected, preferDescendingID: false)
            }
            if endpointSucceeded && candidateEndpoints.count == 1 {
                break
            }
        }

        // Ollama 兼容兜底：尝试 /api/tags
        if base.contains("11434") || config.isLocalNoKeyEndpoint {
            let root = base.replacingOccurrences(of: "/v1", with: "")
            if let tagsURL = URL(string: "\(root)/api/tags") {
                let tagReq = makeRequest(url: tagsURL, method: "GET")
                let (tagData, tagResp) = try await performDataRequest(tagReq, category: .modelDiscovery)
                if let th = tagResp as? HTTPURLResponse, (200..<300).contains(th.statusCode) {
                    let parsed = Self.parseOllamaTagsPayload(tagData)
                    if !parsed.isEmpty { return parsed }
                }
            }
        }

        if lastHTTPCode == 0 {
            throw AIClientError.invalidEndpoint
        }
        throw AIClientError.httpError(lastHTTPCode, Self.extractErrorMessage(lastErrorBody))
    }

    private func fetchAnthropicModels(config: AIConfig) async throws -> [AIModelInfo] {
        var base = config.anthropicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = AIConfig.defaultAnthropicBaseURL }
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/messages") {
            base = String(base.dropLast("/messages".count))
        }
        let endpoint = base.hasSuffix("/v1") ? "\(base)/models?limit=100" : "\(base)/v1/models?limit=100"
        guard let url = URL(string: endpoint) else { throw AIClientError.invalidEndpoint }

        var request = makeRequest(url: url, method: "GET")
        if !config.activeAPIKey.isEmpty {
            request.setValue(config.activeAPIKey, forHTTPHeaderField: "x-api-key")
        }
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        for (k, v) in config.customHeaders where !k.isEmpty {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let (data, response) = try await performDataRequest(request, category: .modelDiscovery)
        guard let http = response as? HTTPURLResponse else {
            throw AIClientError.invalidEndpoint
        }
        guard (200..<300).contains(http.statusCode) else {
            let errBody = String(data: data, encoding: .utf8) ?? ""
            throw AIClientError.httpError(http.statusCode, Self.extractErrorMessage(errBody))
        }
        let parsed = Self.parseAnthropicModelsPayload(data)
        return Self.sortFetchedModels(parsed, preferDescendingID: true)
    }

}
