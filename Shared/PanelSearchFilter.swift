import Foundation

/// 键盘内剪贴板 / 名片 / 草稿 / 话术 / 短语 / 表情面板的纯函数搜索与筛选逻辑。
/// 不依赖 UIKit，便于在 `LingxiTests` 中回归；键盘面板只负责展示。
enum PanelSearchFilter {
    /// 支持键盘内关键词搜索的面板。
    enum Target: Equatable {
        case clipboard
        case emoji

        var title: String {
            switch self {
            case .clipboard: return "剪贴板 / 短语 / 话术"
            case .emoji: return "表情 / 符号"
            }
        }
    }

    /// 剪贴板历史筛选 chip（与主 App 剪贴板页保持一致：全部 / 置顶 / 验证码 / 链接，另补文本 / 号码）。
    enum HistoryFilter: Int, CaseIterable {
        case all
        case pinned
        case code
        case link
        case text
        case phone

        var title: String {
            switch self {
            case .all: return "全部"
            case .pinned: return "置顶"
            case .code: return "验证码"
            case .link: return "链接"
            case .text: return "文本"
            case .phone: return "号码"
            }
        }

        func matches(_ item: ClipboardItem) -> Bool {
            switch self {
            case .all: return true
            case .pinned: return item.isPinned
            case .code: return item.category == .code || item.extractedCode != nil
            case .link: return item.category == .url
            case .text: return item.category == .text
            case .phone: return item.category == .phone
            }
        }
    }

    static func normalize(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func clipboardItems(_ items: [ClipboardItem], filter: HistoryFilter, query: String) -> [ClipboardItem] {
        let q = normalize(query)
        return items.filter { item in
            guard filter.matches(item) else { return false }
            guard !q.isEmpty else { return true }
            if item.text.lowercased().contains(q) { return true }
            if let code = item.extractedCode?.lowercased(), code.contains(q) { return true }
            if item.category.badgeText.lowercased().contains(q) { return true }
            return false
        }
    }

    static func phraseCategories(_ phrases: [QuickPhrase]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for phrase in phrases {
            let category = phrase.category.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !category.isEmpty, seen.insert(category).inserted else { continue }
            result.append(category)
        }
        return result
    }

    static func phrases(_ phrases: [QuickPhrase], category: String?, query: String) -> [QuickPhrase] {
        let q = normalize(query)
        return phrases.filter { phrase in
            if let category, phrase.category != category { return false }
            guard !q.isEmpty else { return true }
            return phrase.title.lowercased().contains(q)
                || phrase.content.lowercased().contains(q)
                || phrase.category.lowercased().contains(q)
        }
    }

    static func cards(_ cards: [PersonalFillCard], query: String) -> [PersonalFillCard] {
        let q = normalize(query)
        guard !q.isEmpty else { return cards }
        return cards.filter { card in
            if card.title.lowercased().contains(q) { return true }
            if card.kind.displayTitle.lowercased().contains(q) { return true }
            return card.fields.contains {
                $0.label.lowercased().contains(q) || $0.value.lowercased().contains(q)
            }
        }
    }

    static func drafts(_ drafts: [SavedDraftRecord], query: String) -> [SavedDraftRecord] {
        let q = normalize(query)
        guard !q.isEmpty else { return drafts }
        return drafts.filter { $0.text.lowercased().contains(q) }
    }

    /// 表情 / 颜文字 / 符号关键词搜索：复用 `EmojiCatalog.search`（拼音、简拼、英文与中文名均可命中）。
    static func emojiSymbols(query: String, limit: Int = 120) -> [String] {
        let q = normalize(query)
        guard !q.isEmpty else { return [] }
        var results: [String] = []
        var seen = Set<String>()
        for entry in EmojiCatalog.search(q, limit: limit) where seen.insert(entry.symbol).inserted {
            results.append(entry.symbol)
        }
        return results
    }
}
