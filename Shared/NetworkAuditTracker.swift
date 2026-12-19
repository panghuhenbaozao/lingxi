import Foundation

/// 会话级网络出网分类标识（仅内存计数，绝不落盘、绝不记录 URL 或负载正文）。
enum NetworkAuditCategory: String, CaseIterable, Identifiable {
    case ai
    case cloudSync
    case relay
    case modelDiscovery
    case balance
    case voiceLocal

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ai: return "AI 推理请求"
        case .cloudSync: return "云账号与同步"
        case .relay: return "跨设备剪贴板接力"
        case .modelDiscovery: return "模型列表拉取"
        case .balance: return "余额查询"
        case .voiceLocal: return "本机语音回环"
        }
    }

    var isExternal: Bool {
        self != .voiceLocal
    }
}

/// 已接入审计入口的会话请求计数；显式 AI 在无痕下仍可联网。这不是 Token 账本或全进程网络监控。
struct NetworkAuditSnapshot: Equatable {
    let totalExternalCount: Int
    let countsByCategory: [NetworkAuditCategory: Int]

    func count(for category: NetworkAuditCategory) -> Int {
        countsByCategory[category] ?? 0
    }
}

/// 纯内存线程安全出网审计计数器。
enum NetworkAuditTracker {
    private static let lock = NSLock()
    private static var counts: [NetworkAuditCategory: Int] = [:]

    static func record(_ category: NetworkAuditCategory) {
        lock.lock()
        counts[category, default: 0] += 1
        lock.unlock()
    }

    static func snapshot() -> NetworkAuditSnapshot {
        lock.lock()
        let copy = counts
        lock.unlock()
        let externalTotal = copy.reduce(0) { partial, pair in
            pair.key.isExternal ? partial + pair.value : partial
        }
        return NetworkAuditSnapshot(totalExternalCount: externalTotal, countsByCategory: copy)
    }

    static func reset() {
        lock.lock()
        counts.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}

/// 一次 AI 外发请求实际携带的载荷范围：仅文本 / 文本+图片像素 / 原始音频。
enum OutboundPayloadScope: String, Equatable {
    case text
    case textAndImage
    case audio

    var displayName: String {
        switch self {
        case .text: return "文本"
        case .textAndImage: return "文本+图片"
        case .audio: return "原始音频"
        }
    }
}

/// 灵犀 8.0 · 玻璃盒出网脱敏审计条目（纯内存环形缓冲，绝不落盘、绝不保存原始敏感明文）：
/// 让用户亲眼验证「实际发往外网的到底是什么、拦下了哪些敏感信息」。
struct OutboundPrivacyAuditEntry: Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let host: String
    let featureTag: String
    let shieldEnabled: Bool
    let redactedCount: Int
    let categories: [String]
    let sanitizedPreview: String
    let payloadBytes: Int
    let payloadScope: OutboundPayloadScope
    /// 文本提示词/系统上下文是否经过护盾脱敏
    let textRedacted: Bool
    /// 图片像素原样发送（无本地像素脱敏/遮挡）
    let imageUnredacted: Bool
    /// 原始音频原样发送（无法在发送前脱敏）
    let audioUnredacted: Bool
    /// 请求是否附带了人设/知识卡/习惯/记忆/位置等个人上下文
    let personalContextIncluded: Bool

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        host: String,
        featureTag: String,
        shieldEnabled: Bool,
        redactedCount: Int,
        categories: [String],
        sanitizedPreview: String,
        payloadBytes: Int,
        payloadScope: OutboundPayloadScope = .text,
        textRedacted: Bool = false,
        imageUnredacted: Bool = false,
        audioUnredacted: Bool = false,
        personalContextIncluded: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.host = host
        self.featureTag = featureTag
        self.shieldEnabled = shieldEnabled
        self.redactedCount = redactedCount
        self.categories = categories
        self.sanitizedPreview = sanitizedPreview
        self.payloadBytes = payloadBytes
        self.payloadScope = payloadScope
        self.textRedacted = textRedacted
        self.imageUnredacted = imageUnredacted
        self.audioUnredacted = audioUnredacted
        self.personalContextIncluded = personalContextIncluded
    }
}

enum OutboundPrivacyAuditTrail {
    private static let lock = NSLock()
    private static var ring: [OutboundPrivacyAuditEntry] = []
    private static let capacity = 30

    static func record(
        endpointURL: String,
        featureTag: String,
        shieldEnabled: Bool,
        redactedCategories: [String],
        sanitizedText: String,
        isIncognito: Bool,
        customTerms: [String] = [],
        payloadScope: OutboundPayloadScope = .text,
        textRedacted: Bool? = nil,
        imageUnredacted: Bool = false,
        audioUnredacted: Bool = false,
        personalContextIncluded: Bool = false
    ) {
        let host = URLComponents(string: endpointURL)?.host ?? "external"
        let uniqueCats = Array(Set(redactedCategories)).sorted()
        let preview: String
        if isIncognito {
            preview = "[无痕模式已隐藏文本预览]"
        } else {
            // 预览永不留存原始敏感串：先按护盾规则（含自定义私密词）脱敏，再过 Redactor 兜底密钥/证件/手机号。
            let shieldSafe = AIPrivacyShield.sanitize(sanitizedText, customTerms: customTerms).sanitizedText
            let singleLine = Redactor.redact(shieldSafe)
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            preview = singleLine.count > 120 ? String(singleLine.prefix(120)) + "…" : singleLine
        }
        let entry = OutboundPrivacyAuditEntry(
            host: host,
            featureTag: featureTag,
            shieldEnabled: shieldEnabled,
            redactedCount: redactedCategories.count,
            categories: uniqueCats,
            sanitizedPreview: preview,
            payloadBytes: sanitizedText.utf8.count,
            payloadScope: payloadScope,
            textRedacted: textRedacted ?? shieldEnabled,
            imageUnredacted: imageUnredacted,
            audioUnredacted: audioUnredacted,
            personalContextIncluded: personalContextIncluded
        )
        lock.lock()
        ring.insert(entry, at: 0)
        if ring.count > capacity {
            ring.removeLast(ring.count - capacity)
        }
        lock.unlock()
    }

    static func recent(limit: Int = 20) -> [OutboundPrivacyAuditEntry] {
        lock.lock()
        let copy = Array(ring.prefix(max(0, limit)))
        lock.unlock()
        return copy
    }

    static var totalInterceptedRedactions: Int {
        lock.lock()
        let total = ring.reduce(0) { $0 + $1.redactedCount }
        lock.unlock()
        return total
    }

    static func clear() {
        lock.lock()
        ring.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}
