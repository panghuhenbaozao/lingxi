import Foundation

/// 功能发现的决策器：在什么时机、给哪条提示、只给一次。
///
/// 目标是「让隐藏的强力功能在用户正好用得上的那一刻被发现」，而不是开场教程。
/// 因此每条提示都绑定一个**此刻正在发生的真实情境**，并且遵守三条硬规则：
///
/// 1. **绝不打断输入**：只在用户没有在组字（未在拼拼音）时出现。
/// 2. **只提一次**：同一台设备上每条提示最多出现一次；用户主动关掉也算看过。
/// 3. **隐私优先**：密码框、无痕模式下不出任何提示，也不记录任何已看状态。
///
/// 「已看过」的记录**不写入 `LingxiSettings`**：配置交接的指纹包含整个设置文件，
/// 写进去会让 App 在用户每看完一条提示后都显示「有新配置待传递」。改用独立小文件
/// （与 `KeyboardPermissionHeartbeat` 同一模式）。
enum FeatureHintCatalog {
    /// 一条功能提示。`id` 是持久化键，一旦发布不得改名，否则老用户会重新看到。
    struct Hint: Equatable {
        let id: String
        let text: String
        let symbol: String

        init(_ id: String, symbol: String, _ text: String) {
            self.id = id
            self.symbol = symbol
            self.text = text
        }
    }

    /// 提示出现时用户所处的情境。全部来自键盘**已经读到**的状态，不额外读取任何宿主内容。
    /// 每个情境都必须对应「用户刚完成某件事」——没有 `.idle`，不在用户什么都没做时凭空出提示。
    enum Trigger: Equatable {
        /// 光标前是一段较长的中文（刚写完一句话/一段话）。
        case finishedLongSentence
        /// 输入框是搜索、邮箱或网址类，用户正在查东西。
        case searchOrAddressField
        /// 当前没有可识别的情境。不出提示。
        case none
    }

    /// 判断此刻该不该出提示、出哪一条。纯函数。
    ///
    /// - Parameters:
    ///   - trigger: 当前情境；`.none` 时一律返回 nil，也不返回任何要标记的 id。
    ///   - seen: 已经看过的提示 id。
    ///   - hints: 提示目录，默认取 `defaultHints`。
    /// - Returns: 应当显示的提示；没有则返回 nil。
    static func hint(
        for trigger: Trigger,
        seen: Set<String>,
        hints: [Hint] = defaultHints
    ) -> Hint? {
        guard trigger != .none else { return nil }
        for hint in hints where !seen.contains(hint.id) {
            if relevance(of: hint, to: trigger) {
                return hint
            }
        }
        return nil
    }

    /// 一条提示与一个情境是否相关。提示与情境是多对一关系，集中写在这里便于审查。
    static func relevance(of hint: Hint, to trigger: Trigger) -> Bool {
        switch trigger {
        case .finishedLongSentence:
            // 写完一大段：排版、防限流、闪念留存、选区处理都正好用得上。
            return hint.id == HintID.lint
                || hint.id == HintID.checkPost
                || hint.id == HintID.stealthNote
                || hint.id == HintID.selectionWrap
        case .searchOrAddressField:
            // 只介绍脱敏：在搜索词里加 /lint 没有意义，/checkpost、/note 更不相关。
            return hint.id == HintID.redact
        case .none:
            return false
        }
    }

    /// 稳定的提示 id。**一经发布不得改名、不得复用。**
    enum HintID {
        static let redact = "hint.mask"
        static let lint = "hint.lint"
        static let checkPost = "hint.checkpost"
        static let stealthNote = "hint.note"
        static let selectionWrap = "hint.selection.wrap"
    }

    /// 提示目录。顺序即同一情境下的优先级。
    ///
    /// **收录标准：只介绍离线即可用、不需要密钥、不需要完全访问的能力**，
    /// 保证新用户在没有配置任何东西时也能立刻用上被介绍的功能。
    /// 需要联网或 AI 的能力（`/en` `/zh` `/fix` 等）不在此列——把人引到一个用不了的功能上比不提更糟。
    /// 同理，「复制链接后点净链」不收录：那个按钮在接管条上本来就看得见，再弹一条是打扰。
    static let defaultHints: [Hint] = [
        Hint(HintID.lint, symbol: "✅", "写完这句后加 /lint 回车，自动修标点和重复字"),
        Hint(HintID.checkPost, symbol: "📢", "发小红书前加 /checkpost，自动替换容易被限流的词"),
        Hint(HintID.stealthNote, symbol: "📝", "不想发出去的话，结尾加 /note：存进本地便签并清空输入框"),
        Hint(HintID.redact, symbol: "🛡️", "要发给别人时加 /mask，手机号、卡号自动打码"),
        Hint(HintID.selectionWrap, symbol: "「」", "选中文字后，顶栏会直接出现加引号、加粗、换大小写"),
    ]

    /// 两次提示之间的最小间隔，防止用户在连续几句话里被反复打断。
    static let globalCooldown: TimeInterval = 45
}

struct FeatureHintSeenStoreCache {
    private var cachedStore: FeatureHintSeenStore?

    mutating func load(_ loader: () -> FeatureHintSeenStore) -> FeatureHintSeenStore {
        if let cachedStore { return cachedStore }
        let loaded = loader()
        cachedStore = loaded
        return loaded
    }

    mutating func update(_ store: FeatureHintSeenStore) {
        cachedStore = store
    }

    mutating func invalidate() {
        cachedStore = nil
    }
}

/// 已看过提示的持久化记录。独立文件，不进 `LingxiSettings`（见 `FeatureHintCatalog` 的说明）。
struct FeatureHintSeenStore: Codable, Equatable {
    var seenIDs: [String] = []
    var lastShownAt: Date?

    static let fileName = "lingxi_feature_hints.json"
    static let maxStoredIDs = 32

    static func load() -> FeatureHintSeenStore {
        AppGroup.readJSON(FeatureHintSeenStore.self, from: fileName) ?? FeatureHintSeenStore()
    }

    var seen: Set<String> { Set(seenIDs) }

    /// 标记一条提示已看过。返回是否发生了变化（未变化时调用方不必写盘）。
    @discardableResult
    mutating func markSeen(_ id: String, at date: Date = Date()) -> Bool {
        var ids = seenIDs.filter { $0 != id }
        ids.append(id)
        // 只保留最近若干条；目录总共不到 32 条，正常情况下不会触发裁剪。
        if ids.count > Self.maxStoredIDs {
            ids.removeFirst(ids.count - Self.maxStoredIDs)
        }
        guard ids != seenIDs else {
            lastShownAt = date
            return true
        }
        seenIDs = ids
        lastShownAt = date
        return true
    }

    /// 距离上次出提示是否已超过冷却时间。
    func cooldownElapsed(_ interval: TimeInterval, now: Date = Date()) -> Bool {
        guard let lastShownAt else { return true }
        let elapsed = now.timeIntervalSince(lastShownAt)
        // 时钟回拨（elapsed < 0）视为已过冷却，不得导致永久不再提示。
        return elapsed < 0 || elapsed >= interval
    }

    func save() {
        AppGroup.writeJSON(self, to: Self.fileName, protected: false)
    }
}
