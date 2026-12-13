import Foundation

enum AIClientError: LocalizedError {
    case missingAPIKey
    case invalidEndpoint
    case insecureEndpoint
    case httpError(Int, String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "还没有可用的 AI 服务：请在灵犀 App 的「助手」页添加服务并填写 API Key（局域网里的 Ollama、LM Studio 不用填）。"
        case .invalidEndpoint:
            return "AI 接口地址格式无效"
        case .insecureEndpoint:
            // ATS 已在两个 target 移除 NSAllowsArbitraryLoads：公网明文 http 必然被 iOS 直接拦截，
            // 这里提前失败并给出可操作的原因，避免用户看到一句看不懂的联网失败。
            return "公网接口必须使用 https://（iOS 会拦截明文 http://）；只有本机与局域网地址可以保留 http://"
        case .httpError(let code, let message):
            switch code {
            case 401:
                return "接口鉴权失败 (401)：API Key 无效或未授权，请检查是否粘贴完整。\(message.isEmpty ? "" : " (\(message))")"
            case 403:
                return "接口拒绝访问 (403)：当前 Key 无该模型权限、渠道余额不足或地区受限。\(message.isEmpty ? "" : " (\(message))")"
            case 404:
                return "接口或模型不存在 (404)：请检查接口地址是否含 /v1 或重新拉取模型。\(message.isEmpty ? "" : " (\(message))")"
            case 402:
                return "余额不足 (402)：请到服务商控制台充值，或换一个 Key、换一个服务。\(message.isEmpty ? "" : " (\(message))")"
            case 429:
                return "请求过于频繁或额度已耗尽 (429)：\(message)"
            case 500...599:
                return "服务暂时不可用 (\(code))：服务商那边出错了，稍后再试，或在「助手」页设置出错时改用的服务。\(message.isEmpty ? "" : " (\(message))")"
            default:
                return "请求失败 (\(code)): \(message)"
            }
        case .emptyResponse:
            return "模型未返回有效正文内容"
        }
    }
}

/// 流式输出事件：严格分离「思考推理链」与「可直接上屏正文」，绝不把 <think> 草稿混入输入框。
enum AIStreamChunk: Equatable {
    case thought(String)
    case answer(String)
}

/// 跨协议真实 Token 消耗统计（OpenAI `usage` / Gemini `usageMetadata`）。
struct AITokenUsage: Equatable {
    var promptTokens: Int? = nil
    var completionTokens: Int? = nil
    var reasoningTokens: Int? = nil
}

/// 跨分片健壮解析 `<think>...</think>` 标签的状态机，确保任意流式切分都不会泄漏思考草稿。
struct ThinkTagStreamSplitter {
    private var insideThink = false
    private var pending = ""

    mutating func push(_ delta: String) -> [AIStreamChunk] {
        guard !delta.isEmpty else { return [] }
        pending += delta
        var out: [AIStreamChunk] = []

        while !pending.isEmpty {
            if insideThink {
                if let closeRange = pending.range(of: "</think>") {
                    let thoughtPart = String(pending[..<closeRange.lowerBound])
                    if !thoughtPart.isEmpty { out.append(.thought(thoughtPart)) }
                    pending = String(pending[closeRange.upperBound...])
                    insideThink = false
                } else {
                    // 保留末尾可能是不完整的 "</think>" 前缀（最多 7 字符）
                    let keep = min(7, pending.count)
                    let flushCount = pending.count - keep
                    if flushCount > 0 {
                        let idx = pending.index(pending.startIndex, offsetBy: flushCount)
                        out.append(.thought(String(pending[..<idx])))
                        pending = String(pending[idx...])
                    }
                    break
                }
            } else {
                if let openRange = pending.range(of: "<think>") {
                    let answerPart = String(pending[..<openRange.lowerBound])
                    if !answerPart.isEmpty { out.append(.answer(answerPart)) }
                    pending = String(pending[openRange.upperBound...])
                    insideThink = true
                } else {
                    let keep = min(6, pending.count)
                    let flushCount = pending.count - keep
                    if flushCount > 0 {
                        let idx = pending.index(pending.startIndex, offsetBy: flushCount)
                        out.append(.answer(String(pending[..<idx])))
                        pending = String(pending[idx...])
                    }
                    break
                }
            }
        }
        return out
    }

    mutating func finish() -> [AIStreamChunk] {
        guard !pending.isEmpty else { return [] }
        let rem = pending
        pending = ""
        return [insideThink ? .thought(rem) : .answer(rem)]
    }
}

/// 面向用户的 AI 错误解释与恢复建议（遵守三要素文案规则：发生了什么 / 数据安全 / 下一步动作）。
struct AIErrorGuidance: Equatable {
    let title: String
    let reason: String
    let dataSafetyNote: String
    let suggestedAction: String

    var summaryText: String {
        "\(title)：\(reason) \(suggestedAction)"
    }
}

enum AIErrorPresenter {
    static func format(_ error: Error, serviceName: String = "当前 AI 服务") -> String {
        present(error, serviceName: serviceName).summaryText
    }

    static func present(_ error: Error, serviceName: String = "当前 AI 服务") -> AIErrorGuidance {
        if error is CancellationError {
            return AIErrorGuidance(
                title: L10n.tr("ai.error.cancelled.title", fallback: "已取消生成"),
                reason: L10n.tr("ai.error.cancelled.reason", fallback: "本次请求已在客户端停止，未继续等待 \(serviceName) 返回。"),
                dataSafetyNote: L10n.tr("ai.error.cancelled.safety", fallback: "你输入的原文仍在本地保留，未产生异常写入。"),
                suggestedAction: L10n.tr("ai.error.cancelled.action", fallback: "如需重新生成，可再次点击动作或换一个模型。")
            )
        }
        if let urlErr = error as? URLError {
            let reason: String
            switch urlErr.code {
            case .timedOut:
                reason = "连接 \(serviceName) 超时，服务器长时间未返回首字。"
            case .notConnectedToInternet, .networkConnectionLost:
                reason = "当前网络连接不可用或已中断，无法联系 \(serviceName)。"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                reason = "无法解析或连接到 \(serviceName) 的接口地址。"
            default:
                reason = "网络请求未完成（\(urlErr.code.rawValue)）。"
            }
            return AIErrorGuidance(
                title: L10n.tr("ai.error.network.title", fallback: "网络连接异常"),
                reason: reason,
                dataSafetyNote: L10n.tr("ai.error.network.safety", fallback: "你的输入原文未被修改，本地配置也保持不变。"),
                suggestedAction: L10n.tr("ai.error.network.action", fallback: "请检查网络或接口地址后重试，也可以切换备用服务。")
            )
        }
        if let aiErr = error as? AIClientError {
            switch aiErr {
            case .missingAPIKey:
                return AIErrorGuidance(
                    title: L10n.tr("ai.error.missingKey.title", fallback: "尚未配置 API Key"),
                    reason: "\(serviceName) 缺少可用的访问密钥。",
                    dataSafetyNote: "请求尚未发出，本地文本与已有设置均不受影响。",
                    suggestedAction: L10n.tr("ai.error.missingKey.action", fallback: "前往「助手」页添加或选择已填写密钥的 AI 服务。")
                )
            case .invalidEndpoint:
                return AIErrorGuidance(
                    title: L10n.tr("ai.error.invalidEndpoint.title", fallback: "接口地址无效"),
                    reason: "\(serviceName) 的服务器地址格式不正确。",
                    dataSafetyNote: "请求未发出，原配置仍保留在本地。",
                    suggestedAction: "打开服务编辑页核对接口地址后重试。"
                )
            case .insecureEndpoint:
                return AIErrorGuidance(
                    title: L10n.tr("ai.error.insecureEndpoint.title", fallback: "公网接口需使用 HTTPS"),
                    reason: "\(serviceName) 的公网接口使用了明文 http://，会被 iOS 系统拦截。",
                    dataSafetyNote: "请求未发出，原配置与本地文本均保留不变。",
                    suggestedAction: "请将接口地址改为 https://，仅本机或局域网服务可使用 http://。"
                )
            case .emptyResponse:
                return AIErrorGuidance(
                    title: L10n.tr("ai.error.empty.title", fallback: "未返回有效内容"),
                    reason: "\(serviceName) 结束了连接，但没有输出可用正文。",
                    dataSafetyNote: "本地原文未丢失，你可以直接复制或再次发送。",
                    suggestedAction: "可重试一次，或切换其他模型。"
                )
            case .httpError(let code, let message):
                return guidanceForHTTP(code: code, message: message, serviceName: serviceName)
            }
        }
        let safeDesc = Redactor.redact(error.localizedDescription)
        return AIErrorGuidance(
            title: L10n.tr("ai.error.generic.title", fallback: "请求未成功"),
            reason: "\(serviceName) 返回异常：\(safeDesc)",
            dataSafetyNote: L10n.tr("ai.error.generic.safety", fallback: "本地原文与配置均完好保留。"),
            suggestedAction: L10n.tr("ai.error.generic.action", fallback: "请稍后重试，或切换备用 AI 服务。")
        )
    }

    private static func guidanceForHTTP(code: Int, message: String, serviceName: String) -> AIErrorGuidance {
        let safeMsg = Redactor.redact(message)
        let suffix = safeMsg.isEmpty ? "" : "（\(String(safeMsg.prefix(100)))）"
        switch code {
        case 401:
            return AIErrorGuidance(
                title: "密钥未通过验证 (401)",
                reason: "\(serviceName) 拒绝了当前 API Key\(suffix)。",
                dataSafetyNote: "本地原文与设置完好，仅本次生成未完成。",
                suggestedAction: "检查 Key 是否粘贴完整或已过期，再重试。"
            )
        case 402:
            return AIErrorGuidance(
                title: "余额不足 (402)",
                reason: "\(serviceName) 返回余额不足\(suffix)。",
                dataSafetyNote: "本地原文完好保留，不会自动扣费重发。",
                suggestedAction: "请检查服务商余额，或切换到其他备用服务。"
            )
        case 403:
            return AIErrorGuidance(
                title: "权限或地区受限 (403)",
                reason: "\(serviceName) 拒绝访问该模型或接口\(suffix)。",
                dataSafetyNote: "本地原文与设置均安全保留。",
                suggestedAction: "核对模型权限或切换服务。"
            )
        case 404:
            return AIErrorGuidance(
                title: "接口或模型不存在 (404)",
                reason: "\(serviceName) 未找到对应路径或模型\(suffix)。",
                dataSafetyNote: "本地原文完好，未改动现有设置。",
                suggestedAction: "检查接口地址是否包含 /v1，并重新拉取模型列表。"
            )
        case 429:
            return AIErrorGuidance(
                title: "请求过于频繁 (429)",
                reason: "\(serviceName) 触发了速率或并发限制\(suffix)。",
                dataSafetyNote: "本地原文已保留，无需重新输入。",
                suggestedAction: "稍等几秒后重试，或切换到备用服务。"
            )
        case 500...599:
            return AIErrorGuidance(
                title: "服务商暂时故障 (\(code))",
                reason: "\(serviceName) 服务端返回 \(code)\(suffix)。",
                dataSafetyNote: "本地原文和已有设置未受影响。",
                suggestedAction: "请稍后重试，或切换至其他可用服务。"
            )
        default:
            return AIErrorGuidance(
                title: "接口返回错误 (\(code))",
                reason: "\(serviceName) 返回状态码 \(code)\(suffix)。",
                dataSafetyNote: "本地原文与配置均完好。",
                suggestedAction: "核对服务设置后重试，或换一个服务。"
            )
        }
    }
}
