import UIKit

extension KeyboardViewController {
    /// 空格确认纠错：仅当用户在设置里开启「英文空格自动纠错」时，把光标前明显拼错的英文整词替换为词典正确拼写。
    /// 真实单词、缩写、驼峰品牌词、邮箱/网址等技术输入框一律不动；纠正后写入「撤销」记录并弹提示，可一键恢复。
    func englishSpaceCorrectionCandidate(for typed: String) -> String? {
        guard isEnglishMode,
              settings.englishAutoCorrectOnSpace,
              !isPrivateInputContext,
              !typed.isEmpty,
              let engine else { return nil }
        switch cachedKeyboardType {
        case .emailAddress, .URL, .webSearch, .numberPad, .phonePad, .decimalPad, .numbersAndPunctuation, .asciiCapableNumberPad:
            return nil
        default:
            break
        }
        guard let corrected = EnglishSpaceCorrection.correction(
            for: typed,
            exactWord: { engine.exactEnglish(for: $0) }
        ), corrected != typed else { return nil }
        return corrected
    }

    /// 尝试在按空格时纠正当前英文整词。返回 true 表示已替换并插入空格（不会再走普通空格流程）。
    @discardableResult
    func applyEnglishSpaceCorrectionIfNeeded(typed: String) -> Bool {
        guard let corrected = englishSpaceCorrectionCandidate(for: typed) else { return false }
        let replacement = corrected + " "

        if !isPrivateInputContext, let draft = aiPromptDraft {
            let del = InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: typed, documentBeforeInput: draft)
            guard del > 0 else { return false }
            let originalDraft = draft + " "
            var updated = draft
            updated.removeLast(del)
            aiPromptDraft = updated + replacement
            clearUndoBuffer()
            setUndoBuffer(
                text: originalDraft,
                wasComposing: true,
                title: "撤销纠错",
                restoreTarget: panelSearchTarget != nil ? .panelSearch : .aiDraft
            )
            recordTypingStatsIfAllowed {
                TypingStatsStore.shared.recordCommit(text: replacement, context: $0)
            }
            autoCapitalizeIfNeeded()
            refreshUI()
            toolbarView.showTransientNotice("已纠正为 \(corrected)，点撤销可恢复")
            return true
        }

        if !isPrivateInputContext, isTranslateMode {
            let del = InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: typed, documentBeforeInput: translateSourceBuffer)
            guard del > 0 else { return false }
            let originalSource = translateSourceBuffer + " "
            translateSourceBuffer.removeLast(del)
            appendToTranslateSource(replacement)
            clearUndoBuffer()
            setUndoBuffer(text: originalSource, wasComposing: true, title: "撤销纠错", restoreTarget: .translateSource)
            autoCapitalizeIfNeeded()
            refreshUI()
            toolbarView.showTransientNotice("已纠正为 \(corrected)，点撤销可恢复")
            return true
        }

        let before = hostSnapshot.isValid ? hostSnapshot.beforeInput : textDocumentProxy.documentContextBeforeInput
        let del = InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: typed, documentBeforeInput: before)
        guard del > 0 else { return false }
        clearUndoBuffer()
        lastSelectionUndo = nil
        setUndoBuffer(
            text: typed + " ",
            currentText: replacement,
            title: "撤销纠错",
            hostDocumentIdentifier: textDocumentProxy.documentIdentifier
        )
        performEdit {
            for _ in 0..<del {
                self.textDocumentProxy.deleteBackward()
            }
            self.textDocumentProxy.insertText(replacement)
        }
        invalidateHostContextSnapshot()
        let netChars = max(0, replacement.count - del)
        if netChars > 0 {
            recordTypingStatsIfAllowed {
                TypingStatsStore.shared.recordCommit(text: String(replacement.suffix(netChars)), context: $0)
            }
        }
        autoCapitalizeIfNeeded()
        refreshUI()
        toolbarView.showTransientNotice("已纠正为 \(corrected)，点撤销可恢复")
        return true
    }
}
