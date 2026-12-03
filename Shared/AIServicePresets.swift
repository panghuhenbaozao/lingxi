import Foundation

/// 添加 AI 服务时可选的服务商：地址、协议、推荐模型和获取 Key 的网址。
struct AIServicePreset: Identifiable, Equatable {
    enum Category: String, CaseIterable, Identifiable {
        case domestic
        case overseas
        case local

        var id: String { rawValue }

        var title: String {
            switch self {
            case .domestic: return "国内"
            case .overseas: return "海外"
            case .local: return "本地与自定义"
            }
        }
    }

    let id: String
    let title: String
    let subtitle: String
    let category: Category
    let provider: AIProvider
    let baseURL: String
    let defaultModel: String
    var fastModel: String = ""
    var deepModel: String = ""
    var visionModel: String = ""
    /// 能创建 API Key 的控制台网址；本地服务为空
    var keyURL: String = ""
    /// 判断旧配置属于哪个服务商：域名后缀、域名片段或以冒号开头的端口
    var hostKeyword: String = ""
    var tintHex: String = "#5E5CE6"
    /// 自定义地址：编辑页允许改协议
    var isCustom: Bool = false
}

extension AIServicePreset {
    static let all: [AIServicePreset] = [
        AIServicePreset(id: "deepseek", title: "DeepSeek", subtitle: "中文表现好，价格低", category: .domestic, provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1", defaultModel: "deepseek-chat", fastModel: "deepseek-chat", deepModel: "deepseek-reasoner", keyURL: "https://platform.deepseek.com/api_keys", hostKeyword: "deepseek.com", tintHex: "#4D6BFE"),
        AIServicePreset(id: "qwen", title: "通义千问", subtitle: "阿里云百炼", category: .domestic, provider: .openAICompatible, baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", defaultModel: "qwen-plus", fastModel: "qwen-turbo", deepModel: "qwq-plus", visionModel: "qwen-vl-max", keyURL: "https://bailian.console.aliyun.com/", hostKeyword: "dashscope", tintHex: "#615CED"),
        AIServicePreset(id: "kimi", title: "Kimi", subtitle: "月之暗面", category: .domestic, provider: .openAICompatible, baseURL: "https://api.moonshot.cn/v1", defaultModel: "", keyURL: "https://platform.moonshot.cn/console/api-keys", hostKeyword: "moonshot.cn", tintHex: "#16191E"),
        AIServicePreset(id: "zhipu", title: "智谱 GLM", subtitle: "智谱开放平台", category: .domestic, provider: .openAICompatible, baseURL: "https://open.bigmodel.cn/api/paas/v4", defaultModel: "glm-4-flash", deepModel: "glm-z1-flash", visionModel: "glm-4v-flash", keyURL: "https://open.bigmodel.cn/usercenter/apikeys", hostKeyword: "bigmodel.cn", tintHex: "#3859FF"),
        AIServicePreset(id: "doubao", title: "火山方舟", subtitle: "字节跳动豆包大模型", category: .domestic, provider: .openAICompatible, baseURL: "https://ark.cn-beijing.volces.com/api/v3", defaultModel: "doubao-1-5-pro-32k-250115", visionModel: "doubao-1-5-vision-pro-32k-250115", keyURL: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey", hostKeyword: "volces.com", tintHex: "#2F6BFF"),
        AIServicePreset(id: "siliconflow", title: "SiliconFlow", subtitle: "硅基流动，多家开源模型", category: .domestic, provider: .openAICompatible, baseURL: "https://api.siliconflow.cn/v1", defaultModel: "deepseek-ai/DeepSeek-V3", deepModel: "deepseek-ai/DeepSeek-R1", visionModel: "Qwen/Qwen2.5-VL-72B-Instruct", keyURL: "https://cloud.siliconflow.cn/account/ak", hostKeyword: "siliconflow", tintHex: "#7C3AED"),
        AIServicePreset(id: "minimax", title: "MiniMax", subtitle: "稀宇科技", category: .domestic, provider: .openAICompatible, baseURL: "https://api.minimaxi.com/v1", defaultModel: "", keyURL: "https://platform.minimaxi.com/user-center/basic-information/interface-key", hostKeyword: "minimax", tintHex: "#E5484D"),
        AIServicePreset(id: "openai", title: "OpenAI", subtitle: "GPT 系列", category: .overseas, provider: .openAICompatible, baseURL: "https://api.openai.com/v1", defaultModel: "gpt-4o-mini", fastModel: "gpt-4o-mini", deepModel: "o3-mini", visionModel: "gpt-4o", keyURL: "https://platform.openai.com/api-keys", hostKeyword: "openai.com", tintHex: "#10A37F"),
        AIServicePreset(id: "claude", title: "Claude", subtitle: "Anthropic", category: .overseas, provider: .anthropic, baseURL: AIConfig.defaultAnthropicBaseURL, defaultModel: AIConfig.defaultAnthropicModel, fastModel: "claude-3-5-haiku-20241022", deepModel: "claude-opus-4-20250514", visionModel: AIConfig.defaultAnthropicModel, keyURL: "https://console.anthropic.com/settings/keys", hostKeyword: "anthropic.com", tintHex: "#D97757"),
        AIServicePreset(id: "gemini", title: "Gemini", subtitle: "Google", category: .overseas, provider: .gemini, baseURL: AIConfig.defaultGeminiBaseURL, defaultModel: GeminiModelOption.flash25.rawValue, deepModel: GeminiModelOption.pro25.rawValue, visionModel: GeminiModelOption.flash25.rawValue, keyURL: "https://aistudio.google.com/app/apikey", hostKeyword: "googleapis.com", tintHex: "#4285F4"),
        AIServicePreset(id: "openrouter", title: "OpenRouter", subtitle: "一个 Key 用多家模型", category: .overseas, provider: .openAICompatible, baseURL: "https://openrouter.ai/api/v1", defaultModel: "google/gemini-2.5-flash", deepModel: "deepseek/deepseek-r1", visionModel: "google/gemini-2.5-flash", keyURL: "https://openrouter.ai/keys", hostKeyword: "openrouter.ai", tintHex: "#6467F2"),
        AIServicePreset(id: "groq", title: "Groq", subtitle: "开源模型，速度快", category: .overseas, provider: .openAICompatible, baseURL: "https://api.groq.com/openai/v1", defaultModel: "llama-3.3-70b-versatile", fastModel: "llama-3.1-8b-instant", keyURL: "https://console.groq.com/keys", hostKeyword: "groq.com", tintHex: "#F55036"),
        AIServicePreset(id: "xai", title: "xAI", subtitle: "Grok 系列", category: .overseas, provider: .openAICompatible, baseURL: "https://api.x.ai/v1", defaultModel: "", keyURL: "https://console.x.ai/", hostKeyword: "x.ai", tintHex: "#111111"),
        AIServicePreset(id: "ollama", title: "Ollama", subtitle: "同一 Wi-Fi 下电脑上的 Ollama，地址填电脑的 IP", category: .local, provider: .openAICompatible, baseURL: "http://192.168.1.2:11434/v1", defaultModel: "qwen2.5:7b", hostKeyword: ":11434", tintHex: "#4B5563"),
        AIServicePreset(id: "lmstudio", title: "LM Studio", subtitle: "同一 Wi-Fi 下电脑上的 LM Studio，地址填电脑的 IP", category: .local, provider: .openAICompatible, baseURL: "http://192.168.1.2:1234/v1", defaultModel: "", hostKeyword: ":1234", tintHex: "#6B7280"),
        AIServicePreset(id: "custom-openai", title: "自定义（OpenAI 兼容）", subtitle: "中转站或私有部署", category: .local, provider: .openAICompatible, baseURL: "https://", defaultModel: "", tintHex: "#6B7280", isCustom: true),
        AIServicePreset(id: "custom-claude", title: "自定义（Claude 兼容）", subtitle: "兼容 /v1/messages 的地址", category: .local, provider: .anthropic, baseURL: "https://", defaultModel: "", tintHex: "#6B7280", isCustom: true),
        AIServicePreset(id: "custom-gemini", title: "自定义（Gemini 兼容）", subtitle: "兼容 Gemini 协议的地址", category: .local, provider: .gemini, baseURL: "https://", defaultModel: "", tintHex: "#6B7280", isCustom: true),
    ]

    static func preset(id: String) -> AIServicePreset? {
        all.first(where: { $0.id == id })
    }

    /// 按协议和地址找服务商；迁移旧配置时用它给服务起名、配图标
    static func matching(provider: AIProvider, baseURL: String) -> AIServicePreset? {
        let lower = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let components = URLComponents(string: lower), let host = components.host, !host.isEmpty else { return nil }
        for candidate in all where candidate.provider == provider && !candidate.isCustom && !candidate.hostKeyword.isEmpty {
            let keyword = candidate.hostKeyword
            if keyword.hasPrefix(":") {
                if let port = components.port, ":\(port)" == keyword { return candidate }
            } else if host == keyword || host.hasSuffix("." + keyword) || (!keyword.contains(".") && host.contains(keyword)) {
                return candidate
            }
        }
        return nil
    }

    /// 用预设生成一个新服务：推荐模型默认勾选，Key 留空等用户填写
    func makeService(name: String) -> AIProviderProfile {
        var service = AIProviderProfile(
            name: name,
            provider: provider,
            baseURL: baseURL,
            model: defaultModel,
            fastModel: fastModel,
            deepModel: deepModel,
            visionModel: visionModel
        )
        service.presetID = id
        var enabled: [String] = []
        for model in [defaultModel, fastModel, deepModel, visionModel] where !model.isEmpty && !enabled.contains(model) {
            enabled.append(model)
        }
        service.enabledModels = enabled
        return service
    }
}
