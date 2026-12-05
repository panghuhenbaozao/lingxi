import Foundation
import QuartzCore

/// 键盘大小写锁定状态（供全键盘画布与输入状态机共享）。
enum ShiftState: Equatable {
    case lowercase
    case shifted
    case capsLocked
}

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

/// 键盘中英文组合与候选状态快照（纯值类型状态机，可在 `LingxiTests` 无 UIKit 宿主下独立验证）。
struct KeyboardCompositionState {
    var isEnglishMode = false
    var shiftState: ShiftState = .lowercase
    var rawComposing = ""
    var englishComposing = ""
    var lockedT9Syllables: [String] = []
    var t9LeftSyllables: [String] = []
    var currentTokens: [PinyinToken] = []
    var editingSyllableIndex: Int?
    var savedSentenceCandidatesBeforeEdit: [PinyinCandidate] = []
    var currentCorrectedHint: String?
    var currentCandidates: [PinyinCandidate] = []
    var isCandidatesExpanded = false
    var pendingPhraseSegments: [(word: String, py: String)] = []
    var lastCommittedWord: String?
    var hasActiveMarkedText = false
    var activeMarkedTextLength = 0
    var openDoubleQuote = false
    var openSingleQuote = false
    var wubiEmptyCode = false
    var wubiDisplayBuffer: String?
    var uModeDisplayBuffer: String?
    var isLastInputFromGlide = false
    var lastSelectionUndo: SelectionUndoRecord?

    var isComposing: Bool {
        !rawComposing.isEmpty || !englishComposing.isEmpty
    }

    mutating func clearComposing() {
        rawComposing = ""
        englishComposing = ""
        lockedT9Syllables = []
        t9LeftSyllables = []
        currentTokens = []
        editingSyllableIndex = nil
        savedSentenceCandidatesBeforeEdit = []
        currentCorrectedHint = nil
        currentCandidates = []
        isCandidatesExpanded = false
        pendingPhraseSegments = []
        hasActiveMarkedText = false
        activeMarkedTextLength = 0
        wubiEmptyCode = false
        wubiDisplayBuffer = nil
        uModeDisplayBuffer = nil
        isLastInputFromGlide = false
    }

    mutating func toggleDoubleQuote() -> String {
        openDoubleQuote.toggle()
        return openDoubleQuote ? "“" : "”"
    }

    mutating func toggleSingleQuote() -> String {
        openSingleQuote.toggle()
        return openSingleQuote ? "‘" : "’"
    }
}
