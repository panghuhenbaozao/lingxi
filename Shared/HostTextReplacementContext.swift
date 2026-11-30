import Foundation

/// 只在内存中保留替换位置的短快照。请求期间移动光标、改变文字或切换输入框后禁止删除原文。
struct HostTextReplacementContext: Equatable {
    let documentID: UUID
    let before: String?
    let selection: String?
    let after: String?

    init(documentID: UUID, before: String?, selection: String?, after: String?) {
        self.documentID = documentID
        self.before = before.map { String($0.suffix(800)) }
        self.selection = selection
        self.after = after.map { String($0.prefix(80)) }
    }

    func allowsReplacement(in current: HostTextReplacementContext, deleteCount: Int) -> Bool {
        guard self == current, deleteCount > 0 else { return false }
        if let selection, !selection.isEmpty { return true }
        guard let before else { return false }
        return before.count >= deleteCount
    }
}
