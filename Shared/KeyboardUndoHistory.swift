import Foundation
import QuartzCore

/// 退格重选记录（上屏后按 ⌫ 立刻撤销文本、恢复拼音，并同步回退 UserLexicon 误学记录）。
struct SelectionUndoRecord: Equatable {
    let committedText: String
    let rawComposing: String
    let prevLastCommittedWord: String?
    let inTranslateBuffer: Bool
    let learnRecord: UserLearnRecord?
    let extraLearnRecord: UserLearnRecord?
    let createdAt: TimeInterval

    /// 退格重选仅在上屏后极短时间窗内有效（对齐微信/Gboard 手感），
    /// 超时后按普通删除处理，避免用户正常删字时拼音被意外恢复回来。
    static let validityWindow: TimeInterval = 6.0

    init(
        committedText: String,
        rawComposing: String,
        prevLastCommittedWord: String?,
        inTranslateBuffer: Bool,
        learnRecord: UserLearnRecord?,
        extraLearnRecord: UserLearnRecord?,
        createdAt: TimeInterval = CACurrentMediaTime()
    ) {
        self.committedText = committedText
        self.rawComposing = rawComposing
        self.prevLastCommittedWord = prevLastCommittedWord
        self.inTranslateBuffer = inTranslateBuffer
        self.learnRecord = learnRecord
        self.extraLearnRecord = extraLearnRecord
        self.createdAt = createdAt
    }

    func isExpired(at now: TimeInterval = CACurrentMediaTime()) -> Bool {
        now - createdAt > Self.validityWindow
    }

    var isExpired: Bool {
        isExpired()
    }
}

/// 键盘后悔键的纯值类型状态机。正文仅保留在当前键盘进程内，绝不写入 App Group 或云同步。
enum KeyboardUndoOperation: Equatable {
    /// 删除原文后，再次插入 originalText 即可恢复。
    case restoreDeleted
    /// 插入 currentText 后，再次删除 currentText 即可撤回。
    case removeInserted
    /// 将 originalText 替换为 currentText。
    case replaceText
    /// 恢复尚未上屏的拼音/AI 草稿/翻译源文本。
    case restoreComposing
}

/// `.restoreComposing` 撤销记录必须回到同一类缓冲区，避免跨草稿/翻译/拼音上下文误写。
enum KeyboardUndoRestoreTarget: Equatable {
    case aiDraft
    case panelSearch
    case translateSource
    case pinyin
}

struct KeyboardUndoEntry: Equatable {
    let operation: KeyboardUndoOperation
    let originalText: String
    let currentText: String
    let title: String
    let createdAt: TimeInterval
    let selectionUndo: SelectionUndoRecord?
    /// 操作发生后的宿主光标前文本快照。撤销时必须仍然完全一致，否则说明用户或宿主已改动正文，拒绝执行。
    let documentBeforeAfterEdit: String?
    /// 非空时，撤销前要求当前缓冲区类型与记录时一致（仅新写入的记录携带；旧记录为 nil 保持兼容）。
    let restoreTarget: KeyboardUndoRestoreTarget?
    /// 非空时，撤销前要求宿主仍在同一个输入框（documentIdentifier 一致）。
    let hostDocumentIdentifier: UUID?

    init(
        operation: KeyboardUndoOperation,
        originalText: String,
        currentText: String,
        title: String,
        createdAt: TimeInterval,
        selectionUndo: SelectionUndoRecord? = nil,
        documentBeforeAfterEdit: String? = nil,
        restoreTarget: KeyboardUndoRestoreTarget? = nil,
        hostDocumentIdentifier: UUID? = nil
    ) {
        self.operation = operation
        self.originalText = originalText
        self.currentText = currentText
        self.title = title
        self.createdAt = createdAt
        self.selectionUndo = selectionUndo
        self.documentBeforeAfterEdit = documentBeforeAfterEdit
        self.restoreTarget = restoreTarget
        self.hostDocumentIdentifier = hostDocumentIdentifier
    }
}

struct KeyboardUndoHistory: Equatable {
    static let validityWindow: TimeInterval = 12
    static let maximumEntries = 8
    static let maximumTextLength = 4_000

    private(set) var entries: [KeyboardUndoEntry] = []
    /// 最近一次 popValid 是「有历史但被拒绝」时为 true，供调用方区分「没东西可撤」与「想撤但不能撤」。
    private(set) var wasLastPopRejected = false

    var current: KeyboardUndoEntry? { entries.last }

    mutating func record(_ entry: KeyboardUndoEntry) {
        wasLastPopRejected = false
        guard !entry.originalText.isEmpty || !entry.currentText.isEmpty,
              entry.originalText != entry.currentText,
              entry.originalText.count <= Self.maximumTextLength,
              entry.currentText.count <= Self.maximumTextLength else { return }
        entries.append(entry)
        if entries.count > Self.maximumEntries {
            entries.removeFirst(entries.count - Self.maximumEntries)
        }
    }

    /// 仅在宿主仍保持撤销前的文本状态时允许执行，避免发送后误删另一段文字。
    /// 返回 nil 表示不可撤销；此时 `wasLastPopRejected` 说明是「有历史但被拒绝」还是「本来就没有」。
    mutating func popValid(documentBeforeInput: String?, now: TimeInterval) -> KeyboardUndoEntry? {
        defer { entries.removeAll() }
        guard let entry = entries.last else {
            wasLastPopRejected = false
            return nil
        }
        wasLastPopRejected = true
        guard now - entry.createdAt <= Self.validityWindow else { return nil }
        switch entry.operation {
        case .restoreDeleted:
            // 普通删除：删除刚完成时的光标前文本必须仍是当前文本的**结尾**。
            // 用后缀而非全等：`documentContextBeforeInput` 返回的是系统截断后的有限文本，
            // 截断点漂移不应导致「明明能撤却撤不了」；而用户若在删除后又打了字，
            // 快照就不再是结尾，照样拒绝——安全性与全等一致，误拒更少。
            // 特例：删到行首时快照为空串，而任何字符串都以空串为后缀，此时必须要求当前文本也为空，
            // 否则校验形同虚设。
            guard entry.currentText.isEmpty, let expected = entry.documentBeforeAfterEdit else { return nil }
            if expected.isEmpty {
                guard documentBeforeInput?.isEmpty == true else { return nil }
            } else {
                guard documentBeforeInput?.hasSuffix(expected) == true else { return nil }
            }
        case .replaceText:
            // 替换：上屏的 currentText 必须仍紧邻光标。
            guard let before = documentBeforeInput, before.hasSuffix(entry.currentText) else { return nil }
        case .removeInserted:
            guard let before = documentBeforeInput, before.hasSuffix(entry.currentText) else { return nil }
        case .restoreComposing:
            break
        }
        return entry
    }

    mutating func clearForExternalDocumentChange() {
        entries.removeAll(keepingCapacity: true)
        wasLastPopRejected = false
    }

    /// 清空历史。返回是否真的有内容被清掉（供调用方决定要不要停定时器、刷新工具栏）。
    @discardableResult
    mutating func removeAll() -> Bool {
        wasLastPopRejected = false
        guard !entries.isEmpty else { return false }
        entries.removeAll()
        return true
    }
}
