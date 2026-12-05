import Foundation

/// 键盘会话打字习惯聚合缓冲（仅累计数值与混淆计数，绝不保存任何输入正文）。
struct KeyboardSessionHabitBuffer: Equatable {
    static let autoFlushThresholdChars = 8

    var startedAt: Date?
    var committedChars: Int = 0
    var committedWords: Int = 0
    var deleteCount: Int = 0
    var undoLearnCount: Int = 0
    var glideWords: Int = 0
    var typoCorrectedCount: Int = 0
    var confusionCounts: [String: Int] = [:]
    var englishMixWords: Int = 0
    var digitMixCount: Int = 0
    var emojiPickCount: Int = 0
    var bracketPairCount: Int = 0
    var longDraftCount: Int = 0
    var vModeCount: Int = 0

    var shouldAutoFlush: Bool {
        committedChars >= Self.autoFlushThresholdChars
    }

    mutating func recordCommittedText(_ inserted: String, at now: Date = Date()) {
        guard !inserted.isEmpty else { return }
        if startedAt == nil {
            startedAt = now
        }
        committedChars += inserted.count
        committedWords += 1

        var asciiLetterRun = 0
        var hasDigit = false
        var hasEmoji = false
        for scalar in inserted.unicodeScalars {
            if (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122) {
                asciiLetterRun += 1
            } else if scalar.value >= 48 && scalar.value <= 57 {
                hasDigit = true
            } else if scalar.properties.isEmojiPresentation {
                hasEmoji = true
            }
        }
        if asciiLetterRun >= 2 { englishMixWords += 1 }
        if hasDigit { digitMixCount += 1 }
        if hasEmoji { emojiPickCount += 1 }
        if inserted.contains("()") || inserted.contains("（）") || inserted.contains("《》") || inserted.contains("“”") || inserted.contains("「」") {
            bracketPairCount += 1
        }
    }

    mutating func recordConfusions(_ detected: [String: Int]) {
        for (key, value) in detected where value > 0 {
            confusionCounts[key, default: 0] += value
        }
    }

    func buildFlushPayloads(
        settings: LingxiSettings,
        isSearchField: Bool,
        now: Date = Date()
    ) -> (observation: TypingObservationSample, event: TypingHabitEventPayload)? {
        guard committedChars > 0 else { return nil }
        let start = startedAt ?? now
        let duration = max(1, min(300, Int(now.timeIntervalSince(start))))
        let topConfusionKey = confusionCounts.max(by: { $0.value < $1.value })?.key ?? ""

        let observation = TypingObservationSample(
            charsCommitted: committedChars,
            wordsCommitted: max(1, committedWords),
            backspaceCount: deleteCount,
            typoFixHits: typoCorrectedCount,
            englishMixWords: englishMixWords,
            digitMixCount: digitMixCount,
            emojiPickCount: emojiPickCount,
            bracketPairCount: bracketPairCount,
            longDraftCount: longDraftCount,
            vmodeToolCount: vModeCount,
            glideWordCount: glideWords,
            traditionalCount: settings.traditionalChineseEnabled ? committedChars : 0,
            fuzzyConfusionKey: topConfusionKey,
            fieldKind: isSearchField ? "search" : "general"
        )
        let event = TypingHabitEventPayload(
            startedAt: Int(start.timeIntervalSince1970),
            durationSeconds: duration,
            committedChars: committedChars,
            committedWords: max(1, committedWords),
            deleteCount: deleteCount,
            undoLearnCount: undoLearnCount,
            glideWords: glideWords,
            typoCorrectedCount: typoCorrectedCount,
            schemeID: settings.inputScheme.rawValue,
            layoutID: settings.layoutMode.rawValue,
            confusionCounts: confusionCounts
        )
        return (observation, event)
    }

    mutating func reset() {
        self = KeyboardSessionHabitBuffer()
    }
}
