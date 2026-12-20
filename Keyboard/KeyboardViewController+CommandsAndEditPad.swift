import UIKit

extension KeyboardViewController {
    // MARK: - 仓输入法级按键划动动作命令执行

    func executeSwipeCommand(_ cmd: KeyboardSwipeCommand) {
        switch cmd {
        case .firstChar, .lastChar:
            ensureCandidatesFreshBeforeCommit()
            if let top = currentCandidates.first, !top.word.isEmpty {
                let picked = (cmd == .firstChar) ? String(top.word.prefix(1)) : String(top.word.suffix(1))
                KeyboardVibrator.shared.candidateTick()
                lastSelectionUndo = nil
                clearUndoBuffer()
                insertFinalText(picked, checkPairing: false)
                clearAllComposing()
                updateIdleSuggestions()
                refreshUI()
            }
        case .paste:
            let pasted = readClipboardTextForPaste()
            if let pasted, !pasted.isEmpty {
                commitRawIfNeeded()
                lastSelectionUndo = nil
                clearUndoBuffer()
                insertFinalText(pasted, checkPairing: false)
                refreshUI()
            }
        case .undo:
            restoreUndoBuffer()
        case .clear:
            if !rawComposing.isEmpty {
                setUndoBuffer(text: rawComposing, wasComposing: true)
                clearAllComposing()
                refreshUI()
            } else {
                performBackspace(isRepeat: false)
            }
        case .cursorLeft:
            commitRawIfNeeded()
            KeyboardVibrator.shared.spaceTick()
            lastSelectionUndo = nil
            clearUndoBuffer()
            performEdit { self.textDocumentProxy.adjustTextPosition(byCharacterOffset: -1) }
            invalidateHostContextSnapshot()
            refreshToolbar()
        case .cursorRight:
            commitRawIfNeeded()
            KeyboardVibrator.shared.spaceTick()
            lastSelectionUndo = nil
            clearUndoBuffer()
            performEdit { self.textDocumentProxy.adjustTextPosition(byCharacterOffset: 1) }
            invalidateHostContextSnapshot()
            refreshToolbar()
        case .toggleLang:
            commitRawIfNeeded()
            // 滑动切换语言也必须使旧候选学习撤销和输入撤销跨过语言边界失效。
            lastSelectionUndo = nil
            clearUndoBuffer()
            isEnglishMode.toggle()
            shiftState = .lowercase
            refreshUI()
        case .toggleTrad:
            settings.traditionalChineseEnabled.toggle()
            settings.save()
            if !rawComposing.isEmpty {
                recomputeCandidates()
            } else {
                refreshUI()
            }
        case .aiPanel:
            openAIPanel(preferredAction: nil, explicitClipboard: nil)
        case .aiPolish:
            openAIPanel(preferredAction: .polish, explicitClipboard: nil)
        case .aiThreeVariants:
            commitRawIfNeeded()
            let hostBefore = textDocumentProxy.documentContextBeforeInput ?? ""
            let clean = hostBefore.trimmingCharacters(in: .whitespacesAndNewlines)
            let clipped = clean.count > cachedAIContextCharLimit ? String(clean.suffix(cachedAIContextCharLimit)) : clean
            switchToPanel(.ai)
            aiPanel.runThreeVariantsDirect(
                sourceText: clipped,
                replaceCount: clipped.count,
                theme: resolvedTheme,
                hasFullAccess: hasFullAccess
            )
        case .lintFix:
            commitRawIfNeeded()
            let hostBefore = textDocumentProxy.documentContextBeforeInput ?? ""
            let tail = String(hostBefore.suffix(min(300, max(120, cachedAIContextCharLimit))))
            let targetLine = tail.components(separatedBy: .newlines).last ?? tail
            guard !targetLine.isEmpty else { return }
            let fixed = OfflineTextLinter.autoFix(targetLine)
            if fixed != targetLine && !fixed.isEmpty {
                lastSelectionUndo = nil
                setUndoBuffer(text: targetLine, currentText: fixed, title: "撤销排版")
                KeyboardVibrator.shared.mediumTap()
                performEdit {
                    for _ in 0..<targetLine.count {
                        self.textDocumentProxy.deleteBackward()
                    }
                    self.textDocumentProxy.insertText(fixed)
                }
                invalidateHostContextSnapshot()
                refreshUI()
            }
        case .translate:
            toggleTranslateMode()
        case .insertDate:
            commitRawIfNeeded()
            let dates = DateTimeHelper.candidates(forNormalizedPinyin: "riqi")
            let chosen = dates.count > 1 ? dates[1] : (dates.first ?? "")
            if !chosen.isEmpty {
                lastSelectionUndo = nil
                clearUndoBuffer()
                insertFinalText(chosen, checkPairing: false)
                refreshUI()
            }
        case .insertTime:
            commitRawIfNeeded()
            if let t = DateTimeHelper.candidates(forNormalizedPinyin: "shijian").first {
                lastSelectionUndo = nil
                clearUndoBuffer()
                insertFinalText(t, checkPairing: false)
                refreshUI()
            }
        case .newline:
            commitRawIfNeeded()
            lastSelectionUndo = nil
            clearUndoBuffer()
            insertFinalText("\n", checkPairing: false)
            refreshUI()
        case .toggleIncognito:
            settings.incognitoModeEnabled.toggle()
            settings.save()
            if settings.incognitoModeEnabled {
                pasteMonitor.dismissCurrent()
                // 立即执行统一隐私清理，避免旧撤销和会话缓冲在无痕 UI 刷新后短暂可见。
                syncInputPrivacyStateIfNeeded()
            }
            KeyboardVibrator.shared.mediumTap()
            refreshUI()
        }
    }

    // MARK: - 独立文本编辑面板

    func handleEditPadAction(_ action: TextEditingPadView.EditAction) {
        feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
        switch action {
        case .moveLeft:
            lastSelectionUndo = nil
            clearUndoBuffer()
            performEdit { self.textDocumentProxy.adjustTextPosition(byCharacterOffset: -1) }
        case .moveRight:
            lastSelectionUndo = nil
            clearUndoBuffer()
            performEdit { self.textDocumentProxy.adjustTextPosition(byCharacterOffset: 1) }
        case .moveUp:
            lastSelectionUndo = nil
            clearUndoBuffer()
            performEdit { self.textDocumentProxy.adjustTextPosition(byCharacterOffset: -16) }
        case .moveDown:
            lastSelectionUndo = nil
            clearUndoBuffer()
            performEdit { self.textDocumentProxy.adjustTextPosition(byCharacterOffset: 16) }
        case .lineStart:
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let rev = before.reversed()
            let dist = rev.firstIndex(of: "\n").map { rev.distance(from: rev.startIndex, to: $0) } ?? before.count
            if dist > 0 {
                lastSelectionUndo = nil
                clearUndoBuffer()
                performEdit { self.textDocumentProxy.adjustTextPosition(byCharacterOffset: -dist) }
            }
        case .lineEnd:
            let after = textDocumentProxy.documentContextAfterInput ?? ""
            let dist = after.firstIndex(of: "\n").map { after.distance(from: after.startIndex, to: $0) } ?? after.count
            if dist > 0 {
                lastSelectionUndo = nil
                clearUndoBuffer()
                performEdit { self.textDocumentProxy.adjustTextPosition(byCharacterOffset: dist) }
            }
        case .copy, .cut:
            if let sel = textDocumentProxy.selectedText, !sel.isEmpty {
                var changeCount: Int?
                let isCut: Bool
                if case .cut = action {
                    isCut = true
                } else {
                    isCut = false
                }
                let decision = ClipboardWriteCoordinator.perform(
                    isCut: isCut,
                    context: PrivacyContext(
                        isFullAccess: hasFullAccess,
                        isIncognito: settings.incognitoModeEnabled,
                        isSecureField: isSecureField
                    ),
                    writeClipboard: {
                        UIPasteboard.general.string = sel
                        changeCount = UIPasteboard.general.changeCount
                    },
                    recordHistory: {
                        _ = ClipboardStore.record(sel, changeCount: changeCount)
                    },
                    deleteSelection: {
                        self.lastSelectionUndo = nil
                        // 删除选区不会从 documentContextBeforeInput 末尾移除字符，deletedCount 必须为 0
                        self.setUndoBuffer(text: sel, title: "恢复剪切内容", deletedCount: 0)
                        self.performEdit { self.textDocumentProxy.deleteBackward() }
                    }
                )
                if case .denied(let reason) = decision {
                    toolbarView.showTransientNotice(PrivacyGate.message(for: reason))
                }
            }
        case .paste:
            let safePaste = readClipboardTextForPaste()
            if let txt = safePaste, !txt.isEmpty {
                insertDirectlyIntoHost(txt)
            }
        case .selectAll:
            lastSelectionUndo = nil
            clearUndoBuffer()
            let selector = NSSelectorFromString("selectAll:")
            var handled = false
            if let proxy = textDocumentProxy as? NSObject, proxy.responds(to: selector) {
                _ = proxy.perform(selector, with: nil)
                handled = true
            }
            if handled {
                refreshHostContextSnapshot(includeSelection: true)
                refreshToolbar()
            } else {
                toolbarView.showTransientNotice("当前输入框不支持全选")
            }
        case .deleteBackward:
            performBackspace(isRepeat: false)
        case .undo:
            restoreUndoBuffer()
            refreshToolbar()
        case .deleteWordBefore:
            deleteWordBeforeCursor()
        case .offlineLintFix:
            transformSelectedOrLastLine { OfflineTextLinter.autoFix($0) }
            refreshToolbar()
        case .privacyRedact:
            let customTerms = AIConfig.load().privacyCustomTerms
            transformSelectedOrLastLine { AIPrivacyShield.sanitize($0, customTerms: customTerms).sanitizedText }
            refreshToolbar()
        case .toggleTraditional:
            let variant = settings.traditionalVariant
            transformSelectedOrLastLine { text in
                let trad = ChineseScriptConverter.toTraditional(text, variant: variant)
                if trad != text { return trad }
                let simp = ChineseScriptConverter.toSimplified(text, normalizeRegionalTerms: true)
                return simp != text ? simp : trad
            }
            refreshToolbar()
        case .formatPanguSpace:
            transformSelectedOrLastLine { TextFormatterToolbox.addPanguSpaces($0) }
            refreshToolbar()
        case .formatCollapseLines:
            if let sel = textDocumentProxy.selectedText, !sel.isEmpty {
                let formatted = TextFormatterToolbox.collapseBlankLines(sel)
                if formatted != sel {
                    lastSelectionUndo = nil
                    clearUndoBuffer()
                    setUndoBuffer(text: sel, currentText: formatted, title: "撤销合并空行")
                    performEdit {
                        self.textDocumentProxy.deleteBackward()
                        self.textDocumentProxy.insertText(formatted)
                    }
                }
            } else if let clip = readClipboardTextForPaste(), !clip.isEmpty {
                insertDirectlyIntoHost(TextFormatterToolbox.collapseBlankLines(clip))
            }
        }
        invalidateHostContextSnapshot()
    }
}
