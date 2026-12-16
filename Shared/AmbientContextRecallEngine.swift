import Foundation

struct AmbientVaultBriefRefreshState {
    private(set) var generation: UInt64 = 0
    private var activeGeneration: UInt64?

    mutating func invalidate() {
        generation &+= 1
    }

    mutating func beginRefresh() -> UInt64? {
        guard activeGeneration == nil else { return nil }
        activeGeneration = generation
        return generation
    }

    mutating func finishRefresh(_ generation: UInt64) -> Bool {
        guard activeGeneration == generation else { return false }
        activeGeneration = nil
        return self.generation == generation
    }
}

struct AmbientVaultBriefCache<Value> {
    private let ttl: TimeInterval
    private var cachedValue: [Value]?
    private var cachedAt: TimeInterval?

    init(ttl: TimeInterval) {
        self.ttl = ttl
    }

    func value(now: TimeInterval) -> [Value]? {
        guard let cachedValue, let cachedAt, now - cachedAt < ttl else { return nil }
        return cachedValue
    }

    func staleValue() -> [Value]? {
        cachedValue
    }

    mutating func store(_ value: [Value], now: TimeInterval) {
        cachedValue = value
        cachedAt = now
    }

    mutating func invalidate() {
        cachedValue = nil
        cachedAt = nil
    }
}

/// 灵犀 8.0 · 0ms 离线光标内「第二大脑」幽灵上下文召回引擎：
/// - 无需背诵 `vdz`/`vkp`，也无需点开任何面板；
/// - 依据光标前自然中文表达（如「我地址是」「开票信息」「发你邮箱」「上次那个…」）或正在敲击的关键词，
///   在 0ms 纯离线状态下从本地个人名片夹与 Obsidian 双链记忆库即时召回可一键上屏的短语与要点；
/// - 严格遵守隐私门禁：无痕模式与密码框下零读取、零返回；采用 10 秒轻量内存缓存避免热路径频繁打开 SQLite。
enum AmbientContextRecallEngine {
    struct RecallSuggestion: Equatable {
        let text: String
        let sourceTag: String
        let score: Double
    }

    private struct VaultNoteBrief {
        let title: String
        let lowerTitle: String
        let summary: String
        let tags: [String]
        let strength: Double
        let isPinned: Bool
    }

    static let vaultBriefsDidRefresh = Notification.Name("com.lingxi.keyboard.ambient-vault-briefs-refreshed")
    private static let cacheLock = NSLock()
    private static var refreshState = AmbientVaultBriefRefreshState()
    private static var vaultBriefCache = AmbientVaultBriefCache<VaultNoteBrief>(ttl: 10.0)
    private static let addressHints = ["地址", "寄到", "送到", "收货", "收件", "快递发"]
    private static let phoneHints = ["手机", "电话", "联系我", "打我"]
    private static let emailHints = ["邮箱", "邮件", "发我mail", "发到mail"]
    private static let invoiceHints = ["开票", "发票", "抬头"]
    private static let taxHints = ["税号", "纳税人", "识别号"]
    private static let plateHints = ["车牌", "车号"]

    /// 主动失效内存缓存（新写入闪念或更新笔记后调用，确保下一秒即可在光标处召回）。
    static func invalidateCache() {
        cacheLock.lock()
        refreshState.invalidate()
        vaultBriefCache.invalidate()
        cacheLock.unlock()
    }

    private static func loadVaultBriefs(now: TimeInterval = Date().timeIntervalSince1970) -> [VaultNoteBrief] {
        cacheLock.lock()
        if let cached = vaultBriefCache.value(now: now) {
            cacheLock.unlock()
            return cached
        }
        let stale = vaultBriefCache.staleValue()
        guard let loadGeneration = refreshState.beginRefresh() else {
            cacheLock.unlock()
            return stale ?? []
        }
        cacheLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            let perfToken = Perf.begin("ambientVault.fetch")
            let notes = AICognitiveMemoryDB.shared.fetchVaultNotes(limit: 80)
            let mapped: [VaultNoteBrief] = notes.compactMap { note in
                let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard title.count >= 2 else { return nil }
                let cleanSummary = note.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                let bodyFirstLine = note.bodyMarkdown
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("---") } ?? ""
                let preview = cleanSummary.isEmpty ? String(bodyFirstLine.prefix(64)) : String(cleanSummary.prefix(64))
                guard !preview.isEmpty else { return nil }
                return VaultNoteBrief(
                    title: title,
                    lowerTitle: title.lowercased(),
                    summary: preview,
                    tags: note.tags.map { $0.lowercased() },
                    strength: note.strength,
                    isPinned: note.isPinned
                )
            }
            Perf.end(perfToken)

            cacheLock.lock()
            let shouldPublish = refreshState.finishRefresh(loadGeneration)
            if shouldPublish {
                vaultBriefCache.store(mapped, now: Date().timeIntervalSince1970)
            }
            cacheLock.unlock()

            if shouldPublish {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.vaultBriefsDidRefresh, object: nil)
                }
            } else {
                _ = loadVaultBriefs()
            }
        }
        return stale ?? []
    }

    /// 1) 闲置态光标前自然语言触发（如刚打完「我地址是」「公司税号是」「手机号发你」），0ms 返回可直接点击上屏的速填值。
    static func recallForBeforeCursor(
        _ beforeCursor: String,
        cards: @autoclosure () -> [PersonalFillCard]? = nil,
        isIncognito: Bool,
        isSecureField: Bool,
        limit: Int = 3
    ) -> [RecallSuggestion] {
        guard !isIncognito, !isSecureField, limit > 0 else { return [] }
        let tail = String(beforeCursor.suffix(24)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard tail.count >= 2 else { return [] }

        var results: [RecallSuggestion] = []
        var seen = Set<String>()

        func push(_ text: String, tag: String, score: Double) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !tail.hasSuffix(trimmed), seen.insert(trimmed).inserted else { return }
            results.append(RecallSuggestion(text: trimmed, sourceTag: tag, score: score))
        }

        // 自然意图关键词 -> 个人速填名片字段（无需背 vdz / vkp 指令）
        let lowerTail = tail.lowercased()
        let wantsAddress = Self.addressHints.contains { tail.hasSuffix($0) || tail.hasSuffix("\($0)是") || tail.hasSuffix("\($0)：") || tail.hasSuffix("\($0):") }
        let wantsPhone = Self.phoneHints.contains { tail.hasSuffix($0) || tail.hasSuffix("\($0)是") || tail.hasSuffix("\($0)：") || tail.hasSuffix("\($0):") }
        let wantsEmail = Self.emailHints.contains { lowerTail.hasSuffix($0) || tail.hasSuffix("\($0)是") || tail.hasSuffix("\($0)：") || tail.hasSuffix("\($0):") }
        let wantsInvoice = Self.invoiceHints.contains { tail.hasSuffix($0) || tail.hasSuffix("\($0)是") || tail.hasSuffix("\($0)：") || tail.hasSuffix("\($0):") }
        let wantsTax = Self.taxHints.contains { tail.hasSuffix($0) || tail.hasSuffix("\($0)是") || tail.hasSuffix("\($0)：") || tail.hasSuffix("\($0):") }
        let wantsPlate = Self.plateHints.contains { tail.hasSuffix($0) || tail.hasSuffix("\($0)是") || tail.hasSuffix("\($0)：") || tail.hasSuffix("\($0):") }
        let needsCards = wantsAddress || wantsPhone || wantsEmail || wantsInvoice || wantsTax || wantsPlate
        let wallet = needsCards ? (cards() ?? PersonalFillCardStore.load()) : []

        for card in wallet {
            let fields = card.nonEmptyFields
            let fieldValue: ([String]) -> String? = { keywords in
                fields.first { field in
                    keywords.contains { field.label.contains($0) }
                }?.value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if wantsAddress, let addr = fieldValue(["地址", "收件"]) {
                push(addr, tag: "名片·地址", score: 10.0)
                if card.kind == .homeAddress || card.kind == .workAddress {
                    let full = card.compactOneLine
                    if !full.isEmpty && full != addr {
                        push(full, tag: "名片·完整收件", score: 9.5)
                    }
                }
            }
            if wantsPhone, let phone = fieldValue(["手机", "电话"]) {
                push(phone, tag: "名片·手机", score: 10.0)
            }
            if wantsEmail, let email = fieldValue(["邮箱", "Email", "mail"]) {
                push(email, tag: "名片·邮箱", score: 10.0)
            }
            if wantsTax, let tax = fieldValue(["税号", "纳税"]) {
                push(tax, tag: "名片·税号", score: 10.0)
            }
            if wantsInvoice {
                if let title = fieldValue(["抬头", "公司"]) {
                    push(title, tag: "名片·抬头", score: 9.8)
                }
                if let tax = fieldValue(["税号", "纳税"]) {
                    push(tax, tag: "名片·税号", score: 9.4)
                }
                let block = card.formattedFullText
                if !block.isEmpty && card.kind == .invoice {
                    push(block, tag: "名片·整套开票", score: 9.0)
                }
            }
            if wantsPlate, let plate = fieldValue(["车牌"]) {
                push(plate, tag: "名片·车牌", score: 10.0)
            }
        }

        // 2) Obsidian 本地双链笔记 0ms 标题/标签命中召回（仅在卡片不足时补充）
        if results.count < limit {
            let briefs = loadVaultBriefs()
            let matched = briefs.filter { brief in
                brief.lowerTitle.count >= 2 && (lowerTail.hasSuffix(brief.lowerTitle) || lowerTail.contains(brief.lowerTitle))
                    || brief.tags.contains { $0.count >= 2 && lowerTail.hasSuffix($0) }
            }.sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
                return lhs.strength > rhs.strength
            }
            for brief in matched {
                push(brief.summary, tag: "记忆·\(brief.title)", score: 8.0 + min(1.5, brief.strength * 0.2))
                if results.count >= limit { break }
            }
        }

        return Array(results.sorted { $0.score > $1.score }.prefix(limit))
    }

    /// 2) 拼写期辅助召回：根据首位中文候选词从本地 Obsidian 双链库 0ms 浮出关联常青摘要（用于候选栏后位幽灵建议）。
    static func recallForTopCandidate(
        _ topChineseWord: String?,
        isIncognito: Bool,
        isSecureField: Bool,
        limit: Int = 1
    ) -> [RecallSuggestion] {
        guard !isIncognito, !isSecureField, limit > 0,
              let word = topChineseWord?.trimmingCharacters(in: .whitespacesAndNewlines),
              word.count >= 2 else {
            return []
        }
        let lowerWord = word.lowercased()
        let briefs = loadVaultBriefs()
        let hits = briefs.filter { brief in
            brief.lowerTitle == lowerWord || brief.tags.contains(lowerWord)
        }.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            return lhs.strength > rhs.strength
        }
        return hits.prefix(limit).map {
            RecallSuggestion(text: $0.summary, sourceTag: "记忆·\($0.title)", score: 7.5)
        }
    }

    /// 3) 跨全系统「暗道闪念」0ms 离线写入本地 Obsidian 双链库（支持自动提取 `#标签` 与 `[[双链]]`，严格遵守隐私门禁）。
    @discardableResult
    static func captureStealthNote(
        _ rawContent: String,
        isIncognito: Bool,
        isSecureField: Bool,
        db: AICognitiveMemoryDB = .shared
    ) -> ObsidianVaultNote? {
        let ctx = PrivacyContext(isFullAccess: true, isIncognito: isIncognito, isSecureField: isSecureField)
        guard PrivacyGate.enforce(.persistDraft, in: ctx) else { return nil }
        let cleaned = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 2 else { return nil }
        guard !AIPrivacyShield.sanitize(cleaned).hasRedactions else { return nil }

        let tags = ObsidianMemoryVaultEngine.parseHashtags(in: cleaned)
        let links = ObsidianMemoryVaultEngine.parseWikilinks(in: cleaned)
        let titleBase = cleaned
            .components(separatedBy: .newlines).first?
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "闪念速记"
        let title = String(titleBase.prefix(18)).isEmpty ? "闪念速记" : String(titleBase.prefix(18))
        let note = ObsidianVaultNote(
            title: title,
            folder: .inbox,
            summary: String(cleaned.prefix(80)),
            bodyMarkdown: cleaned,
            tags: tags.isEmpty ? ["闪念"] : tags,
            strength: 0.78,
            source: "user_manual"
        )
        let extraEdges = links.map { (toTitle: $0, relation: "stealth_capture") }
        db.upsertVaultNote(note, extraLinks: extraEdges, isIncognito: isIncognito)
        return note
    }
}
