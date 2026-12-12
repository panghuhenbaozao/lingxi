import Foundation

/// 隐私决策的单一入口。
///
/// 规则集中在这里，存储层与网络层只问结果，不再各自判断开关。
/// 默认构造为"全部关闭"，调用方必须显式提供上下文；未知状态一律拒绝（fail-closed）。
struct PrivacyContext: Equatable {
    var isFullAccess: Bool
    var isIncognito: Bool
    var isSecureField: Bool
    var isTypingStatsEnabled: Bool
    var isCloudSyncEnabled: Bool
    var isAIConfigured: Bool

    init(
        isFullAccess: Bool = false,
        isIncognito: Bool = false,
        isSecureField: Bool = false,
        isTypingStatsEnabled: Bool = false,
        isCloudSyncEnabled: Bool = false,
        isAIConfigured: Bool = false
    ) {
        self.isFullAccess = isFullAccess
        self.isIncognito = isIncognito
        self.isSecureField = isSecureField
        self.isTypingStatsEnabled = isTypingStatsEnabled
        self.isCloudSyncEnabled = isCloudSyncEnabled
        self.isAIConfigured = isAIConfigured
    }
}

/// 需要隐私裁决的动作。新增动作时必须同时补规则与测试。
enum PrivacyAction: String, CaseIterable, Codable {
    case learnWord
    case recordTypingStats
    case persistDraft
    case readClipboard
    case writeClipboard
    case recordClipboardHistory
    case callAI
    case recordAIHistory
    case recordAIUsage
    case syncToCloud
    /// 本机回环（127.0.0.1）语音引擎通信：数据不离开设备，不属于外网出网，
    /// 但密码/安全输入框内同样必须拒绝。
    case localVoiceLoopback
    /// 最近使用表情权重：属于从用户行为中学习并落盘的本地数据，无痕与密码框内必须拒绝。
    case recordRecentEmoji

    var displayName: String {
        switch self {
        case .learnWord: return "词库学习"
        case .recordTypingStats: return "打字统计"
        case .persistDraft: return "草稿防丢"
        case .readClipboard: return "读取剪贴板"
        case .writeClipboard: return "写入剪贴板"
        case .recordClipboardHistory: return "剪贴板历史"
        case .callAI: return "发起 AI 请求"
        case .recordAIHistory: return "AI 对话历史"
        case .recordAIUsage: return "AI 用量记账"
        case .syncToCloud: return "云端加密同步"
        case .localVoiceLoopback: return "本机语音回环"
        case .recordRecentEmoji: return "最近使用表情"
        }
    }
}

enum PrivacyDenialReason: String, Equatable, Codable {
    case secureField
    case incognito
    case noFullAccess
    case statisticsDisabled
    case aiNotConfigured
    case cloudSyncDisabled
}

enum PrivacyDecision: Equatable {
    case allowed
    case denied(PrivacyDenialReason)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

/// 被隐私门禁拦截的操作记录（绝不包含任何输入正文或密钥）。
struct PrivacyAuditEntry: Equatable, Codable, Identifiable {
    let id: UUID
    let timestamp: Date
    let action: PrivacyAction
    let reason: PrivacyDenialReason

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        action: PrivacyAction,
        reason: PrivacyDenialReason
    ) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.reason = reason
    }
}

enum PrivacyGate {
    static let maxAuditEntries = 500
    private static let auditLock = NSLock()
    private static var auditEntries: [PrivacyAuditEntry] = []

    /// 判定顺序即优先级：越靠近用户当下的敏感状态，越先解释。
    static func evaluate(_ action: PrivacyAction, in context: PrivacyContext) -> PrivacyDecision {
        if context.isSecureField { return .denied(.secureField) }

        switch action {
        case .callAI:
            // 用户主动调用 AI 时，无痕模式仍允许出网；但密码框永远不发送。
            return context.isAIConfigured ? .allowed : .denied(.aiNotConfigured)
        case .recordAIHistory, .recordAIUsage:
            if context.isIncognito { return .denied(.incognito) }
            return context.isAIConfigured ? .allowed : .denied(.aiNotConfigured)
        case .learnWord, .persistDraft, .readClipboard, .writeClipboard, .recordClipboardHistory:
            if context.isIncognito { return .denied(.incognito) }
            return context.isFullAccess ? .allowed : .denied(.noFullAccess)
        case .recordTypingStats:
            if context.isIncognito { return .denied(.incognito) }
            guard context.isFullAccess else { return .denied(.noFullAccess) }
            return context.isTypingStatsEnabled ? .allowed : .denied(.statisticsDisabled)
        case .syncToCloud:
            if context.isIncognito { return .denied(.incognito) }
            guard context.isFullAccess else { return .denied(.noFullAccess) }
            return context.isCloudSyncEnabled ? .allowed : .denied(.cloudSyncDisabled)
        case .localVoiceLoopback:
            // 本机回环：数据不离开设备，所以无痕模式不放行与否取决于它是否属于「外网出网」。
            // 这里选择放行（与 .callAI 一致，都是用户主动发起、且不离开设备），
            // 但密码/安全输入框内一律拒绝；历史与用量的落盘由存储层门禁负责。
            guard !context.isSecureField else { return .denied(.secureField) }
            return .allowed
        case .recordRecentEmoji:
            if context.isIncognito { return .denied(.incognito) }
            guard !context.isSecureField else { return .denied(.secureField) }
            return context.isFullAccess ? .allowed : .denied(.noFullAccess)
        }
    }

    static func allows(_ action: PrivacyAction, in context: PrivacyContext) -> Bool {
        evaluate(action, in: context).isAllowed
    }

    /// 裁决并把拒绝记录写入有界内存审计环（用于诊断页透明展示），不含任何用户正文。
    @discardableResult
    static func enforce(_ action: PrivacyAction, in context: PrivacyContext, now: Date = Date()) -> Bool {
        let decision = evaluate(action, in: context)
        if case .denied(let reason) = decision {
            auditLock.lock()
            auditEntries.append(PrivacyAuditEntry(timestamp: now, action: action, reason: reason))
            if auditEntries.count > maxAuditEntries {
                auditEntries.removeFirst(auditEntries.count - maxAuditEntries)
            }
            auditLock.unlock()
            return false
        }
        return true
    }

    /// 按时间倒序返回最近的隐私门禁拦截记录（最新在前）。
    static func recentDenials(limit: Int = 50) -> [PrivacyAuditEntry] {
        guard limit > 0 else { return [] }
        auditLock.lock()
        let snapshot = Array(auditEntries.suffix(limit).reversed())
        auditLock.unlock()
        return snapshot
    }

    static func clearAudit() {
        auditLock.lock()
        auditEntries.removeAll(keepingCapacity: false)
        auditLock.unlock()
    }

    /// 给用户看的一句话解释；不包含任何输入内容。
    static func message(for reason: PrivacyDenialReason) -> String {
        switch reason {
        case .secureField: return "密码或安全输入框内不记录、不发送任何内容。"
        case .incognito: return "无痕模式已开启，本操作不会保存或同步。"
        case .noFullAccess: return "未开启「允许完全访问」，键盘无法读写共享数据或剪贴板。"
        case .statisticsDisabled: return "打字统计已关闭。"
        case .aiNotConfigured: return "还没有配置可用的 AI 服务。"
        case .cloudSyncDisabled: return "加密同步未开启。"
        }
    }
}
