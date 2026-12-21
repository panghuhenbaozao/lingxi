import UIKit

extension KeyboardViewController {
    func wireClipboardPanel(_ panel: ClipboardPanelView) {
        panel.privacyContextProvider = { [weak self] in
            self?.clipboardPrivacyContext ?? PrivacyContext(isSecureField: true)
        }
        panel.onInsertText = { [weak self] text in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .letter, settings: self.settings, hasFullAccess: self.hasFullAccess)
            let rendered = DynamicTemplateEngine.render(
                text,
                clipboard: PrivacyGate.allows(.readClipboardHistory, in: self.clipboardPrivacyContext)
                    ? ClipboardStore.items().first?.text : nil,
                selectedText: self.textDocumentProxy.selectedText
            )
            self.commitRawIfNeeded()
            self.lastSelectionUndo = nil
            self.clearUndoBuffer()
            self.insertFinalText(rendered, checkPairing: false, recordTypingStats: false)
        }
        panel.onSendToAI = { [weak self] text in
            guard let self, PrivacyGate.enforce(.readClipboardHistory, in: self.clipboardPrivacyContext) else { return }
            self.openAIPanel(preferredAction: .replyClipboard, explicitClipboard: text)
        }
        panel.onStylishFontChanged = { [weak self] style in
            guard let self else { return }
            self.settings.stylishFontID = style.rawValue
            self.settings.save()
        }
        panel.onClose = { [weak self] in
            self?.switchToPanel(.letters)
        }
        panel.onRequestSearch = { [weak self] initialQuery in
            self?.beginPanelSearch(.clipboard, initialQuery: initialQuery)
        }
    }

    func wireAIPanel(_ panel: AIAssistantPanelView) {
        panel.clipboardPrivacyContextProvider = { [weak self] in
            self?.clipboardPrivacyContext ?? PrivacyContext(isSecureField: true)
        }
        panel.onReadClipboardText = { [weak self] in
            self?.readClipboardTextForPaste()
        }
        panel.onInsertText = { [weak self, weak panel] text in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .modifier, settings: self.settings, hasFullAccess: self.hasFullAccess)
            let featureTag = panel?.lastCompletedFeatureTag ?? "ai_insert"
            self.recordAcceptedKeyboardAIInteraction(featureTag: featureTag, text: text, outcome: "accepted_insert")
            self.exitTransientAIAndTranslateModes()
            self.lastAIInsertedText = text
            self.insertDirectlyIntoHost(text)
            self.switchToPanel(.letters)
        }
        panel.onFetchReplacementContext = { [weak self] in
            guard let self else {
                return HostTextReplacementContext(documentID: UUID(), before: nil, selection: nil, after: nil)
            }
            return HostTextReplacementContext(
                documentID: self.textDocumentProxy.documentIdentifier,
                before: self.textDocumentProxy.documentContextBeforeInput,
                selection: self.textDocumentProxy.selectedText,
                after: self.textDocumentProxy.documentContextAfterInput
            )
        }
        panel.onReplaceBeforeCursor = { [weak self, weak panel] deleteCount, replacement in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .modifier, settings: self.settings, hasFullAccess: self.hasFullAccess)
            let featureTag = panel?.lastCompletedFeatureTag ?? "ai_replace"
            self.recordAcceptedKeyboardAIInteraction(featureTag: featureTag, text: replacement, outcome: "accepted_replace")
            self.exitTransientAIAndTranslateModes()
            self.lastAIInsertedText = replacement
            self.commitRawIfNeeded()
            self.lastSelectionUndo = nil
            self.clearUndoBuffer()
            self.performEdit {
                if self.textDocumentProxy.selectedText?.isEmpty != false {
                    for _ in 0..<deleteCount { self.textDocumentProxy.deleteBackward() }
                }
                self.textDocumentProxy.insertText(replacement)
            }
            self.refreshHostContextSnapshot(includeSelection: false)
            TypingStatsStore.shared.recordCommit(text: replacement, context: self.typingStatsContext(typed: false))
            self.switchToPanel(.letters)
        }
        panel.onBeginTypingPrompt = { [weak self, weak panel] existingDraft in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .modifier, settings: self.settings, hasFullAccess: self.hasFullAccess)
            if self.isTranslateMode {
                self.cancelLiveTranslation()
                self.isTranslateMode = false
                self.translateSourceBuffer = ""
                self.translatePreviewText = ""
                self.translateErrorText = nil
            }
            self.clearAllComposing()
            self.aiPromptDraft = existingDraft
            self.aiPromptDraftContainsClipboard = !existingDraft.isEmpty && panel?.inputDraftContainsClipboard == true
            self.switchToPanel(.letters)
        }
        panel.onReadingHeightChanged = { [weak self] _ in
            guard let self else { return }
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.updatePreferredHeight()
                self.view.layoutIfNeeded()
            }
        }
        panel.onOpenFullAccessSettings = { [weak self] done in
            guard let self else { done(false); return }
            if let settingsURL = URL(string: "app-settings:") {
                self.openURLFromExtension(settingsURL) { [weak self] opened in
                    if opened {
                        done(true)
                    } else if let self, let appPermURL = URL(string: "lingxi://permissions") {
                        self.openURLFromExtension(appPermURL, completion: done)
                    } else {
                        done(false)
                    }
                }
            } else {
                done(false)
            }
        }
        panel.onOpenHostAppAI = { [weak self] done in
            guard let self, let url = URL(string: "lingxi://ai-settings") else {
                done(false)
                return
            }
            self.openURLFromExtension(url, completion: done)
        }
        panel.onOpenFlagshipTasks = { [weak self] text in
            guard let self else { return }
            // 本地规则预选意图（用户仍可在任务助手中改选），减少一次点选。
            let intent = AssistantTaskPlanner.suggestIntent(for: text)
            let request = FlagshipLaunch.makeRequest(intent: intent, text: text)
            // 1) 共享容器可用：一次性文件交接，支持长文。
            if AppGroup.isAvailable, let request, FlagshipLaunch.stage(request),
               let url = URL(string: "lingxi://assistant?handoff=1") {
                self.openURLFromExtension(url) { opened in
                    if !opened { _ = FlagshipLaunch.consume() }
                }
                return
            }
            // 2) 个人签名隔离沙盒（无 App Group）：直接通过 lingxi:// URL 携带文本交给主 App，
            //    不依赖共享目录；超长文本放不进 URL 时给出明确的复制粘贴引导。
            if let request,
               !ClipboardClassifier.isSensitiveContent(request.text),
               !LingxiSettings.load(force: true).incognitoModeEnabled,
               let directURL = FlagshipLaunch.makeURL(intent: intent, text: request.text),
               directURL.absoluteString.utf8.count <= 64 * 1024 {
                self.openURLFromExtension(directURL) { opened in
                    if !opened {
                        self.aiPanel.outputTextView.text = "无法打开灵犀 App：请确认主 App 已安装，或复制这段文字后到主 App 的任务助手粘贴。"
                    }
                }
                return
            }
            self.aiPanel.outputTextView.text = "这段文字无法转交：请检查是否过长、含敏感凭证，或当前处于无痕模式。可切到主 App 的任务助手重新粘贴。"
        }
        panel.onImportBridgeToken = { [weak self] in
            self?.tryImportBridgeTokenFromPasteboardIfPresent(requireConfigurationType: false) ?? false
        }
        panel.onTriggerScreenshotVision = { [weak self] in
            self?.handleOpenScreenshotAI()
        }
        panel.onOpenScreenshotWorkbench = { [weak self] deleteAssetID in
            self?.openHostScreenshotWorkbench(deleteAssetID: deleteAssetID)
        }
        panel.onClose = { [weak self] in
            self?.aiPromptDraft = nil
            self?.switchToPanel(.letters)
        }
    }

    /// 键盘端 AI 采纳闭环：将用户实际插入/替换的脱敏交互记录沉淀进本地 SQLite 认知记忆库，并按节流策略触发 Obsidian 被动自学习。
    func recordAcceptedKeyboardAIInteraction(featureTag: String, text: String, outcome: String) {
        guard !settings.incognitoModeEnabled, !isSecureField else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ClipboardClassifier.isSensitiveContent(trimmed) else { return }
        let settingsSnap = settings
        let scene = cachedKeyboardType == .webSearch ? "search" : "keyboard"
        let charLen = trimmed.count
        DispatchQueue.global(qos: .utility).async {
            let safePreview = String(AIPrivacyShield.sanitize(trimmed).sanitizedText.prefix(48))
            AICognitiveMemoryDB.shared.recordAIInteraction(
                featureTag: featureTag,
                scene: scene,
                outcome: outcome,
                deltaNote: "采纳 \(charLen) 字：\(safePreview)"
            )
            let aiCfg = AIConfig.load()
            ObsidianMemoryVaultEngine.maybeRunPassiveAPISelfLearning(
                settings: settingsSnap,
                aiConfig: aiCfg,
                db: .shared
            )
        }
    }

    func wireVoicePanel(_ panel: VoiceInputPanelView) {
        panel.onInsertText = { [weak self] text in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .modifier, settings: self.settings, hasFullAccess: self.hasFullAccess)
            self.exitTransientAIAndTranslateModes()
            self.insertDirectlyIntoHost(text)
            self.switchToPanel(.letters)
        }
        panel.onReplaceBeforeCursor = { [weak self] deleteCount, replacement in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .modifier, settings: self.settings, hasFullAccess: self.hasFullAccess)
            self.exitTransientAIAndTranslateModes()
            self.commitRawIfNeeded()
            self.lastSelectionUndo = nil
            self.clearUndoBuffer()
            let currentBefore = self.textDocumentProxy.documentContextBeforeInput ?? ""
            let safeDelete = min(max(0, deleteCount), currentBefore.count)
            self.performEdit {
                for _ in 0..<safeDelete {
                    self.textDocumentProxy.deleteBackward()
                }
                self.textDocumentProxy.insertText(replacement)
            }
            self.refreshHostContextSnapshot(includeSelection: false)
            TypingStatsStore.shared.recordCommit(text: replacement, context: self.typingStatsContext(typed: false))
            self.switchToPanel(.letters)
        }
        panel.onFetchHostInputContext = { [weak self] in
            self?.textDocumentProxy.documentContextBeforeInput ?? ""
        }
        panel.onWarmUpHostVoiceEngine = { [weak self] done in
            self?.openHostVoiceWarmUp(completion: done)
        }
        panel.onOpenFullVoiceWorkbench = { [weak self] mode, done in
            self?.openHostVoiceTranslator(mode: mode, completion: done)
        }
        panel.onOpenPermissions = { [weak self] done in
            self?.openHostPermissionsCenter(completion: done)
        }
        panel.onClose = { [weak self] in
            self?.switchToPanel(.letters)
        }
    }

    func wireScreenshotPanel(_ panel: ScreenshotVisionPanelView) {
        panel.onInsertText = { [weak self] text in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .modifier, settings: self.settings, hasFullAccess: self.hasFullAccess)
            self.exitTransientAIAndTranslateModes()
            self.insertDirectlyIntoHost(text)
            self.switchToPanel(.letters)
        }
        panel.onSettingsChanged = { [weak self] updated in
            self?.settings = updated
            self?.triggerSideloadBridgeSync(force: true)
        }
        panel.onReadingHeightChanged = { [weak self] _ in
            guard let self else { return }
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.updatePreferredHeight()
                self.view.layoutIfNeeded()
            }
        }
        panel.onTriggerAutoScreenshotShortcut = { [weak self] in
            self?.triggerAutoScreenshotShortcut()
        }
        panel.onOpenPermissions = { [weak self] in
            self?.openHostPermissionsCenter()
        }
        panel.onImportBridgeToken = { [weak self] in
            self?.tryImportBridgeTokenFromPasteboardIfPresent(requireConfigurationType: false) ?? false
        }
        panel.onOpenHostAppAI = { [weak self] in
            guard let url = URL(string: "lingxi://ai-settings") else { return }
            self?.openURLFromExtension(url) { _ in }
        }
        panel.onOpenHostDeleteAsset = { [weak self] assetID in
            self?.openHostScreenshotWorkbench(deleteAssetID: assetID)
        }
        panel.onOpenHostWorkbench = { [weak self] in
            self?.openHostScreenshotWorkbench(deleteAssetID: nil)
        }
        panel.onClose = { [weak self] in
            self?.switchToPanel(.letters)
        }
    }

    func wireQuickSettingsPanel(_ panel: QuickSettingsSheetView) {
        panel.onSettingsChanged = { [weak self] updated in
            guard let self else { return }
            let layoutOrSchemeChanged = updated.layoutMode != self.settings.layoutMode || updated.inputScheme != self.settings.inputScheme
            let translateLangChanged = updated.translateTargetLang != self.settings.translateTargetLang
            var manualSettings = updated
            var changed = AIAutopilotController.settingTitles.keys.filter {
                AIAutopilotController.readSettingValue($0, from: self.settings)
                    != AIAutopilotController.readSettingValue($0, from: updated)
            }
            if updated.heightPreset != self.settings.heightPreset || updated.handedness != self.settings.handedness {
                changed += ["keyboardHeightOffset", "keySpacingScale"]
            }
            manualSettings.aiAutopilotPausedKeys = Array(Set(manualSettings.aiAutopilotPausedKeys + changed)).sorted()
            guard manualSettings.save() else { return }
            self.settings = manualSettings
            if manualSettings.incognitoModeEnabled {
                self.pasteMonitor.dismissCurrent()
            }
            if layoutOrSchemeChanged {
                // 布局/方案切换会丢弃组合态；旧候选撤销与宿主插入撤销也必须跨过这个边界。
                self.lastSelectionUndo = nil
                self.clearUndoBuffer()
                self.clearAllComposing()
            }
            self.toolbarHeightConstraint?.constant = self.effectiveToolbarHeight
            self.updatePreferredHeight()
            if !self.rawComposing.isEmpty {
                self.recomputeCandidates()
            } else if self.englishComposing.isEmpty {
                self.updateIdleSuggestions()
            }
            if translateLangChanged && self.isTranslateMode && !self.translateSourceBuffer.isEmpty {
                self.triggerTranslation(immediately: true)
            }
            self.applyThemeAndSettings()
        }
        panel.onThemeChanged = { [weak self] updatedTheme in
            guard let self else { return }
            let darkNow = self.isDarkInterface
            self.themeCustomization = updatedTheme
            self.lastResolvedDarkAppearance = darkNow
            self.resolvedTheme = ResolvedTheme.resolve(
                customization: updatedTheme,
                isDarkAppearance: darkNow,
                targetSize: self.view.bounds.size.width > 10 ? self.view.bounds.size : CGSize(width: 430, height: 280)
            )
            self.applyThemeAndSettings()
            self.triggerSideloadBridgeSync(force: true)
        }
        panel.onBridgeSyncNow = { [weak self, weak panel] in
            guard let self else { return }
            if !self.tryImportBridgeTokenFromPasteboardIfPresent() {
                panel?.showBridgeStatus(SideloadConfigBridge.lastImportErrorMessage ?? "请先在 App 复制配置，再点本页粘贴接收。", isError: true)
            }
        }
        panel.onImportConfiguration = { [weak self, weak panel] text in
            guard let self else { return }
            guard self.hasFullAccess else {
                panel?.showBridgeStatus("请在系统键盘设置允许完全访问，再接收本机配置；离线打字不受影响。", isError: true)
                return
            }
            guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(SideloadConfigBridge.tokenPrefix) else {
                panel?.showBridgeStatus("剪贴板不是灵犀配置，请回 App 重新复制；内容未插入输入框。", isError: true)
                return
            }
            self.importBridgeTokenAsync(text, pasteboardChangeCount: UIPasteboard.general.changeCount)
        }
        panel.onConfirmConfiguration = { [weak self, weak panel] in
            guard let self, let url = SideloadConfigBridge.loadState().receipt?.callbackURL else { return }
            self.openURLFromExtension(url) { opened in
                if !opened {
                    panel?.showBridgeStatus("系统未允许打开 App。请点「复制接收回执」，回 App 的配置交接页粘贴确认。", isError: true)
                }
            }
        }
        panel.onCopyConfigurationReceipt = { [weak panel] in
            guard let token = SideloadConfigBridge.loadState().receipt?.token else { return }
            ConcealedPasteboard.copy(token, expiresIn: 600)
            panel?.showBridgeStatus("已复制不含密钥的接收回执，回 App 的配置交接页粘贴确认。", isError: false)
        }
        panel.onReturnStatistics = { [weak self, weak panel] in
            self?.returnStatisticsToApp(panel: panel)
        }
        panel.onOpenEditPad = { [weak self] in
            self?.switchToPanel(.editPad)
        }
        panel.onOpenPermissions = { [weak self] in
            self?.openHostPermissionsCenter()
        }
        panel.onClose = { [weak self] in
            self?.switchToPanel(.letters)
        }
    }

    /// 共享目录可用时 App 直接读同一份数据；隔离沙盒下把数字快照交给 App。
    /// 小回执直接放进回调地址；放不下时才写入本机剪贴板（10 分钟过期），由用户在 App 里点粘贴。
    func returnStatisticsToApp(panel: QuickSettingsSheetView?) {
        TypingStatsStore.shared.flush()
        if AppGroup.isAvailable || !settings.typingStatsEnabled {
            guard let statsURL = URL(string: "lingxi://typing-stats") else {
                panel?.showBridgeStatus("统计入口地址无效，请直接打开灵犀 App 查看统计。", isError: true)
                return
            }
            openURLFromExtension(statsURL) { opened in
                if !opened {
                    panel?.showBridgeStatus("系统未允许打开 App。可以直接打开灵犀 App 查看统计。", isError: true)
                }
            }
            return
        }
        guard hasFullAccess else {
            panel?.showBridgeStatus("带回 App 需要在系统设置里允许完全访问。只带字数、时长等数字，不含输入内容。", isError: true)
            return
        }
        panel?.showBridgeStatus("正在打包统计数据…", isError: false)
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak panel] in
            let token: String? = autoreleasepool {
                let config = AIConfig.load()
                let payload = KeyboardDataReceipt.makePayload(
                    hasFullAccess: true,
                    configurationReceipt: SideloadConfigBridge.loadState().receipt,
                    typing: TypingStatsStore.shared.snapshot(),
                    usage: AIUsageLedgerStore.snapshot(),
                    activeServiceID: config.activeProfileID,
                    activeServiceName: config.activeService?.name,
                    activeModel: config.activeModelName
                )
                return KeyboardDataReceipt.encode(payload)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                guard let token else {
                    panel?.showBridgeStatus("数据太多，暂时无法带回。请稍后重试。", isError: true)
                    return
                }
                if let url = KeyboardDataReceipt.callbackURL(for: token) {
                    self.openURLFromExtension(url) { opened in
                        guard !opened else { return }
                        ConcealedPasteboard.copy(token, expiresIn: KeyboardDataReceipt.lifetime)
                        panel?.showBridgeStatus("系统未允许打开 App。已把统计复制到本机剪贴板（10 分钟内有效），打开灵犀 App 的统计页点「粘贴键盘数据」。", isError: true)
                    }
                } else {
                    ConcealedPasteboard.copy(token, expiresIn: KeyboardDataReceipt.lifetime)
                    if let importURL = KeyboardDataReceipt.importURL {
                        self.openURLFromExtension(importURL) { opened in
                            panel?.showBridgeStatus(opened
                                ? "数据较多，已复制到本机剪贴板（10 分钟内有效）。在 App 里点「粘贴」完成带回。"
                                : "已复制到本机剪贴板（10 分钟内有效）。打开灵犀 App 的统计页点「粘贴键盘数据」。",
                                isError: !opened)
                        }
                    } else {
                        panel?.showBridgeStatus("已复制到本机剪贴板（10 分钟内有效）。打开灵犀 App 的统计页点「粘贴键盘数据」。", isError: false)
                    }
                }
            }
        }
    }
}
