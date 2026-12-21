import UIKit

extension KeyboardViewController {
    // MARK: - 26键事件处理

    func handleCanvasEvent(_ event: KeyboardCanvasView.Event) {
        switch event {
        case .character(let ch):
            feedback.triggerKeyFeedback(tone: .letter, settings: settings, hasFullAccess: hasFullAccess)
            handleCharacterInput(ch)

        case .literalSymbol(let symbol):
            feedback.triggerKeyFeedback(tone: .letter, settings: settings, hasFullAccess: hasFullAccess)
            handleCharacterInput(symbol, literal: true)

        case .segmentSeparator:
            markUserKeystroke()
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            if !rawComposing.isEmpty && rawComposing.last != "'" {
                rawComposing.append("'")
                recomputeCandidates()
            }

        case .shiftTap:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            if !isEnglishMode {
                isEnglishMode = true
                shiftState = .shifted
                lastSelectionUndo = nil
                clearUndoBuffer()
                clearAllComposing()
                refreshUI()
            } else {
                shiftState = (shiftState == .lowercase) ? .shifted : .lowercase
                refreshCanvas()
            }

        case .shiftDoubleTap:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            isEnglishMode = true
            shiftState = (shiftState == .capsLocked) ? .lowercase : .capsLocked
            lastSelectionUndo = nil
            clearUndoBuffer()
            clearAllComposing()
            refreshUI()

        case .backspaceTap:
            feedback.triggerKeyFeedback(tone: .delete, settings: settings, hasFullAccess: hasFullAccess)
            performBackspace(isRepeat: false)

        case .backspaceRepeat:
            feedback.triggerKeyFeedback(tone: .delete, settings: settings, hasFullAccess: hasFullAccess)
            performBackspace(isRepeat: true)

        case .backspaceSwipeClear:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            performSwipeDelete()

        case .spaceTap:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            handleSpaceTap()

        case .cursorMove(let steps):
            feedback.triggerCursorTick(settings: settings)
            feedback.triggerCursorSound(settings: settings)
            if steps != 0 && aiPromptDraft == nil {
                lastSelectionUndo = nil
                clearUndoBuffer()
                performEdit {
                    self.textDocumentProxy.adjustTextPosition(byCharacterOffset: steps)
                }
                invalidateHostContextSnapshot()
                syncSmartQuoteStateFromHost()
                if !rawComposing.isEmpty {
                    recomputeCandidates()
                }
            }

        case .switchToNumberPad:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            commitRawIfNeeded()
            // 数字面板的回退直接走共用删除路径，不能让刚上屏的滑行撤销状态跨面板继续生效。
            lastSelectionUndo = nil
            clearUndoBuffer()
            switchToPanel(.numbers)

        case .nextKeyboard:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            advanceToNextInputMode()

        case .toggleLanguage:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            toggleChineseEnglish()

        case .returnKeyTap:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            handleReturnTap()

        case .sideRailToggleFull:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            settings.handedness = .full
            settings.save()
            refreshCanvas()

        case .sideRailSwapHand:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            settings.handedness = (settings.handedness == .left) ? .right : .left
            settings.save()
            refreshCanvas()

        case .sideRailClipboard:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            switchToPanel(.clipboard)

        case .sideRailAI:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            openAIPanel(preferredAction: nil, explicitClipboard: nil)

        case .glideCompleted(let touchPoints, let keyCenters, let keyPitch):
            feedback.triggerKeyFeedback(tone: .letter, settings: settings, hasFullAccess: hasFullAccess)
            feedback.triggerCursorSound(settings: settings)
            handleGlideInput(touchPoints: touchPoints, keyCenters: keyCenters, keyPitch: keyPitch)
        }
    }

    private func handleGlideInput(
        touchPoints: [CGPoint],
        keyCenters: [Character: CGPoint],
        keyPitch: CGFloat
    ) {
        markUserKeystroke()
        syncInputPrivacyStateIfNeeded()
        lastSpaceTapTime = 0
        guard let engine else { return }
        clearUndoBuffer()

        // 若上一段滑行或拼音尚未上屏，先自动上屏首候选，实现连续滑行成句
        if !isEnglishMode && !rawComposing.isEmpty {
            ensureCandidatesFreshBeforeCommit()
            if let top = currentCandidates.first {
                commitCandidate(top)
            } else {
                commitRawIfNeeded()
            }
        }

        let glideCands = GlideTypingDecoder.decodeTouchPath(
            touchPoints: touchPoints,
            keyCenters: keyCenters,
            keyPitch: keyPitch,
            engine: engine,
            isEnglish: isEnglishMode,
            limit: 12
        )
        guard let best = glideCands.first else { return }

        if isEnglishMode {
            let prevWord = lastCommittedWord
            recordTypingStatsIfAllowed { TypingStatsStore.shared.recordGlideWord(context: $0) }
            let actual = insertFinalText(best.word + " ", checkPairing: false)
            englishComposing = ""
            currentCandidates = Array(glideCands.dropFirst())
            if KeyboardInputPrivacyPolicy.allowsSelectionUndoCreation(isPrivateInputContext: isPrivateInputContext) {
                lastSelectionUndo = SelectionUndoRecord(
                    committedText: actual,
                    rawComposing: "",
                    prevLastCommittedWord: prevWord,
                    inTranslateBuffer: isTranslateMode,
                    learnRecord: nil,
                    extraLearnRecord: nil
                )
            } else {
                lastSelectionUndo = nil
            }
            refreshUI()
        } else {
            let pyFlat = best.py.replacingOccurrences(of: "'", with: "")
            rawComposing = pyFlat.isEmpty ? best.word : pyFlat
            isLastInputFromGlide = true
            recomputeCandidates()
            // 确保几何得分最高的滑行候选词排在第 1 位
            var reordered: [PinyinCandidate] = []
            var seen = Set<String>()
            for gc in glideCands {
                let word = settings.traditionalChineseEnabled ? ChineseScriptConverter.toTraditional(gc.word, variant: settings.traditionalVariant) : gc.word
                let cand = PinyinCandidate(
                    word: word,
                    py: gc.py,
                    lp: gc.lp,
                    consumed: rawComposing.count,
                    isExact: true,
                    source: .dictionary
                )
                if seen.insert(cand.word).inserted {
                    reordered.append(cand)
                }
            }
            for c in (candidateComputeTask == nil ? currentCandidates : []) where seen.insert(c.word).inserted {
                reordered.append(c)
            }
            candidatePriorityState.replace(with: reordered, generation: candidateGeneration)
            currentCandidates = reordered
            if isCandidatesExpanded {
                mountSubpanelIfNeeded(expandedCandidates)
                expandedCandidates.update(candidates: reordered)
            }
            refreshUI()
        }
    }

    // MARK: - T9 九宫格事件处理

    func handleT9Event(_ event: T9KeyboardCanvasView.Event) {
        switch event {
        case .digit(let d):
            markUserKeystroke()
            lastSpaceTapTime = 0
            feedback.triggerKeyFeedback(tone: .letter, settings: settings, hasFullAccess: hasFullAccess)
            clearUndoBuffer()
            rawComposing.append(d)
            recomputeCandidates()

        case .segmentSeparator:
            markUserKeystroke()
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            if !rawComposing.isEmpty && rawComposing.last != "'" {
                rawComposing.append("'")
                recomputeCandidates()
            }

        case .selectSyllable(let syl):
            markUserKeystroke()
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            lockedT9Syllables.append(syl)
            recomputeCandidates()

        case .insertSymbol(let sym):
            markUserKeystroke()
            lastSpaceTapTime = 0
            feedback.triggerKeyFeedback(tone: .letter, settings: settings, hasFullAccess: hasFullAccess)
            if !rawComposing.isEmpty {
                ensureCandidatesFreshBeforeCommit()
                if let top = currentCandidates.first {
                    commitCandidate(top)
                } else {
                    commitRawIfNeeded()
                }
            }
            lastSelectionUndo = nil
            clearUndoBuffer()
            let converted = SmartPunctuation.convert(
                sym,
                style: settings.punctuationStyle,
                beforeCursor: activeContextBeforeCursor,
                smartQuotePairing: settings.smartQuotePairing,
                isEnglishMode: isEnglishMode,
                field: punctuationField,
                openDoubleQuote: &openDoubleQuote,
                openSingleQuote: &openSingleQuote
            )
            insertFinalText(converted, checkPairing: true)

        case .backspaceTap:
            feedback.triggerKeyFeedback(tone: .delete, settings: settings, hasFullAccess: hasFullAccess)
            performBackspace(isRepeat: false)

        case .backspaceRepeat:
            feedback.triggerKeyFeedback(tone: .delete, settings: settings, hasFullAccess: hasFullAccess)
            performBackspace(isRepeat: true)

        case .backspaceSwipeClear:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            performSwipeDelete()

        case .clearComposing:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            clearAllComposing()
            refreshUI()

        case .spaceTap:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            handleSpaceTap()

        case .cursorMove(let steps):
            feedback.triggerCursorTick(settings: settings)
            feedback.triggerCursorSound(settings: settings)
            if steps != 0 && aiPromptDraft == nil {
                lastSelectionUndo = nil
                clearUndoBuffer()
                performEdit {
                    self.textDocumentProxy.adjustTextPosition(byCharacterOffset: steps)
                }
                invalidateHostContextSnapshot()
                syncSmartQuoteStateFromHost()
                if !rawComposing.isEmpty {
                    recomputeCandidates()
                }
            }

        case .switchToNumberPad:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            commitRawIfNeeded()
            // 数字面板的回退直接走共用删除路径，不能让刚上屏的滑行撤销状态跨面板继续生效。
            lastSelectionUndo = nil
            clearUndoBuffer()
            switchToPanel(.numbers)

        case .nextKeyboard:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            advanceToNextInputMode()

        case .toggleLanguage:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            toggleChineseEnglish()

        case .returnKeyTap:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            handleReturnTap()

        case .sideRailToggleFull:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            settings.handedness = .full
            settings.save()
            refreshCanvas()

        case .sideRailSwapHand:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            settings.handedness = (settings.handedness == .left) ? .right : .left
            settings.save()
            refreshCanvas()

        case .sideRailClipboard:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            switchToPanel(.clipboard)

        case .sideRailAI:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            openAIPanel(preferredAction: nil, explicitClipboard: nil)
        }
    }

    private func toggleChineseEnglish() {
        commitRawIfNeeded()
        // 切换中英文后，候选学习撤销和旧输入撤销都不能跨语言边界继续生效。
        lastSelectionUndo = nil
        clearUndoBuffer()
        englishComposing = ""
        isEnglishMode.toggle()
        shiftState = .lowercase
        if isEnglishMode {
            autoCapitalizeIfNeeded()
        }
        updatePreferredHeight()
        refreshUI()
    }

    func handleNumberPadEvent(_ event: NumberPadView.Event) {
        switch event {
        case .insertText(let str):
            markUserKeystroke()
            lastSpaceTapTime = 0
            lastSelectionUndo = nil
            clearUndoBuffer()
            feedback.triggerKeyFeedback(tone: .letter, settings: settings, hasFullAccess: hasFullAccess)
            // Number/symbol panel keys are explicit choices, including the decimal point.
            insertFinalText(str, checkPairing: true)
            updateIdleSuggestions()
        case .backspace:
            markUserKeystroke()
            feedback.triggerKeyFeedback(tone: .delete, settings: settings, hasFullAccess: hasFullAccess)
            performBackspace(isRepeat: false)
            updateIdleSuggestions()
        case .space:
            markUserKeystroke()
            lastSelectionUndo = nil
            clearUndoBuffer()
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            insertFinalText(" ", checkPairing: false)
        case .returnKey:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            handleReturnTap()
        case .backToLetters:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            switchToPanel(.letters)
        case .openSymbols:
            feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
            switchToPanel(.emoji)
        }
    }

    func handleToolbarAction(_ action: TopToolbarView.Action) {
        feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
        switch action {
        case .toggleAI:
            if activePanel == .ai {
                aiPromptDraft = nil
                switchToPanel(.letters)
            } else if panelSearchTarget != nil {
                // 搜索进行中点 AI 按钮：放弃搜索并打开 AI 面板，避免把搜索关键词误当 AI 提问。
                discardPanelSearchState(clearPanelQueries: true)
                clearAllComposing()
                openAIPanel(preferredAction: nil, explicitClipboard: nil)
            } else if let draft = aiPromptDraft {
                commitRawIfNeeded()
                let draftContainsClipboard = aiPromptDraftContainsClipboard
                aiPromptDraft = nil
                switchToPanel(.ai)
                aiPanel.prepare(
                    theme: resolvedTheme,
                    hasFullAccess: hasFullAccess,
                    beforeCursor: textDocumentProxy.documentContextBeforeInput ?? "",
                    clipboardText: nil,
                    preferredAction: nil,
                    preservedDraft: draft,
                    preservedDraftContainsClipboard: draftContainsClipboard
                )
            } else {
                openAIPanel(preferredAction: nil, explicitClipboard: nil)
            }
        case .toggleTranslateMode:
            toggleTranslateMode()
        case .openScreenshotAI:
            handleOpenScreenshotAI()
        case .analyzeDetectedScreenshot:
            if let pending = pendingDetectedScreenshot {
                pendingDetectedScreenshot = nil
                switchToPanel(.screenshot, autoPrepareScreenshot: false)
                screenshotPanel.presentDetectedScreenshot(
                    image: pending.image,
                    jpegData: pending.jpegData,
                    sourceLabel: pending.sourceLabel,
                    assetID: pending.assetID,
                    fromPasteboard: pending.fromPasteboard,
                    theme: resolvedTheme,
                    settings: settings,
                    hasFullAccess: hasFullAccess,
                    autoStart: true
                )
            } else {
                handleOpenScreenshotAI()
            }
        case .dismissDetectedScreenshot:
            pendingDetectedScreenshot = nil
            refreshToolbar()
        case .openVoiceTranslator:
            handleOpenInKeyboardVoicePanel()
        case .cycleTranslateTarget:
            cycleTranslateTargetLanguage()
        case .toggleTranslateTone:
            settings.translateFormalTone.toggle()
            settings.save()
            translateErrorText = nil
            if !translateSourceBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                triggerTranslation(immediately: true)
            } else {
                refreshToolbar()
            }
        case .commitTranslatedText:
            commitTranslatedOutput()
        case .commitTranslateSource:
            commitTranslateSourceOutput()
        case .toggleEmoji:
            commitRawIfNeeded()
            switchToPanel(activePanel == .emoji ? .letters : .emoji)
        case .toggleClipboard:
            switchToPanel(activePanel == .clipboard ? .letters : .clipboard)
        case .toggleEditPad:
            switchToPanel(activePanel == .editPad ? .letters : .editPad)
        case .toggleQuickSettings:
            switchToPanel(activePanel == .quickSettings ? .letters : .quickSettings)
        case .toggleLayoutQuick:
            // 切换输入布局会丢弃当前组合态；同时使旧宿主撤销状态失效，避免随后退格消费上一个候选撤销。
            lastSelectionUndo = nil
            clearUndoBuffer()
            clearAllComposing()
            if settings.layoutMode == .qwerty26 {
                settings.layoutMode = .t9Nine
                if settings.inputScheme.isWubi {
                    settings.inputScheme = .quanpin
                }
            } else {
                settings.layoutMode = .qwerty26
            }
            settings.save()
            updatePreferredHeight()
            refreshUI()
        case .undoDelete:
            restoreUndoBuffer()
        case .insertOTP(let code):
            commitRawIfNeeded()
            lastSelectionUndo = nil
            clearUndoBuffer()
            insertFinalText(code, checkPairing: false, recordTypingStats: false)
            pasteMonitor.dismissCurrent()
            refreshToolbar()
        case .pasteCaptured(let text):
            commitRawIfNeeded()
            lastSelectionUndo = nil
            clearUndoBuffer()
            insertFinalText(text, checkPairing: false, recordTypingStats: false)
            pasteMonitor.dismissCurrent()
            refreshToolbar()
        case .previewClipboardFallback:
            guard hasFullAccess else {
                toolbarView.showTransientNotice("请在系统设置开启「允许完全访问」以查看剪贴板")
                return
            }
            if ConcealedPasteboard.isConcealed() {
                pasteMonitor.dismissCurrent()
                refreshToolbar()
                toolbarView.showTransientNotice("🔒 保险箱受保护内容，已跳过预览")
                return
            }
            if let text = UIPasteboard.general.string {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix(SideloadConfigBridge.tokenPrefix) {
                    switchToPanel(.quickSettings)
                    importBridgeTokenAsync(trimmed, pasteboardChangeCount: UIPasteboard.general.changeCount)
                    return
                }
                if trimmed.isEmpty {
                    pasteMonitor.dismissCurrent()
                    refreshToolbar()
                    return
                }
                if pasteMonitor.revealPreview(text, settings: settings) != nil {
                    refreshToolbar()
                } else {
                    refreshToolbar()
                    toolbarView.showTransientNotice("🛡️ 含敏感证件/银行卡/密码，已拦截预览")
                }
            } else {
                toolbarView.showTransientNotice("未获粘贴授权 · 可在设置→灵犀→从其他App粘贴设为允许")
            }
        case .directPasteFallback:
            guard hasFullAccess else {
                toolbarView.showTransientNotice("请在系统设置开启「允许完全访问」")
                return
            }
            if ConcealedPasteboard.isConcealed() {
                pasteMonitor.dismissCurrent()
                refreshToolbar()
                toolbarView.showTransientNotice("🔒 保险箱受保护内容，请用系统长按粘贴")
                return
            }
            if let text = UIPasteboard.general.string, !text.isEmpty {
                handleCapturedPasteFromToolbar(text)
            } else {
                toolbarView.showTransientNotice("未获粘贴授权 · 请在系统弹窗点「允许粘贴」")
            }
        case .askAIForClipboard(let text):
            openAIPanel(preferredAction: .replyClipboard, explicitClipboard: text)
        case .clipboardIntentAI(let intent, let text):
            pasteMonitor.dismissCurrent()
            if let customInst = intent.customInstruction {
                switchToPanel(.ai)
                aiPanel.runDirectInstruction(
                    title: intent.badge,
                    instruction: customInst,
                    sourceText: text,
                    replaceCount: 0,
                    theme: resolvedTheme,
                    hasFullAccess: hasFullAccess
                )
            } else {
                openAIPanel(preferredAction: intent.action, explicitClipboard: text)
            }
        case .selectionQuickAI(let title, let instruction):
            let sel = (textDocumentProxy.selectedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sel.isEmpty else { return }
            switchToPanel(.ai)
            aiPanel.runDirectInstruction(
                title: title,
                instruction: instruction,
                sourceText: sel,
                replaceCount: 1,
                theme: resolvedTheme,
                hasFullAccess: hasFullAccess
            )
        case .selectionLocalTransform(let transform):
            let sel = textDocumentProxy.selectedText ?? ""
            guard !sel.isEmpty else { return }
            let transformed = transform.apply(to: sel)
            guard transformed != sel else { return }
            // 选区被整体替换：insertText 会覆盖选中内容，撤销时需把 transformed 换回原文。
            lastSelectionUndo = nil
            clearUndoBuffer()
            setUndoBuffer(text: sel, currentText: transformed, title: transform.undoTitle)
            KeyboardVibrator.shared.mediumTap()
            performEdit {
                self.textDocumentProxy.insertText(transformed)
            }
            invalidateHostContextSnapshot()
            refreshUI()
        case .executeInlineAICommand(let match):
            if let offline = match.offlineMacro {
                commitRawIfNeeded()
                let originalFull = String((textDocumentProxy.documentContextBeforeInput ?? "").suffix(match.fullMatchCount))
                let transformed: String
                switch offline {
                case .lintFix:
                    transformed = OfflineTextLinter.autoFix(match.command)
                case .privacyMask:
                    let aiCfg = AIConfig.load()
                    transformed = AIPrivacyShield.sanitize(
                        match.command,
                        customTerms: aiCfg.privacyCustomTerms,
                        style: aiCfg.privacyMaskingStyle
                    ).sanitizedText
                case .toggleTraditional:
                    let trad = ChineseScriptConverter.toTraditional(match.command, variant: settings.traditionalVariant)
                    transformed = (trad != match.command)
                        ? trad
                        : ChineseScriptConverter.toSimplified(match.command, normalizeRegionalTerms: true)
                case .cleanURL:
                    let res = LinkPrivacyCleaner.clean(match.command)
                    transformed = res.extractedCleanURL ?? res.cleanedText
                case .platformSafe:
                    transformed = OfflineTextLinter.autoReplacePlatformRisks(match.command)
                case .stealthNote:
                    // 跨全系统「暗道闪念」：0ms 存入本地 Obsidian 收件箱并清空宿主框内草稿，绝不误发到聊天框！
                    if AmbientContextRecallEngine.captureStealthNote(
                        match.command,
                        isIncognito: settings.incognitoModeEnabled,
                        isSecureField: isSecureField
                    ) != nil {
                        // 闪念收件箱动作会清空宿主正文，先隔离此前候选/插入撤销状态。
                        lastSelectionUndo = nil
                        clearUndoBuffer()
                        setUndoBuffer(
                            text: originalFull.isEmpty ? match.command : originalFull,
                            title: "恢复已清空内容",
                            deletedCount: match.fullMatchCount
                        )
                        KeyboardVibrator.shared.mediumTap()
                        performEdit {
                            for _ in 0..<match.fullMatchCount {
                                self.textDocumentProxy.deleteBackward()
                            }
                        }
                        invalidateHostContextSnapshot()
                        refreshUI()
                        toolbarView.showTransientNotice("📝 已存入 Obsidian 收件箱 · 宿主框已清空")
                    } else if settings.incognitoModeEnabled {
                        toolbarView.showTransientNotice("🕶 无痕模式下已暂停写入本地闪念")
                    } else if isSecureField {
                        toolbarView.showTransientNotice("🔒 密码框中已禁用暗道闪念")
                    } else {
                        toolbarView.showTransientNotice("🛡️ 含敏感信息或内容为空，未写入闪念")
                    }
                    return
                }
                if !transformed.isEmpty {
                    // 离线宏会替换宿主正文，不能让前一步提交产生的候选/插入撤销越过这个编辑边界。
                    lastSelectionUndo = nil
                    clearUndoBuffer()
                    setUndoBuffer(
                        text: originalFull.isEmpty ? match.command : originalFull,
                        currentText: transformed,
                        title: "撤销转换"
                    )
                    KeyboardVibrator.shared.mediumTap()
                    performEdit {
                        for _ in 0..<match.fullMatchCount {
                            self.textDocumentProxy.deleteBackward()
                        }
                        self.textDocumentProxy.insertText(transformed)
                    }
                    invalidateHostContextSnapshot()
                    refreshUI()
                }
                return
            }
            switchToPanel(.ai)
            if match.isThreeVariants {
                aiPanel.runThreeVariantsDirect(
                    sourceText: match.command,
                    replaceCount: match.fullMatchCount,
                    theme: resolvedTheme,
                    hasFullAccess: hasFullAccess
                )
            } else {
                let defaultInst = "请严格按用户的直接指令完成写作或回答，只直接输出可直接发送的结果正文，不要多余解释与引号。"
                aiPanel.runDirectInstruction(
                    title: match.actionTitle,
                    instruction: match.systemInstruction ?? defaultInst,
                    sourceText: match.command,
                    replaceCount: match.fullMatchCount,
                    theme: resolvedTheme,
                    hasFullAccess: hasFullAccess,
                    preferFast: match.preferFast,
                    preferDeep: match.preferDeep,
                    routeOverride: match.route,
                    featureTag: match.featureTag
                )
            }
        case .tapComposingSyllable(let idx):
            enterRetroactiveSyllableEdit(at: idx)
        case .askAIForWord(let word):
            guard !isPrivateInputContext else { return }
            switchToPanel(.ai)
            aiPanel.runDirectInstruction(
                title: "换更高级说法",
                instruction: "请给「\(word)」提供3个更得体、高级或生动的中文替换说法或完整例句，简洁直接。",
                sourceText: word,
                replaceCount: 0,
                theme: resolvedTheme,
                hasFullAccess: hasFullAccess
            )
        case .saveWordAsPhrase(let word):
            guard !isPrivateInputContext else { return }
            QuickPhraseStore.add(title: String(word.prefix(6)), content: word, category: "常用")
            refreshToolbar()
        case .dismissClipboardBanner:
            pasteMonitor.dismissCurrent()
            refreshToolbar()
        case .forgetWord(let word, let py):
            guard !isPrivateInputContext else { return }
            engine?.userLexicon.forget(word: word, py: py.isEmpty ? nil : py)
            learningQueue.async { AICognitiveMemoryDB.shared.forgetVocab(word: word) }
            invalidateEngineAndCandidateCaches()
            recomputeCandidates()
        case .pinWord(let word, let py):
            guard !isPrivateInputContext else { return }
            if !py.isEmpty {
                if allowsPersonalLearning {
                    engine?.userLexicon.learn(word: word, py: py, isSecureField: isSecureField)
                }
                engine?.userLexicon.togglePin(word: word, py: py)
                invalidateEngineAndCandidateCaches()
                recomputeCandidates()
            }
        case .pickFirstChar(let ch), .pickLastChar(let ch):
            commitPickedSingleCharacter(ch)
        case .sendAIPrompt:
            if panelSearchTarget != nil {
                commitRawIfNeeded()
                finishPanelSearch()
                return
            }
            commitRawIfNeeded()
            let question = (aiPromptDraft ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let containsClipboardText = aiPromptDraftContainsClipboard
            aiPromptDraft = nil
            guard !question.isEmpty else {
                switchToPanel(.ai)
                return
            }
            switchToPanel(.ai)
            aiPanel.runCustomQuestion(
                question,
                theme: resolvedTheme,
                hasFullAccess: hasFullAccess,
                beforeCursor: textDocumentProxy.documentContextBeforeInput ?? "",
                containsClipboardText: containsClipboardText
            )
        case .cancelAIPrompt:
            if panelSearchTarget != nil {
                finishPanelSearch()
                return
            }
            aiPromptDraft = nil
            clearAllComposing()
            switchToPanel(.ai)
        case .exitIncognito:
            settings.incognitoModeEnabled = false
            settings.save()
            KeyboardVibrator.shared.mediumTap()
            refreshUI()
        case .coolDownImpulse(let draft):
            commitRawIfNeeded()
            if hasFullAccess && AIConfig.load().isConfigured {
                switchToPanel(.ai)
                aiPanel.runDirectInstruction(
                    title: "🧊 保底线降火",
                    instruction: CommunicationGuardEngine.coolingSystemPrompt,
                    sourceText: draft,
                    replaceCount: draft.count,
                    theme: resolvedTheme,
                    hasFullAccess: hasFullAccess
                )
            } else {
                let report = CommunicationGuardEngine.analyzeEmotion(draft)
                if let calm = report.quickCalmSuggestions.first {
                    lastSelectionUndo = nil
                    clearUndoBuffer()
                    setUndoBuffer(text: draft, currentText: calm, title: "撤销降火")
                    performEdit {
                        for _ in 0..<draft.count {
                            self.textDocumentProxy.deleteBackward()
                        }
                    }
                    invalidateHostContextSnapshot()
                    insertFinalText(calm, checkPairing: false)
                    KeyboardVibrator.shared.mediumTap()
                    refreshUI()
                } else {
                    openAIPanel(preferredAction: .polish, explicitClipboard: nil)
                }
            }
        case .dismissSuggestions:
            isCandidatesExpanded = false
            currentCandidates = []
            lastCommittedWord = nil
            refreshUI()
        case .dismissKeyboard:
            dismissKeyboard()
        }
    }
}
