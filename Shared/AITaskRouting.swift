import Foundation

/// 一个任务、技能或对话单独指定的服务和模型。
struct AIRoute: Codable, Equatable, Hashable {
    var serviceID: String
    var model: String
}

/// 可以单独指定模型的任务。没指定的任务跟随当前 AI。
enum AITask: String, CaseIterable, Codable, Identifiable {
    case chat
    case rewrite
    case reply
    case translate
    case vision
    case speech
    case deepThinking
    case background

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: return "对话"
        case .rewrite: return "润色与改写"
        case .reply: return "回复"
        case .translate: return "翻译"
        case .vision: return "识图"
        case .speech: return "语音转写"
        case .deepThinking: return "深度思考"
        case .background: return "后台学习"
        }
    }

    var detail: String {
        switch self {
        case .chat: return "工作台对话、键盘里直接提问、追问、快捷指令"
        case .rewrite: return "润色、校对、续写、总结、语气微调、模板写作、自定义技能"
        case .reply: return "高情商回复、博弈军师、回复剪贴板"
        case .translate: return "翻译工作室、边打边译、回译"
        case .vision: return "截屏识图（App 和键盘）"
        case .speech: return "键盘语音输入和同传"
        case .deepThinking: return "要求深度模型的请求"
        case .background: return "记忆库学习、习惯分析、自动调优，适合便宜的模型"
        }
    }

    var icon: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .rewrite: return "pencil"
        case .reply: return "arrowshape.turn.up.left"
        case .translate: return "character.bubble"
        case .vision: return "viewfinder"
        case .speech: return "waveform"
        case .deepThinking: return "brain"
        case .background: return "moon.zzz"
        }
    }
}

/// 一次请求实际用了哪个服务和模型，界面据此标注「由 X 生成」。
struct AIRouteReport: Equatable {
    var serviceID: String?
    var serviceName: String
    var model: String
    /// 非空表示这次请求中途换了 Key 或改用了备用服务
    var notice: String?
}

/// 任务分配的解析结果。
struct AIRouteResolution {
    let config: AIConfig
    /// 非空时请求必须用这个模型；为空时由当前服务按快速/深度/识图/默认模型自己选
    let model: String?
    let route: AIRoute?
}

enum AITaskRouter {
    static let connectivityTestTag = "connectivity_test"

    /// 连接测试只测被测服务；模型对比和圆桌由用户自己选模型。这些请求不参与任务分配。
    static let unroutedTags: Set<String> = [connectivityTestTag, "arena_a", "arena_b", "ai_council_seat", "ai_council_chairman"]

    private static let tagTasks: [String: AITask] = {
        let groups: [(AITask, [String])] = [
            (.chat, ["ai_assistant", "workbench_chat", "ai_ask", "ai_direct", "ai_followup", "ai_retry", "app_intent_ai"]),
            (.rewrite, [
                "ai_quick_refine", "tone_tuner", "ai_three_variants", "kb_three_variants", "writing_review",
                "writing_template", "custom_prompt", "ai_param_template", "ai_pipeline", "long_text_digest", "prompt_authoring",
                AIPresetAction.polish.rawValue, AIPresetAction.smartContinue.rawValue, AIPresetAction.proofread.rawValue,
                AIPresetAction.organizeVoice.rawValue, AIPresetAction.summarize.rawValue, AIPresetAction.structureList.rawValue,
                AIPresetAction.xiaohongshu.rawValue, AIPresetAction.classical.rawValue, AIPresetAction.funny.rawValue,
            ]),
            (.reply, ["ai_strategist", AIPresetAction.eqReply.rawValue, AIPresetAction.strategist.rawValue, AIPresetAction.replyClipboard.rawValue]),
            (.translate, [
                "studio_translate", "live_translate", "back_translate", "idiom_notes", "voice_live_translate",
                "in_keyboard_voice_translate", "in_keyboard_voice_live_translate",
                AIPresetAction.translateEn.rawValue, AIPresetAction.translateZh.rawValue,
            ]),
            (.vision, ["screenshot_vision", "workbench_vision", "in_keyboard_screenshot_vision", "in_keyboard_screenshot_ocr_ai", "screenshot_vision_ocr_fallback"]),
            (.speech, ["in_keyboard_voice_audio_translate", "voice_audio_translate", "voice_stt"]),
            (.background, ["ai_auto_analysis", "ai_autopilot_brain", "obsidian_vault_learn", "style_dna_clone", "style_dna_compare"]),
        ]
        var map: [String: AITask] = [:]
        for (task, tags) in groups {
            for tag in tags { map[tag] = task }
        }
        return map
    }()

    /// 请求属于哪个任务；不参与分配的返回 nil，没列出的按「对话」处理
    static func task(forFeatureTag tag: String) -> AITask? {
        if unroutedTags.contains(tag) { return nil }
        return tagTasks[tag] ?? .chat
    }

    /// 选模型顺序：单独指定（技能或对话） → 任务指定 → 要求深模型时的「深度思考」 → 当前服务
    static func resolve(config: AIConfig, task: AITask?, preferDeep: Bool, override: AIRoute?) -> AIRouteResolution {
        if let override, let hit = apply(override, to: config, task: task) { return hit }
        guard let task else { return AIRouteResolution(config: config, model: nil, route: nil) }
        if let route = config.taskRoutes[task.rawValue], let hit = apply(route, to: config, task: task) { return hit }
        if preferDeep, task != .deepThinking,
           let route = config.taskRoutes[AITask.deepThinking.rawValue],
           let hit = apply(route, to: config, task: .deepThinking) {
            return hit
        }
        return AIRouteResolution(config: config, model: nil, route: nil)
    }

    /// 任务行、技能行、对话里显示的当前选择
    static func summary(for route: AIRoute?, in config: AIConfig) -> String {
        guard let route else { return "跟随当前 AI" }
        guard let match = config.service(id: route.serviceID) else { return "原服务已删除 · 跟随当前 AI" }
        return "\(match.name) · \(match.displayName(forModel: route.model))"
    }

    private static func apply(_ route: AIRoute, to config: AIConfig, task: AITask?) -> AIRouteResolution? {
        let model = route.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let target = config.service(id: route.serviceID) else { return nil }
        // Claude 协议没有语音转写接口
        if task == .speech && target.provider == .anthropic { return nil }
        return AIRouteResolution(config: config.applying(profile: target), model: model, route: route)
    }
}

/// 流式请求在后台报告来源，界面在结束时读取快照，不跨线程修改局部变量。
final class AIRouteTrace {
    private let lock = NSLock()
    private var value: AIRouteReport?
    private var usageValue: AIUsageLedgerEntry?

    func record(_ report: AIRouteReport) {
        lock.lock()
        value = report
        lock.unlock()
    }

    /// 请求完成后记录本次账本条目，界面据此显示单次参考费用与 Token 用量。
    func recordUsage(_ entry: AIUsageLedgerEntry) {
        lock.lock()
        usageValue = entry
        lock.unlock()
    }

    var report: AIRouteReport? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    var usage: AIUsageLedgerEntry? {
        lock.lock()
        defer { lock.unlock() }
        return usageValue
    }
}
