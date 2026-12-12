import Foundation

/// 键盘大小写锁定状态（供全键盘画布与输入状态机共享）。
enum ShiftState: Equatable {
    case lowercase
    case shifted
    case capsLocked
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
