import UIKit

/// 键盘面板（剪贴板 / 短语 / 话术 / 表情符号）内搜索。
/// 复用 AI 自由提问草稿（`aiPromptDraft`）+ 字母键盘 + 顶部实时输入坞：
/// - 不创建键盘内置 UITextField，绝不抢占宿主 FirstResponder；
/// - 中文可用拼音候选上屏成词、英文/数字直出，空格/退格/光标逻辑与 AI 草稿完全一致；
/// - 关键词经 `PanelSearchFilter` 实时回写到面板，点「完成」或回车回到面板查看筛选结果。
extension KeyboardViewController {
    /// 进入面板搜索：切到字母键盘并把输入坞切换为搜索条。
    func beginPanelSearch(_ target: PanelSearchTarget, initialQuery: String = "") {
        syncInputPrivacyStateIfNeeded()
        guard !isPrivateInputContext else {
            let reason: PrivacyDenialReason = isSecureField ? .secureField : .incognito
            toolbarView.showTransientNotice(PrivacyGate.message(for: reason))
            return
        }
        if target == .clipboard, !PrivacyGate.allows(.readClipboardHistory, in: clipboardPrivacyContext) {
            toolbarView.showTransientNotice(PrivacyGate.message(for: .incognito))
            return
        }
        if isTranslateMode {
            toggleTranslateMode()
        }
        // 仅丢弃未上屏的组合串（不把拼音/英文写进宿主正文），随后在内部草稿里输入关键词。
        clearAllComposing()
        panelSearchTarget = target
        aiPromptDraft = initialQuery
        aiPromptDraftContainsClipboard = false
        lastSelectionUndo = nil
        clearUndoBuffer()
        switchToPanel(.letters)
        refreshUI()
    }

    /// 结束面板搜索：提交当前拼音/英文并带着关键词回到来源面板。
    func finishPanelSearch() {
        guard let target = panelSearchTarget else { return }
        commitRawIfNeeded()
        // 英文模式下已敲的字母会同步进草稿；若尚有未并入的英文组合前缀（如候选替换后），补齐后再收尾。
        if !englishComposing.isEmpty {
            let draft = aiPromptDraft ?? ""
            if !draft.hasSuffix(englishComposing) {
                aiPromptDraft = draft + englishComposing
            }
        }
        let query = aiPromptDraft ?? ""
        panelSearchTarget = nil
        aiPromptDraft = nil
        clearAllComposing()
        applyPanelSearchQuery(query, target: target)
        switch target {
        case .clipboard: switchToPanel(.clipboard)
        case .emoji: switchToPanel(.emoji)
        }
        refreshUI()
    }

    /// 丢弃搜索状态（不切换面板），用于隐私态/键盘消失/切换面板时的清理。
    func discardPanelSearchState(clearPanelQueries: Bool) {
        guard panelSearchTarget != nil else { return }
        panelSearchTarget = nil
        aiPromptDraft = nil
        if clearPanelQueries {
            if panelRegistry.isCreated(.clipboardPanel) { clipboardPanel.applySearchQuery("") }
            if panelRegistry.isCreated(.emojiPanel) { emojiPanel.applySearchQuery("") }
        }
    }

    func applyPanelSearchQuery(_ query: String, target: PanelSearchTarget) {
        switch target {
        case .clipboard:
            if panelRegistry.isCreated(.clipboardPanel) { clipboardPanel.applySearchQuery(query) }
        case .emoji:
            if panelRegistry.isCreated(.emojiPanel) { emojiPanel.applySearchQuery(query) }
        }
    }
}
