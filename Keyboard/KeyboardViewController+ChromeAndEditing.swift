import UIKit

extension KeyboardViewController {
    // MARK: - 面板切换与主题刷新

    func switchToPanel(_ target: ActivePanel, autoPrepareScreenshot: Bool = true) {
        // 搜索中直接切到其他面板（工具栏剪贴板/表情等）：结束搜索并把已输入关键词应用到来源面板。
        if panelSearchTarget != nil, target != .letters {
            let query = aiPromptDraft ?? ""
            let searchTarget = panelSearchTarget
            discardPanelSearchState(clearPanelQueries: false)
            clearAllComposing()
            if target == .clipboard, searchTarget == .clipboard, panelRegistry.isCreated(.clipboardPanel) {
                clipboardPanel.applySearchQuery(query)
            } else if target == .emoji, searchTarget == .emoji, panelRegistry.isCreated(.emojiPanel) {
                emojiPanel.applySearchQuery(query)
            }
        }
        // AI 面板与内部输入缓冲区不编辑宿主正文；切入时废弃宿主文本的旧撤销入口。
        if target == .ai || aiPromptDraft != nil || isTranslateMode {
            lastSelectionUndo = nil
            clearUndoBuffer()
        }
        lettersCanvas.resetTransientTouches()
        if panelRegistry.isCreated(.t9Canvas) {
            t9Canvas.resetTransientTouches()
        }
        if panelRegistry.isCreated(.numberPad) {
            numberPad.resetTransientTimers()
        }
        if panelRegistry.isCreated(.emojiPanel) {
            emojiPanel.resetTransientTimers()
        }
        toolbarView.dismissTransientOverlays()
        if activePanel == .voice && target != .voice && panelRegistry.isCreated(.voicePanel) {
            voicePanel.stopAllRecording(runFinalTranslate: false)
        }
        if activePanel == .ai && target != .ai && panelRegistry.isCreated(.aiPanel) {
            aiPanel.cancelActiveWork()
        }
        if activePanel == .screenshot && target != .screenshot && panelRegistry.isCreated(.screenshotPanel) {
            screenshotPanel.cancelActiveWork()
        }
        let previousPanel = activePanel
        if isCandidatesExpanded {
            setCandidatesExpanded(false, requery: false)
        } else {
            invalidateCandidateComputation(preservingCandidatePriority: true)
        }
        activePanel = target

        // 首次切换到对应面板时按需懒创建并挂载 AutoLayout，冷启动不耗分毫内存
        switch target {
        case .letters:
            if isUsingT9Layout { mountSubpanelIfNeeded(t9Canvas) }
            else { mountSubpanelIfNeeded(lettersCanvas) }
        case .numbers:
            mountSubpanelIfNeeded(numberPad)
        case .emoji:
            mountSubpanelIfNeeded(emojiPanel)
        case .clipboard:
            mountSubpanelIfNeeded(clipboardPanel)
        case .ai:
            mountSubpanelIfNeeded(aiPanel)
        case .voice:
            mountSubpanelIfNeeded(voicePanel)
        case .screenshot:
            mountSubpanelIfNeeded(screenshotPanel)
        case .quickSettings:
            mountSubpanelIfNeeded(quickSettingsPanel)
        case .editPad:
            mountSubpanelIfNeeded(editPadPanel)
        }

        updatePreferredHeight()
        updateVisiblePanel(animated: target != previousPanel)

        switch target {
        case .emoji:
            emojiPanel.configure(theme: resolvedTheme, packQuickTokens: activeLayoutPackQuickTokens)
        case .clipboard:
            clipboardPanel.configure(
                theme: resolvedTheme,
                activeFontStyle: StylishFontStyle(rawValue: settings.stylishFontID) ?? .normal
            )
        case .quickSettings:
            reloadConfigurationIfNeeded()
            quickSettingsPanel.configure(
                theme: resolvedTheme,
                settings: settings,
                customization: themeCustomization,
                isSystemDark: isDarkInterface,
                hasFullAccess: hasFullAccess
            )
        case .numbers:
            let (retTitle, _) = returnKeyAppearance()
            numberPad.configure(
                theme: resolvedTheme,
                isChineseMode: !isEnglishMode,
                returnTitle: retTitle,
                packQuickTokens: activeLayoutPackQuickTokens
            )
        case .editPad:
            editPadPanel.apply(theme: resolvedTheme)
        case .voice:
            voicePanel.prepare(theme: resolvedTheme, hasFullAccess: hasFullAccess)
        case .screenshot:
            if autoPrepareScreenshot {
                screenshotPanel.prepare(
                    theme: resolvedTheme,
                    settings: settings,
                    hasFullAccess: hasFullAccess,
                    autoAnalyzeLatest: true
                )
            }
        case .letters, .ai:
            break
        }
        if target == .letters, !rawComposing.isEmpty {
            recomputeCandidates(preserveCandidatePriority: true)
        }
        refreshUI()
    }

    func updateVisiblePanel(animated: Bool = false) {
        let showMainLetters = (activePanel == .letters) && !isCandidatesExpanded
        if showMainLetters && isUsingT9Layout {
            mountSubpanelIfNeeded(t9Canvas)
        }
        panelRegistry.applyVisibility(lettersCanvas, visible: showMainLetters && !isUsingT9Layout, animated: animated)
        if panelRegistry.isCreated(.t9Canvas) {
            panelRegistry.applyVisibility(t9Canvas, visible: showMainLetters && isUsingT9Layout, animated: animated)
        }
        if panelRegistry.isCreated(.expandedCandidates) {
            panelRegistry.applyVisibility(expandedCandidates, visible: isCandidatesExpanded, animated: animated)
        }
        if panelRegistry.isCreated(.numberPad) {
            panelRegistry.applyVisibility(numberPad, visible: activePanel == .numbers, animated: animated)
        }
        if panelRegistry.isCreated(.emojiPanel) {
            panelRegistry.applyVisibility(emojiPanel, visible: activePanel == .emoji, animated: animated)
        }
        if panelRegistry.isCreated(.clipboardPanel) {
            panelRegistry.applyVisibility(clipboardPanel, visible: activePanel == .clipboard, animated: animated)
        }
        if panelRegistry.isCreated(.aiPanel) {
            panelRegistry.applyVisibility(aiPanel, visible: activePanel == .ai, animated: animated)
        }
        if panelRegistry.isCreated(.voicePanel) {
            panelRegistry.applyVisibility(voicePanel, visible: activePanel == .voice, animated: animated)
        }
        if panelRegistry.isCreated(.screenshotPanel) {
            panelRegistry.applyVisibility(screenshotPanel, visible: activePanel == .screenshot, animated: animated)
        }
        if panelRegistry.isCreated(.quickSettingsPanel) {
            panelRegistry.applyVisibility(quickSettingsPanel, visible: activePanel == .quickSettings, animated: animated)
        }
        if panelRegistry.isCreated(.editPadPanel) {
            panelRegistry.applyVisibility(editPadPanel, visible: activePanel == .editPad, animated: animated)
        }
    }

    func applyThemeAndSettings() {
        // 强制锁死自身 tintColor 与背景底色，彻底防止抖音/B站/其他宿主 App 的紫色系统主题色渗入键盘按钮
        view.tintColor = resolvedTheme.accentFill
        rootContainer.tintColor = resolvedTheme.accentFill
        rootContainer.backgroundColor = resolvedTheme.canvasTop
        backdropView.apply(theme: resolvedTheme)
        liveDockView.apply(theme: resolvedTheme)
        toolbarView.apply(theme: resolvedTheme)
        toolbarView.candidateBar.applyCandidateFontSize(CGFloat(settings.candidateFontSize))
        if panelRegistry.isCreated(.expandedCandidates) {
            expandedCandidates.apply(theme: resolvedTheme)
            expandedCandidates.applyCandidateFontSize(CGFloat(settings.candidateFontSize))
        }
        if panelRegistry.isCreated(.editPadPanel) {
            editPadPanel.apply(theme: resolvedTheme)
        }
        if panelRegistry.isCreated(.numberPad) {
            let (retTitle, _) = returnKeyAppearance()
            numberPad.configure(
                theme: resolvedTheme,
                isChineseMode: !isEnglishMode,
                returnTitle: retTitle,
                packQuickTokens: activeLayoutPackQuickTokens
            )
        }
        if panelRegistry.isCreated(.emojiPanel) && activePanel == .emoji {
            emojiPanel.configure(theme: resolvedTheme, packQuickTokens: activeLayoutPackQuickTokens)
        }
        if activePanel == .quickSettings && panelRegistry.isCreated(.quickSettingsPanel) {
            quickSettingsPanel.updateTheme(
                resolvedTheme,
                settings: settings,
                customization: themeCustomization,
                isSystemDark: isDarkInterface
            )
        } else if activePanel == .clipboard && panelRegistry.isCreated(.clipboardPanel) {
            clipboardPanel.configure(
                theme: resolvedTheme,
                activeFontStyle: StylishFontStyle(rawValue: settings.stylishFontID) ?? .normal
            )
        } else if activePanel == .ai && panelRegistry.isCreated(.aiPanel) {
            aiPanel.applyTheme(resolvedTheme)
        } else if activePanel == .voice && panelRegistry.isCreated(.voicePanel) {
            voicePanel.applyTheme(resolvedTheme)
        } else if activePanel == .screenshot && panelRegistry.isCreated(.screenshotPanel) {
            screenshotPanel.applyTheme(resolvedTheme)
        }
        refreshUI()
    }

    func refreshUI() {
        refreshClipboardPrivacyState()
        refreshToolbar()
        refreshCanvas()
        updateVisiblePanel()
    }

    func refreshToolbar() {
        var composingDisplay: String
        if rawComposing.isEmpty {
            // 英文联想模式：输入中预览要可见（打字就有显示，不能空）
            composingDisplay = englishComposing
        } else if !isEnglishMode && !isUsingT9Layout && SmartCandidateHelper.isVToolQuery(rawComposing, scheme: settings.inputScheme) {
            if rawComposing.count == 1 && CustomWordStore.match(rawInput: rawComposing).isEmpty {
                let keyHint = settings.inputScheme == .quanpin ? "v" : "V"
                composingDisplay = "🧰 \(keyHint)模式 · vdz名片 / vkp开票 / vaa368/4 / vdk100/30/3.5 / vpw16"
            } else {
                composingDisplay = "🧰 \(rawComposing)"
            }
        } else if let uDisp = uModeDisplayBuffer, !uDisp.isEmpty {
            composingDisplay = "🔍 \(uDisp)"
        } else if let wbDisp = wubiDisplayBuffer, !wbDisp.isEmpty {
            composingDisplay = "五笔 · \(wbDisp)"
        } else if candidateComputeTask != nil {
            composingDisplay = rawComposing
        } else if let fix = currentCorrectedHint {
            composingDisplay = "✨ 纠错: \(fix)"
        } else if !currentTokens.isEmpty {
            composingDisplay = PinyinSegmenter.displayPinyin(for: currentTokens)
        } else {
            composingDisplay = rawComposing
        }
        if !composingDisplay.isEmpty && settings.traditionalChineseEnabled && !composingDisplay.hasPrefix("🧰") {
            composingDisplay = "[繁] " + composingDisplay
        }

        let translateState: TopToolbarView.TranslateBarState? = isTranslateMode
            ? TopToolbarView.TranslateBarState(
                targetLanguage: settings.translateTargetLang,
                formalTone: settings.translateFormalTone,
                sourceText: translateSourceBuffer,
                translatedText: translatePreviewText,
                isTranslating: translateIsStreaming,
                errorText: translateErrorText
            )
            : nil

        // 当用户未在主动拼写 (rawComposing 与 englishComposing 均为空) 且存在未处理的「新复制内容 / 短信验证码」时，
        // 顶栏优先展示全栏剪贴板/验证码接管胶囊，暂不展示闲置下一词联想，确保复制即见！
        let isActivelyComposing = !rawComposing.isEmpty || !englishComposing.isEmpty
        let effectiveCandidates = (!isActivelyComposing && pasteMonitor.bannerState != .hidden)
            ? []
            : currentCandidates

        let isVToolActive = !rawComposing.isEmpty && !isEnglishMode && !isUsingT9Layout && SmartCandidateHelper.isVToolQuery(rawComposing, scheme: settings.inputScheme)
        let composingSyllables: [String] = (!rawComposing.isEmpty && !isUsingT9Layout && !isVToolActive && !settings.traditionalChineseEnabled && currentCorrectedHint == nil && wubiDisplayBuffer == nil && uModeDisplayBuffer == nil && currentTokens.count >= 2 && currentTokens.allSatisfy({ !($0.lockedSyllable ?? $0.text).isEmpty }))
            ? currentTokens.map { $0.lockedSyllable ?? $0.text }
            : []
        // 全部走本地快照，零跨进程 XPC 阻塞！
        let secureNow = isSecureField
        let activeSelectedText: String? = (!isActivelyComposing && settings.selectionMagicEnabled && !secureNow)
            ? hostSnapshot.selectedText
            : nil
        let inlineAICmd: InlineAICommandMatch? = (!secureNow && !isActivelyComposing && activePanel == .letters)
            ? InlineAICommandDetector.detect(
                in: hostSnapshot.beforeInput ?? "",
                customPrefix: cachedAITriggerPrefix,
                customPrompts: cachedCustomPrompts,
                pipelines: cachedAIPipelines,
                translateTargetLang: settings.translateTargetLang
            )
            : nil

        let dockMode = currentLiveDockMode()
        liveDockView.update(mode: dockMode)
        if abs(dockMode.preferredHeight - lastAppliedDockHeight) > 0.5 {
            updatePreferredHeight()
        }

        if isActivelyComposing {
            pendingDetectedScreenshot = nil
        } else if let pending = pendingDetectedScreenshot, Date().timeIntervalSince(pending.detectedAt) > 45 {
            pendingDetectedScreenshot = nil
        }
        let screenshotPillLabel: String? = (!isActivelyComposing && activePanel == .letters)
            ? pendingDetectedScreenshot.map { $0.fromPasteboard ? "📷 剪贴板截屏" : "📷 刚截的屏" }
            : nil

        // 语气偏冲提醒：仅在字母面板空闲且非安全/无痕时本地离线评估光标前最后一行，绝不存储或上传。
        let activeImpulseDraft: String? = {
            guard !secureNow, !settings.incognitoModeEnabled, !isActivelyComposing, activePanel == .letters else { return nil }
            let beforeAll = hostSnapshot.isValid
                ? (hostSnapshot.beforeInput ?? "")
                : (textDocumentProxy.documentContextBeforeInput ?? "")
            let trailingLine = String(beforeAll.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard trailingLine.count >= 6, trailingLine.count <= 260 else { return nil }
            return CommunicationGuardEngine.analyzeEmotion(trailingLine).shouldWarnInKeyboard ? trailingLine : nil
        }()

        let isIdlePredictionMode = !isActivelyComposing && !effectiveCandidates.isEmpty
        let idleFeatureHint = evaluateFeatureHint(
            isActivelyComposing: isActivelyComposing,
            hasSelectedText: activeSelectedText?.isEmpty == false,
            inlineCommand: inlineAICmd
        )
        toolbarView.update(
            composingDisplay: composingDisplay,
            composingSyllables: composingSyllables,
            activeSyllableIndex: editingSyllableIndex,
            candidates: effectiveCandidates,
            expanded: isCandidatesExpanded,
            showUndo: undoHistory.current != nil && activePanel != .ai && (
                (aiPromptDraft == nil && !isTranslateMode) || undoHistory.current?.operation == .restoreComposing
            ),
            undoTitle: undoHistory.current?.title,
            bannerState: pasteMonitor.bannerState,
            aiPanelActive: activePanel == .ai,
            layoutMode: settings.layoutMode,
            aiPromptDraft: panelSearchTarget == nil ? aiPromptDraft : nil,
            translateState: translateState,
            selectedHostText: activeSelectedText,
            inlineAICommand: inlineAICmd,
            hasFullAccess: hasFullAccess,
            toolbarLayout: settings.toolbarLayout,
            showComposingStrip: settings.showComposingStrip,
            isIdlePredictionMode: isIdlePredictionMode,
            screenshotDetectedLabel: screenshotPillLabel,
            isIncognito: settings.incognitoModeEnabled,
            impulseDraft: activeImpulseDraft,
            candidateGeneration: candidateGeneration
        )
        // 功能发现提示排在最后：顶栏更新完成后再出，避免被同一帧的布局覆盖。
        if let hint = idleFeatureHint {
            toolbarView.showTransientNotice("\(hint.symbol) \(hint.text)")
        }
    }

    // MARK: - v5.0 专业编辑台与长句点击音节免退格回溯改字

    func enterRetroactiveSyllableEdit(at idx: Int) {
        guard currentTokens.indices.contains(idx), let engine else { return }
        invalidateCandidateComputation(preservingCandidatePriority: false)
        if editingSyllableIndex == idx {
            editingSyllableIndex = nil
            if !savedSentenceCandidatesBeforeEdit.isEmpty {
                currentCandidates = savedSentenceCandidatesBeforeEdit
                savedSentenceCandidatesBeforeEdit = []
                syncExpandedCandidatesIfVisible()
            }
            refreshUI()
            return
        }
        if savedSentenceCandidatesBeforeEdit.isEmpty {
            savedSentenceCandidatesBeforeEdit = currentCandidates
        }
        editingSyllableIndex = idx
        TypingStatsStore.shared.recordResplit(context: typingStatsContext())
        let singleList = engine.candidatesForSingleToken(currentTokens[idx], isT9: isUsingT9Layout, settings: settings, limit: 360)
        if !singleList.isEmpty {
            currentCandidates = singleList
            syncExpandedCandidatesIfVisible()
        }
        refreshUI()
    }

    private var activeLayoutPackQuickTokens: [String] {
        CustomKeyboardLayoutPack.find(id: settings.activeLayoutPackID)?.quickStripTokens ?? []
    }

    func transformSelectedOrLastLine(using transform: (String) -> String) {
        commitRawIfNeeded()
        if let sel = textDocumentProxy.selectedText, !sel.isEmpty {
            let out = transform(sel)
            if out != sel && !out.isEmpty {
                lastSelectionUndo = nil
                clearUndoBuffer()
                setUndoBuffer(text: sel, currentText: out, title: "撤销改写")
                KeyboardVibrator.shared.mediumTap()
                performEdit {
                    self.textDocumentProxy.deleteBackward()
                    self.textDocumentProxy.insertText(out)
                }
            }
            return
        }
        if let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty {
            let tail = String(before.suffix(min(300, max(120, cachedAIContextCharLimit))))
            let targetLine = tail.components(separatedBy: .newlines).last ?? tail
            guard !targetLine.isEmpty else { return }
            let out = transform(targetLine)
            if out != targetLine && !out.isEmpty {
                lastSelectionUndo = nil
                clearUndoBuffer()
                setUndoBuffer(text: targetLine, currentText: out, title: "撤销改写")
                KeyboardVibrator.shared.mediumTap()
                performEdit {
                    for _ in 0..<targetLine.count { self.textDocumentProxy.deleteBackward() }
                    self.textDocumentProxy.insertText(out)
                }
            }
        }
    }

    func deleteWordBeforeCursor() {
        if !rawComposing.isEmpty {
            setUndoBuffer(text: rawComposing, wasComposing: true, title: "恢复拼音")
            clearAllComposing()
            refreshUI()
            return
        }
        guard let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty else { return }
        let chars = Array(before)
        var idx = chars.count - 1
        // 1. 跳过末尾连续空格/制表符（但不跨换行）
        while idx >= 0 && (chars[idx] == " " || chars[idx] == "\t") {
            idx -= 1
        }
        if idx < 0 {
            // 光标前全是空白，一次性删掉这段空白
            let count = chars.count
            setUndoBuffer(text: before, title: "恢复删除", deletedCount: count)
            performEdit {
                for _ in 0..<count { self.textDocumentProxy.deleteBackward() }
            }
            refreshToolbar()
            return
        }
        let anchor = chars[idx]
        if anchor == "\n" {
            // 仅删掉一个换行符
            idx -= 1
        } else if anchor.isASCII && (anchor.isLetter || anchor.isNumber || anchor == "_") {
            // 英文/数字/标识符：整词回删
            while idx >= 0 && chars[idx].isASCII && (chars[idx].isLetter || chars[idx].isNumber || chars[idx] == "_") {
                idx -= 1
            }
        } else if anchor.isPunctuation || anchor.isSymbol {
            // 连续标点符号：删掉同一组标点（最多 4 个）
            var steps = 0
            while idx >= 0 && (chars[idx].isPunctuation || chars[idx].isSymbol) && steps < 4 {
                idx -= 1
                steps += 1
            }
        } else {
            // 中文/其他文字：按短词片段回删（最多 4 字，遇到空白/换行/标点停止）
            var steps = 0
            while idx >= 0 && steps < 4 {
                let c = chars[idx]
                if c.isWhitespace || c == "\n" || c.isPunctuation || c.isSymbol || (c.isASCII && (c.isLetter || c.isNumber)) {
                    break
                }
                idx -= 1
                steps += 1
            }
        }
        let deleteCount = chars.count - 1 - idx
        guard deleteCount > 0 else { return }
        let deleted = String(chars[(chars.count - deleteCount)..<chars.count])
        // 必须在 performEdit 之前记录：deleteBackward 是异步 XPC，此刻正文仍是删除前的状态。
        setUndoBuffer(text: deleted, title: "恢复删除", deletedCount: deleteCount)
        performEdit {
            for _ in 0..<deleteCount { self.textDocumentProxy.deleteBackward() }
        }
        refreshToolbar()
    }

    func refreshCanvas() {
        lettersCanvas.allowsTouchLearning = allowsPersonalLearning
        let (title, accent) = returnKeyAppearance()
        if isUsingT9Layout {
            t9Canvas.configure(
                theme: resolvedTheme,
                settings: settings,
                isComposing: !rawComposing.isEmpty,
                leftSyllables: t9LeftSyllables,
                lockedSyllables: lockedT9Syllables,
                needsGlobeKey: needsInputModeSwitchKey,
                returnTitle: title,
                returnHighlighted: accent
            )
        } else {
            let nextLetters: Set<Character> = (!isEnglishMode && !rawComposing.isEmpty)
                ? (engine?.segmenter.validNextLetters(for: rawComposing, scheme: settings.inputScheme) ?? [])
                : []
            lettersCanvas.configure(
                theme: resolvedTheme,
                settings: settings,
                isEnglishMode: isEnglishMode,
                isComposing: !rawComposing.isEmpty,
                shiftState: shiftState,
                needsGlobeKey: needsInputModeSwitchKey,
                returnTitle: title,
                returnHighlighted: accent,
                validNextLetters: nextLetters
            )
        }
    }

    func updateReturnKeyAppearance() {
        refreshCanvas()
    }

    private func returnKeyAppearance() -> (title: String, highlighted: Bool) {
        if panelSearchTarget != nil && rawComposing.isEmpty {
            return ("完成", true)
        }
        if aiPromptDraft != nil && rawComposing.isEmpty {
            return ("问 AI", true)
        }
        if !isEnglishMode && !rawComposing.isEmpty {
            return ("确认", false)
        }
        if isTranslateMode && !translateSourceBuffer.isEmpty {
            return ("译·上屏", true)
        }
        ensureHostSnapshot()
        switch hostSnapshot.returnKeyType {
        case .send: return ("发送", true)
        case .search: return ("搜索", true)
        case .go: return ("前往", true)
        case .done: return ("完成", true)
        case .next: return ("下一项", true)
        case .join: return ("加入", true)
        case .route: return ("路线", true)
        default: return ("换行", false)
        }
    }
}
