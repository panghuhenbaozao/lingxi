import AVFoundation
import UIKit

private var keyboardHostFieldGenerationTrackers: [ObjectIdentifier: KeyboardHostFieldGenerationTracker] = [:]

extension KeyboardViewController {
    // MARK: - 输入侧隐私状态与统一门控

    /// 密码框/无痕模式：禁止采集并必须清空 AI 草稿、翻译原文、撤销缓冲与会话习惯计数。
    var isPrivateInputContext: Bool {
        !PrivacyGate.allowsEphemeralTextBuffer(
            isSecureField: isSecureField,
            isIncognito: settings.incognitoModeEnabled
        )
    }

    /// 会话习惯计数与落盘统一门控（包含打字统计开关、无痕、密码框、完全访问与个人学习开关）。
    var allowsTypingHabitTracking: Bool {
        PrivacyGate.allowsTypingHabitTracking(
            isFullAccess: hasFullAccess,
            isIncognito: settings.incognitoModeEnabled,
            isSecureField: isSecureField,
            isTypingStatsEnabled: settings.typingStatsEnabled,
            userLearningEnabled: settings.userLearningEnabled
        )
    }

    /// 个人学习副作用（词库/认知库/撤销学习）统一门控。
    var allowsPersonalLearningMutation: Bool {
        !isPrivateInputContext && PrivacyGate.allowsPersonalLearningMutation(
            isFullAccess: hasFullAccess,
            isIncognito: settings.incognitoModeEnabled,
            isSecureField: isSecureField,
            userLearningEnabled: settings.userLearningEnabled
        )
    }

    /// 进入密码框/无痕模式或仍停留在私密上下文时清空输入侧临时文本与计数，防止私密活动在退出后落盘。
    func clearPrivateInputBuffers() {
        cancelLiveTranslation()
        if panelSearchTarget != nil {
            discardPanelSearchState(clearPanelQueries: true)
            clearAllComposing(clearMarkedInHost: false)
        }
        aiPromptDraft = nil
        isTranslateMode = false
        translateSourceBuffer = ""
        translatePreviewText = ""
        translateIsStreaming = false
        translateErrorText = nil
        activeDraftSessionBuffer = ""
        skipNextDraftCapture = false
        lastAIInsertedText = nil
        lastSelectionUndo = nil
        lastCommittedWord = nil
        pendingPhraseSegments.removeAll()
        habitBuffer.reset()
        undoHistory.clearForExternalDocumentChange()
        undoHideTimer?.invalidate()
        undoHideTimer = nil
    }

    /// 当前宿主输入框身份与隐私快照（含 documentIdentifier），用于异步候选发布前校验。
    /// keyboardType/returnKeyType/isSecure 复用宿主快照，避免逐键跨进程读取三个属性；
    /// 仅在长拼音异步候选请求/发布与宿主刷新等低频路径调用。
    var currentHostFieldSnapshot: KeyboardHostFieldSnapshot {
        ensureHostSnapshot()
        return KeyboardHostFieldSnapshot(
            documentIdentifier: textDocumentProxy.documentIdentifier,
            keyboardTypeRawValue: hostSnapshot.keyboardType.rawValue,
            returnKeyTypeRawValue: hostSnapshot.returnKeyType.rawValue,
            isSecureField: hostSnapshot.isSecure,
            isPrivateInputContext: isPrivateInputContext
        )
    }

    /// 统一打字统计调用点门控：隐私上下文/关闭统计时跳过计数，并通知 store 切断活跃时间窗（不写入任何计数）。
    func recordTypingStatsIfAllowed(typed: Bool = true, _ record: (TypingStatsRecordingContext) -> Void) {
        let context = typingStatsContext(typed: typed)
        guard KeyboardInputPrivacyPolicy.allowsTypingStatsRecording(
            isSecureField: context.isSecureField,
            isIncognito: context.isIncognito,
            isTypingStatsEnabled: context.enabled
        ) else {
            // store 对拒绝上下文只清空活跃时间窗/最近一分钟窗口并立即返回，不写入任何计数。
            TypingStatsStore.shared.recordCorrection(context: context)
            return
        }
        record(context)
    }

    /// 推进宿主输入框代际（输入框身份、键盘类型、安全输入或隐私上下文变化时）。
    @discardableResult
    func syncHostFieldGeneration(snapshot: KeyboardHostFieldSnapshot? = nil) -> UInt64 {
        let resolved = snapshot ?? currentHostFieldSnapshot
        let key = ObjectIdentifier(self)
        var tracker = keyboardHostFieldGenerationTrackers[key] ?? KeyboardHostFieldGenerationTracker()
        let generation = tracker.observe(resolved)
        keyboardHostFieldGenerationTrackers[key] = tracker
        // 键盘扩展通常只保留一个控制器；异常重建时清理旧代际表，避免全局字典无限增长。
        if keyboardHostFieldGenerationTrackers.count > 4 {
            keyboardHostFieldGenerationTrackers = [key: tracker]
        }
        return generation
    }

    var hostFieldGeneration: UInt64 {
        keyboardHostFieldGenerationTrackers[ObjectIdentifier(self)]?.generation ?? 0
    }

    /// 异步候选发布前复核：输入框代际/身份、安全输入与私密上下文必须与请求时完全一致。
    func canPublishAsyncCandidates(
        expectedGeneration: UInt64,
        expectedHostFieldGeneration: UInt64,
        expectedHostField: KeyboardHostFieldSnapshot
    ) -> Bool {
        let currentHostField = currentHostFieldSnapshot
        let currentHostFieldGeneration = syncHostFieldGeneration(snapshot: currentHostField)
        let currentIsSecureField = textDocumentProxy.isSecureTextEntry == true
        return KeyboardInputPrivacyPolicy.allowsAsyncCandidatePublication(
            expectedGeneration: expectedGeneration,
            currentGeneration: candidateGeneration,
            expectedHostFieldGeneration: expectedHostFieldGeneration,
            currentHostFieldGeneration: currentHostFieldGeneration,
            expectedHostField: expectedHostField,
            currentHostField: currentHostField,
            currentIsSecureField: currentIsSecureField,
            currentIsPrivateInputContext: isPrivateInputContext || currentIsSecureField
        )
    }

    func syncInputPrivacyStateIfNeeded() {
        guard isPrivateInputContext else { return }
        clearPrivateInputBuffers()
    }

    // MARK: - 统一受托的会话习惯计数
    private func mutateHabitBufferIfAllowed(_ mutate: (inout KeyboardSessionHabitBuffer) -> Void) {
        guard allowsTypingHabitTracking, !isPrivateInputContext else {
            habitBuffer.reset()
            return
        }
        mutate(&habitBuffer)
    }

    func recordHabitDelete() { mutateHabitBufferIfAllowed { $0.deleteCount += 1 } }
    func recordHabitUndoLearn() { mutateHabitBufferIfAllowed { $0.undoLearnCount += 1 } }
    func recordHabitGlideWord() { mutateHabitBufferIfAllowed { $0.glideWords += 1 } }
    func recordHabitTypoCorrection() { mutateHabitBufferIfAllowed { $0.typoCorrectedCount += 1 } }
    func recordHabitVMode() { mutateHabitBufferIfAllowed { $0.vModeCount += 1 } }
    func recordHabitEmojiPick() { mutateHabitBufferIfAllowed { $0.emojiPickCount += 1 } }
    func recordHabitLongDraft() { mutateHabitBufferIfAllowed { $0.longDraftCount += 1 } }
    func recordHabitConfusions(_ detected: [String: Int]) {
        guard !detected.isEmpty else { return }
        mutateHabitBufferIfAllowed { $0.recordConfusions(detected) }
    }

    // MARK: - 文本插入、盘古空格、成对标点、AI 草稿 & 边打边译拦截

    @discardableResult
    func insertFinalText(_ text: String, checkPairing: Bool, replacingMarkedLength: Int = 0, recordTypingStats: Bool = true) -> String {
        syncInputPrivacyStateIfNeeded()
        if !allowsTypingHabitTracking { habitBuffer.reset() }
        let privateContext = isPrivateInputContext
        if text != "\n" {
            // 密码/安全或私密上下文绝不采集 AI 草稿或翻译原文，直接按普通输入上屏。
            if !privateContext, let draft = aiPromptDraft {
                aiPromptDraft = draft + text
                refreshToolbar()
                return text
            }

            if !privateContext, isTranslateMode {
                appendToTranslateSource(text)
                return text
            }
        }

        var inserted = text
        var movedCursorForPairing = false
        performEdit {
            if checkPairing && self.settings.autoPairPunctuation {
                // 1) 光标右侧紧邻即将输入的闭括号时，直接越过不重复插入
                let nextChar = self.textDocumentProxy.documentContextAfterInput?.first
                if PairedBracketHelper.shouldSkipCloser(text, nextChar: nextChar) {
                    self.textDocumentProxy.adjustTextPosition(byCharacterOffset: 1)
                    movedCursorForPairing = true
                    inserted = ""
                    return
                }
                // 2) 符号面板/下划映射直接输入成对符号（如 `()` `{}` `[]` `「」` `《》`）时自动将光标置入括号中央
                if PairedBracketHelper.shouldAutoPlaceCursorInside(text) {
                    self.textDocumentProxy.insertText(text)
                    self.textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
                    movedCursorForPairing = true
                    inserted = text
                    return
                }
                // 3) 单个开括号自动补全整对并将光标置中
                if let paired = PairedBracketHelper.expandedPair(for: text) {
                    self.textDocumentProxy.insertText(paired)
                    self.textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
                    movedCursorForPairing = true
                    inserted = paired
                    return
                }
            }

            if self.shouldAllowPanguSpace,
               text != "\n",
               (self.settings.panguSpaceLetters || self.settings.panguSpaceDigits) {
                var effectiveBefore = self.textDocumentProxy.documentContextBeforeInput
                if replacingMarkedLength > 0, let rawBefore = effectiveBefore {
                    effectiveBefore = rawBefore.count >= replacingMarkedLength
                        ? String(rawBefore.dropLast(replacingMarkedLength))
                        : ""
                }
                if PanguSpacer.needsLeadingSpace(
                    beforeCursor: effectiveBefore,
                    inserting: text,
                    spaceLetters: self.settings.panguSpaceLetters,
                    spaceDigits: self.settings.panguSpaceDigits
                ) {
                    inserted = " " + text
                    self.textDocumentProxy.insertText(inserted)
                    return
                }
            }

            self.textDocumentProxy.insertText(text)
        }
        // 本地同步更新宿主快照，免去下一次敲键跨进程重读 documentContextBeforeInput
        if movedCursorForPairing {
            // 配对插入/越过闭括号会移动光标，整段 inserted 不等于光标前新增的文本。
            invalidateHostContextSnapshot()
        } else if hostSnapshot.isValid {
            hostSnapshot.beforeInput = (hostSnapshot.beforeInput ?? "") + inserted
            hostSnapshot.selectedText = nil
        }
        if inserted != "\n" && recordTypingStats {
            recordTypingStatsIfAllowed { TypingStatsStore.shared.recordCommit(text: inserted, context: $0) }
        }
        // 习惯画像与草稿防丢黑匣子：无痕模式/密码/邮箱/网址框与强密码绝不采集
        if self.shouldAllowPanguSpace, !self.settings.incognitoModeEnabled, !self.isSecureField, !inserted.isEmpty {
            if skipNextDraftCapture {
                skipNextDraftCapture = false
            } else if settings.draftRecoveryEnabled {
                if inserted == "\n" {
                    flushDraftRecoveryIfNeeded()
                } else {
                    activeDraftSessionBuffer += inserted
                    if activeDraftSessionBuffer.count > DraftRecoveryStore.maxDraftChars {
                        activeDraftSessionBuffer = String(activeDraftSessionBuffer.suffix(DraftRecoveryStore.maxDraftChars))
                    }
                    if activeDraftSessionBuffer.count >= DraftRecoveryStore.minCaptureLength,
                       let lastCh = inserted.last, "。！？!?；;\n".contains(lastCh) {
                        let draftSnapshot = activeDraftSessionBuffer
                        let secureSnapshot = isSecureField
                        let incognitoSnapshot = settings.incognitoModeEnabled
                        let enabledSnapshot = settings.draftRecoveryEnabled
                        learningQueue.async {
                            DraftRecoveryStore.record(
                                draftSnapshot,
                                isSecureField: secureSnapshot,
                                isIncognito: incognitoSnapshot,
                                enabled: enabledSnapshot
                            )
                        }
                    }
                }
            }
            if inserted != "\n" && allowsTypingHabitTracking {
                habitBuffer.recordCommittedText(inserted)
                if habitBuffer.shouldAutoFlush {
                    flushTypingHabitSessionIfNeeded()
                }
            }
        } else {
            skipNextDraftCapture = false
        }
        return inserted
    }

    func flushDraftRecoveryIfNeeded() {
        guard settings.draftRecoveryEnabled,
              PrivacyGate.allowsEphemeralTextBuffer(
                  isSecureField: isSecureField,
                  isIncognito: settings.incognitoModeEnabled
              ) else {
            activeDraftSessionBuffer = ""
            return
        }
        let candidate = activeDraftSessionBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostBefore = (hostSnapshot.beforeInput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let best = hostBefore.count > candidate.count ? hostBefore : candidate
        if best.count >= DraftRecoveryStore.minCaptureLength {
            recordHabitLongDraft()
            DraftRecoveryStore.record(
                best,
                isSecureField: isSecureField,
                isIncognito: settings.incognitoModeEnabled,
                enabled: settings.draftRecoveryEnabled
            )
        }
        activeDraftSessionBuffer = ""
    }

    func speakSelectedCandidateIfEnabled(_ word: String) {
        guard settings.speakSelectedCandidateEnabled,
              !settings.incognitoModeEnabled,
              !isSecureField else { return }
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 16 else { return }
        if candidateSpeaker.isSpeaking {
            candidateSpeaker.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        utterance.volume = 0.65
        candidateSpeaker.speak(utterance)
    }

    func flushTypingHabitSessionIfNeeded() {
        guard allowsTypingHabitTracking,
              let payloads = habitBuffer.buildFlushPayloads(
                  settings: settings,
                  isSearchField: cachedKeyboardType == .webSearch
              ) else {
            habitBuffer.reset()
            return
        }
        let settingsSnapshot = settings
        let secureSnapshot = isSecureField
        habitBuffer.reset()
        // 异步落盘，彻底避免每打满 8 字时主线程同步写 JSON / SQLite 引发掉帧
        learningQueue.async { [weak self] in
            let currentSettings = LingxiSettings.load()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let habitContext = PrivacyContext(
                    isFullAccess: self.hasFullAccess,
                    isIncognito: currentSettings.incognitoModeEnabled,
                    isSecureField: secureSnapshot,
                    isTypingStatsEnabled: currentSettings.typingStatsEnabled
                )
                // 落盘前在主线程复核当前权限及可能已切换的隐私/统计设置。
                guard PrivacyGate.allows(.recordTypingHabit, in: habitContext) else { return }
                self.learningQueue.async { [weak self] in
                    guard let self else { return }
                    let updatedProfile = TypingHabitTracker.shared.recordTypingEvent(payloads.event, isSecureField: secureSnapshot)
                    AICognitiveMemoryDB.shared.recordTypingObservation(payloads.observation)
                    // 若开启「AI 全权自动托管」，每 15 分钟在后台静默评估本地 SQLite 数据库并自动开启匹配的新功能
                    if settingsSnapshot.aiAutopilotMode == .fullAutopilot {
                        let nowTs = Int(Date().timeIntervalSince1970)
                        let lastRun = Int(AICognitiveMemoryDB.shared.getMeta("last_autopilot_run_at") ?? "0") ?? 0
                        if nowTs - lastRun >= 900 {
                            var mutableSettings = settingsSnapshot
                            let outcome = AIAutopilotController.evaluateAndApplyLocal(
                                settings: &mutableSettings,
                                db: .shared,
                                habitProfile: updatedProfile,
                                applyChanges: false
                            )
                            if !outcome.suggestedChanges.isEmpty {
                                DispatchQueue.main.async { [weak self] in
                                    guard let self else { return }
                                    self.pendingAutopilot = (settingsSnapshot, outcome.suggestedChanges)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func applyPendingAutopilotChanges() {
        guard let pending = pendingAutopilot else { return }
        pendingAutopilot = nil
        guard settings.aiAutopilotMode == .fullAutopilot, allowsPersonalLearning else { return }
        let db = AICognitiveMemoryDB.shared
        var proposed = pending.original
        let eligible = pending.changes.filter {
            AIAutopilotController.canAdjust($0.settingKey, settings: settings, db: db)
        }
        for change in eligible {
            _ = AIAutopilotController.writeSettingValue(change.settingKey, value: change.targetValue, into: &proposed)
        }
        var merged = AIAutopilotController.mergingChanges(from: pending.original, proposed: proposed, into: settings)
        for change in eligible where change.isTrialRollback
            && AIAutopilotController.readSettingValue(change.settingKey, from: merged) == change.targetValue {
            merged.aiAutopilotPausedKeys = Array(Set(merged.aiAutopilotPausedKeys + [change.settingKey])).sorted()
        }
        guard merged != settings, merged.save() else { return }
        for change in eligible where AIAutopilotController.readSettingValue(change.settingKey, from: settings) == change.currentValue
            && AIAutopilotController.readSettingValue(change.settingKey, from: merged) == change.targetValue {
            AIAutopilotController.recordAppliedChange(change, db: db, source: "local_auto", settings: merged)
        }
        settings = merged
        applyThemeAndSettings()
    }

    func insertDirectlyIntoHost(_ text: String) {
        syncInputPrivacyStateIfNeeded()
        commitRawIfNeeded()
        lastSelectionUndo = nil
        clearUndoBuffer()
        // 盘古空格可能在正文前自动补一个空格，撤销时必须删掉「实际插入」的完整内容。
        let willAddLeadingSpace = shouldAllowPanguSpace
            && text != "\n"
            && (settings.panguSpaceLetters || settings.panguSpaceDigits)
            && PanguSpacer.needsLeadingSpace(
                beforeCursor: activeContextBeforeCursor,
                inserting: text,
                spaceLetters: settings.panguSpaceLetters,
                spaceDigits: settings.panguSpaceDigits
            )
        let actualInserted = willAddLeadingSpace ? " " + text : text
        performEdit {
            if willAddLeadingSpace {
                self.textDocumentProxy.insertText(" " + text)
                if self.hostSnapshot.isValid {
                    self.hostSnapshot.beforeInput = (self.hostSnapshot.beforeInput ?? "") + " " + text
                    self.hostSnapshot.selectedText = nil
                }
            } else {
                self.textDocumentProxy.insertText(text)
                if self.hostSnapshot.isValid {
                    self.hostSnapshot.beforeInput = (self.hostSnapshot.beforeInput ?? "") + text
                    self.hostSnapshot.selectedText = nil
                }
            }
        }
        // 整段粘贴 / AI 成稿可能很长，只给可撤回范围内（≤ 4000 字）的插入提供后悔键。
        if actualInserted != "\n", actualInserted.count <= KeyboardUndoHistory.maximumTextLength {
            setInsertionUndo(actualInserted, title: "撤销插入")
        }
        if text != "\n" {
            recordTypingStatsIfAllowed(typed: false) { TypingStatsStore.shared.recordCommit(text: text, context: $0) }
        }
    }

    /// 上屏 AI 回答或翻译结果后彻底收起翻译框与 AI 草稿态，立刻恢复正常键盘与宿主「发送」键。
    func exitTransientAIAndTranslateModes() {
        cancelLiveTranslation()
        aiPromptDraft = nil
        isTranslateMode = false
        translateSourceBuffer = ""
        translatePreviewText = ""
        translateIsStreaming = false
        translateErrorText = nil
        activeDraftSessionBuffer = ""
        skipNextDraftCapture = false
    }

    func commitPickedSingleCharacter(_ ch: String) {
        isCandidatesExpanded = false
        ensureCandidatesFreshBeforeCommit()
        if !settings.inputScheme.isWubi, let candidate = currentCandidates.first {
            let syllables = candidate.py.split(separator: "'")
            let characters = Array(candidate.word)
            if syllables.count == characters.count, !syllables.isEmpty,
               let index = (characters.first.map(String.init) == ch ? 0 :
                    (characters.last.map(String.init) == ch ? characters.count - 1 : nil)) {
                let single = PinyinCandidate(word: ch, py: String(syllables[index]), lp: candidate.lp,
                    consumed: rawComposing.count, isExact: true, source: .dictionary)
                commitCandidate(single)
                refreshUI()
                return
            }
        }
        let chosen = settings.traditionalChineseEnabled ? ChineseScriptConverter.toTraditional(ch, variant: settings.traditionalVariant) : ch
        clearAllComposing()
        _ = insertFinalText(chosen, checkPairing: false)
        lastCommittedWord = isPrivateInputContext ? nil : ch
        updateIdleSuggestions()
        refreshUI()
    }

    func toggleTranslateMode() {
        syncInputPrivacyStateIfNeeded()
        clearUndoBuffer()
        if isTranslateMode {
            cancelLiveTranslation()
            isTranslateMode = false
            translateSourceBuffer = ""
            translatePreviewText = ""
            translateIsStreaming = false
            translateErrorText = nil
            refreshUI()
        } else {
            if isPrivateInputContext {
                clearPrivateInputBuffers()
                refreshUI()
                let reason: PrivacyDenialReason = isSecureField ? .secureField : .incognito
                toolbarView.showTransientNotice(PrivacyGate.message(for: reason))
                return
            }
            aiPromptDraft = nil
            clearAllComposing()
            if !AppGroup.isAvailable && hasFullAccess {
                _ = tryImportBridgeTokenFromPasteboardIfPresent()
            }
            isTranslateMode = true
            translateSourceBuffer = ""
            translatePreviewText = ""
            translateIsStreaming = false
            if !hasFullAccess {
                translateErrorText = "需开启「允许完全访问」才可联网翻译"
            } else if !AIConfig.load().isConfigured {
                translateErrorText = "请先在 App 中填写 AI Key"
            } else {
                translateErrorText = nil
            }
            switchToPanel(.letters)
        }
    }

    func cycleTranslateTargetLanguage() {
        let langs = TranslateTargetLanguage.allCases.map(\.rawValue)
        if let idx = langs.firstIndex(of: settings.translateTargetLang) {
            settings.translateTargetLang = langs[(idx + 1) % langs.count]
        } else {
            settings.translateTargetLang = langs.first ?? "英文"
        }
        settings.save()
        translateErrorText = nil
        if !translateSourceBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerTranslation(immediately: true)
        } else {
            refreshToolbar()
        }
    }

    func appendToTranslateSource(_ text: String) {
        guard !isPrivateInputContext else {
            clearPrivateInputBuffers()
            return
        }
        translateSourceBuffer.append(text)
        let immediate = text.last.map { "。？！?!.\n".contains($0) } ?? false
        if immediate {
            triggerTranslation(immediately: true)
        } else {
            scheduleLiveTranslation(for: translateSourceBuffer)
        }
    }

    func cancelLiveTranslation() {
        translateDebounceWorkItem?.cancel()
        translateDebounceWorkItem = nil
        translateTask?.cancel()
        translateTask = nil
        translateRunGate.invalidate()
        translateIsStreaming = false
    }

    func scheduleLiveTranslation(for source: String) {
        cancelLiveTranslation()
        guard !isPrivateInputContext else {
            clearPrivateInputBuffers()
            return
        }
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cancelLiveTranslation()
            translatePreviewText = ""
            translateIsStreaming = false
            translateErrorText = nil
            refreshToolbar()
            return
        }

        let key = "\(settings.translateTargetLang)|\(settings.translateFormalTone)|\(trimmed)"
        if let cached = translateCache[key] {
            cancelLiveTranslation()
            translatePreviewText = cached
            translateIsStreaming = false
            translateErrorText = nil
            refreshToolbar()
            return
        }

        translateErrorText = nil
        refreshToolbar()
        let work = DispatchWorkItem { [weak self] in
            self?.triggerTranslation(immediately: true)
        }
        translateDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    func triggerTranslation(immediately: Bool) {
        _ = immediately
        translateDebounceWorkItem?.cancel()
        translateDebounceWorkItem = nil

        guard !isPrivateInputContext else {
            cancelLiveTranslation()
            clearPrivateInputBuffers()
            refreshToolbar()
            return
        }

        let sourceSnapshot = translateSourceBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let langSnapshot = settings.translateTargetLang
        let formalSnapshot = settings.translateFormalTone
        cancelLiveTranslation()
        guard !sourceSnapshot.isEmpty else {
            cancelLiveTranslation()
            translatePreviewText = ""
            translateIsStreaming = false
            translateErrorText = nil
            refreshToolbar()
            return
        }

        let cacheKey = "\(langSnapshot)|\(formalSnapshot)|\(sourceSnapshot)"
        if let cached = translateCache[cacheKey] {
            translatePreviewText = cached
            translateIsStreaming = false
            translateErrorText = nil
            refreshToolbar()
            return
        }

        guard hasFullAccess else {
            translateIsStreaming = false
            translateErrorText = "需开启「允许完全访问」才可联网翻译"
            refreshToolbar()
            return
        }

        let cfg = AIConfig.load()
        guard cfg.isConfigured else {
            translateIsStreaming = false
            translateErrorText = "请先在 App 中填写 AI Key"
            refreshToolbar()
            return
        }

        let expectedRunID = translateRunGate.begin()
        translatePreviewText = ""
        translateIsStreaming = true
        translateErrorText = nil
        refreshToolbar()

        translateTask = Task { [weak self] in
            var accumulated = ""
            guard let self else { return }
            do {
                let system = TranslateTargetLanguage.systemPrompt(for: langSnapshot, formal: formalSnapshot)
                for try await chunk in self.translateClient.streamText(
                    prompt: sourceSnapshot,
                    systemInstruction: system,
                    config: cfg,
                    featureTag: "live_translate",
                    preferFast: true
                ) {
                    try Task.checkCancellation()
                    accumulated += chunk
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if self.isPrivateInputContext {
                            self.clearPrivateInputBuffers()
                            self.refreshUI()
                            return
                        }
                        guard self.isTranslateMode,
                              self.translateRunGate.accepts(expectedRunID),
                              self.settings.translateTargetLang == langSnapshot,
                              self.translateSourceBuffer.trimmingCharacters(in: .whitespacesAndNewlines) == sourceSnapshot else {
                            return
                        }
                        self.translatePreviewText = AITextSanitizer.clean(accumulated, streaming: true)
                        self.translateIsStreaming = true
                        self.translateErrorText = nil
                        self.refreshToolbar()
                    }
                }
                try Task.checkCancellation()
                let finalResult = AITextSanitizer.clean(accumulated, streaming: false)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if self.isPrivateInputContext {
                        self.clearPrivateInputBuffers()
                        self.refreshUI()
                        return
                    }
                    guard self.isTranslateMode,
                          self.translateRunGate.accepts(expectedRunID),
                          self.settings.translateTargetLang == langSnapshot,
                          self.translateSourceBuffer.trimmingCharacters(in: .whitespacesAndNewlines) == sourceSnapshot else {
                        return
                    }
                    self.translatePreviewText = finalResult
                    self.translateIsStreaming = false
                    if !finalResult.isEmpty {
                        self.storeTranslateCache(key: cacheKey, value: finalResult)
                    }
                    self.refreshToolbar()
                }
            } catch is CancellationError {
                // 正常取消（继续输入或退出译模式）
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if self.isPrivateInputContext {
                        self.clearPrivateInputBuffers()
                        self.refreshUI()
                        return
                    }
                    guard self.isTranslateMode,
                          self.translateRunGate.accepts(expectedRunID),
                          self.settings.translateTargetLang == langSnapshot,
                          self.translateSourceBuffer.trimmingCharacters(in: .whitespacesAndNewlines) == sourceSnapshot else {
                        return
                    }
                    self.translateIsStreaming = false
                    self.translateErrorText = AIErrorPresenter.format(error)
                    self.refreshToolbar()
                }
            }
        }
    }

    private func storeTranslateCache(key: String, value: String) {
        guard !isPrivateInputContext else { return }
        if translateCache[key] == nil {
            if translateCacheOrder.count >= Self.maxTranslateCacheEntries, let oldest = translateCacheOrder.first {
                translateCacheOrder.removeFirst()
                translateCache.removeValue(forKey: oldest)
            }
            translateCacheOrder.append(key)
        }
        translateCache[key] = value
    }

    func commitTranslatedOutput() {
        syncInputPrivacyStateIfNeeded()
        guard !isPrivateInputContext else {
            exitTransientAIAndTranslateModes()
            refreshUI()
            return
        }
        let out = translatePreviewText.trimmingCharacters(in: .whitespacesAndNewlines)
        let src = translateSourceBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !out.isEmpty else { return }
        lastSelectionUndo = nil
        let secureSnapshot = isSecureField
        // 先退出翻译态，再上屏：否则 insertDirectlyIntoHost 会把 translateSourceBuffer 当成宿主光标前文，盘古空格判断会偏离真实输入位置。
        exitTransientAIAndTranslateModes()
        insertDirectlyIntoHost(out)
        AIRecentHistoryStore.record(
            title: "实时翻译",
            output: out,
            prompt: src,
            isSecureField: secureSnapshot,
            settings: settings
        )
        // 上屏后自动关闭翻译框架并恢复普通键盘，确保紧接着点「发送」键能直接发出去！
        refreshUI()
    }

    func commitTranslateSourceOutput() {
        syncInputPrivacyStateIfNeeded()
        guard !isPrivateInputContext else {
            exitTransientAIAndTranslateModes()
            refreshUI()
            return
        }
        let out = translateSourceBuffer
        guard !out.isEmpty else { return }
        lastSelectionUndo = nil
        // 同样先离开翻译态，保证盘古空格读取宿主真实光标上下文。
        exitTransientAIAndTranslateModes()
        insertDirectlyIntoHost(out)
        refreshUI()
    }

    func applyActiveStylishFont(_ text: String) -> String {
        let style = StylishFontStyle(rawValue: settings.stylishFontID) ?? .normal
        return StylishTextConverter.convert(text, style: style)
    }

    func performEdit(_ block: () -> Void) {
        lastInternalEditTime = CACurrentMediaTime()
        block()
        lastInternalEditTime = CACurrentMediaTime()
    }

    func autoCapitalizeIfNeeded() {
        syncInputPrivacyStateIfNeeded()
        guard isEnglishMode, shiftState != .capsLocked else { return }
        let before: String
        if let draft = aiPromptDraft {
            before = draft
        } else if isTranslateMode {
            before = translateSourceBuffer
        } else if hostSnapshot.isValid, let cached = hostSnapshot.beforeInput {
            before = cached
        } else {
            before = textDocumentProxy.documentContextBeforeInput ?? ""
        }
        let trait: InputStabilityGuard.HostKeyboardTrait = {
            if aiPromptDraft != nil || isTranslateMode { return .standard }
            switch cachedKeyboardType {
            case .URL: return .url
            case .emailAddress: return .email
            case .asciiCapable: return .asciiCapable
            case .webSearch: return .webSearch
            case .numberPad, .phonePad, .decimalPad, .numbersAndPunctuation, .asciiCapableNumberPad: return .numeric
            default: return .standard
            }
        }()
        let policy: InputStabilityGuard.HostAutoCapPolicy = {
            if aiPromptDraft != nil || isTranslateMode { return .sentences }
            switch textDocumentProxy.autocapitalizationType ?? .sentences {
            case .none: return .none
            case .words: return .words
            case .allCharacters: return .allCharacters
            case .sentences: return .sentences
            @unknown default: return .sentences
            }
        }()
        let shouldShift = InputStabilityGuard.shouldAutoCapitalizeEnglish(
            beforeCursor: before,
            settingEnabled: settings.autoCapitalizeEnglish,
            isSecureField: isSecureField,
            trait: trait,
            policy: policy
        )
        if shouldShift {
            shiftState = .shifted
        } else if shiftState == .shifted {
            shiftState = .lowercase
        }
        refreshCanvas()
    }

    /// 退格、光标移动或宿主正文变化后，按光标前未闭合的引号重新同步智能引号配对状态，
    /// 避免状态机与宿主实际文本失步（例如删掉左引号后下一次仍输出右引号）。
    func syncSmartQuoteStateFromHost() {
        guard !isPrivateInputContext else {
            // 安全框/无痕下不读取宿主正文做配对分析，直接复位状态。
            openDoubleQuote = false
            openSingleQuote = false
            return
        }
        let before: String
        if let draft = aiPromptDraft {
            before = draft
        } else if isTranslateMode {
            before = translateSourceBuffer
        } else if hostSnapshot.isValid, let cached = hostSnapshot.beforeInput {
            before = cached
        } else if let live = textDocumentProxy.documentContextBeforeInput {
            before = live
        } else {
            // 宿主无法读取上文时（如光标在框首可能返回 nil）不覆盖已有配对状态，避免误复位。
            return
        }
        var doubleBalance = 0
        var singleBalance = 0
        for ch in before {
            switch ch {
            case "“": doubleBalance += 1
            case "”": doubleBalance = max(0, doubleBalance - 1)
            case "‘": singleBalance += 1
            case "’": singleBalance = max(0, singleBalance - 1)
            default: break
            }
        }
        openDoubleQuote = doubleBalance > 0
        openSingleQuote = singleBalance > 0
    }

    // MARK: - 剪贴板与 AI

    func refreshClipboardState(force: Bool = true) {
        syncInputPrivacyStateIfNeeded()
        guard !isSecureField else {
            pasteMonitor.dismissCurrent()
            refreshToolbar()
            return
        }
        // 开启「允许完全访问」与「自动读取剪贴板预览」时，每个新 changeCount 最多主动读取一次正文以直接展示复制内容与验证码；
        // 关闭该开关或用户拒绝系统粘贴弹窗时自动退化为原生「查看 / 粘贴」按钮，同一条目绝不重复弹窗。
        let allowPreviewRead = hasFullAccess && settings.autoReadClipboardPreview
        pasteMonitor.refresh(settings: settings, force: force, allowProactiveStringRead: allowPreviewRead) { [weak self] _ in
            self?.refreshToolbar()
        }
    }

    func handleCapturedPasteFromToolbar(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(SideloadConfigBridge.tokenPrefix) {
            switchToPanel(.quickSettings)
            importBridgeTokenAsync(trimmed, pasteboardChangeCount: UIPasteboard.general.changeCount)
            return
        }
        if trimmed.hasPrefix(KeyboardConfigTransfer.receiptPrefix) || trimmed.hasPrefix(KeyboardDataReceipt.prefix) { return }
        feedback.triggerKeyFeedback(tone: .modifier, settings: settings, hasFullAccess: hasFullAccess)
        let result = pasteMonitor.handleCapturedPaste(text, settings: settings)
        if result.shouldOfferOTPChoice {
            refreshToolbar()
        } else {
            commitRawIfNeeded()
            lastSelectionUndo = nil
            clearUndoBuffer()
            insertFinalText(text, checkPairing: false, recordTypingStats: false)
            refreshToolbar()
        }
    }

    func openAIPanel(preferredAction: AIPresetAction?, explicitClipboard: String?) {
        syncInputPrivacyStateIfNeeded()
        commitRawIfNeeded()
        if !AppGroup.isAvailable && hasFullAccess {
            if tryImportBridgeTokenFromPasteboardIfPresent() {
                refreshCachedAIPrefs()
            }
        }
        switchToPanel(.ai)
        let hostBefore = isSecureField ? "" : (textDocumentProxy.documentContextBeforeInput ?? "")
        let rawBefore = (hostBefore.isEmpty && isTranslateMode && !translateSourceBuffer.isEmpty) ? translateSourceBuffer : hostBefore
        let ctxLimit = cachedAIContextCharLimit
        let before = rawBefore.count > ctxLimit ? String(rawBefore.suffix(ctxLimit)) : rawBefore
        aiPanel.prepare(
            theme: resolvedTheme,
            hasFullAccess: hasFullAccess,
            beforeCursor: before,
            clipboardText: explicitClipboard,
            preferredAction: preferredAction
        )
    }

    // MARK: - 统一安全后悔键

    /// 记录一次「宿主正文即将被改动」的操作，供后悔键安全撤回。
    /// - Parameters:
    ///   - text: 原始内容（删除前的文字 / 被替换掉的原文 / 被清空的草稿）
    ///   - currentText: 操作后位于光标前、由本次操作产生的内容；为空表示纯删除
    ///   - deletedCount: 纯删除时删掉的字符数，用于本地推算操作完成后的光标前文本
    func setUndoBuffer(
        text: String,
        currentText: String = "",
        wasComposing: Bool = false,
        title: String = "恢复删除",
        deletedCount: Int? = nil,
        selectionUndo: SelectionUndoRecord? = nil,
        restoreTarget: KeyboardUndoRestoreTarget? = nil,
        hostDocumentIdentifier: UUID? = nil
    ) {
        guard PrivacyGate.allowsEphemeralTextBuffer(
                  isSecureField: isSecureField,
                  isIncognito: settings.incognitoModeEnabled
              ) else {
            clearUndoBuffer()
            return
        }
        let operation: KeyboardUndoOperation = wasComposing
            ? .restoreComposing
            : (currentText.isEmpty ? .restoreDeleted : .replaceText)
        let beforeNow = hostSnapshot.isValid ? hostSnapshot.beforeInput : textDocumentProxy.documentContextBeforeInput
        let afterEdit: String?
        if wasComposing {
            afterEdit = nil
        } else if currentText.isEmpty {
            // 纯删除：deleteBackward 是异步 XPC，记录时正文尚未变化，本地推算删除后的结果。
            let count = deletedCount ?? text.count
            afterEdit = beforeNow.map { $0.count >= count ? String($0.dropLast(count)) : "" }
        } else {
            afterEdit = (beforeNow ?? "") + currentText
        }
        undoHistory.record(KeyboardUndoEntry(
            operation: operation,
            originalText: text,
            currentText: currentText,
            title: title,
            createdAt: CACurrentMediaTime(),
            selectionUndo: selectionUndo,
            documentBeforeAfterEdit: afterEdit,
            restoreTarget: restoreTarget,
            hostDocumentIdentifier: hostDocumentIdentifier
        ))
        armUndoHideTimer()
        refreshToolbar()
    }

    func setInsertionUndo(
        _ inserted: String,
        title: String = "撤销插入",
        selectionUndo: SelectionUndoRecord? = nil
    ) {
        guard !inserted.isEmpty,
              PrivacyGate.allowsEphemeralTextBuffer(
                  isSecureField: isSecureField,
                  isIncognito: settings.incognitoModeEnabled
              ) else { return }
        // 调用方在 performEdit 之后调用：hostSnapshot 已同步推进到插入后的状态，直接取用即可。
        // 快照不可用时退化为「插入前文本 + inserted」的本地推算。
        let afterEdit: String
        if hostSnapshot.isValid, let current = hostSnapshot.beforeInput {
            afterEdit = current
        } else {
            afterEdit = (textDocumentProxy.documentContextBeforeInput ?? "") + inserted
        }
        undoHistory.record(KeyboardUndoEntry(
            operation: .removeInserted,
            originalText: "",
            currentText: inserted,
            title: title,
            createdAt: CACurrentMediaTime(),
            selectionUndo: selectionUndo,
            documentBeforeAfterEdit: afterEdit
        ))
        armUndoHideTimer()
        refreshToolbar()
    }

    private func armUndoHideTimer() {
        undoHideTimer?.invalidate()
        undoHideTimer = Timer.scheduledTimer(withTimeInterval: KeyboardUndoHistory.validityWindow, repeats: false) { [weak self] _ in
            self?.clearUndoBuffer()
        }
    }

    func clearUndoBuffer() {
        guard undoHistory.removeAll() else { return }
        undoHideTimer?.invalidate()
        undoHideTimer = nil
        refreshToolbar()
    }

    private func undoSelectionLearning(_ undo: SelectionUndoRecord?) {
        guard let undo else { return }
        guard allowsPersonalLearningMutation, !isPrivateInputContext else { return }
        recordHabitUndoLearn()
        if let rec = undo.learnRecord {
            engine?.userLexicon.undoLearn(rec)
            learningQueue.async { AICognitiveMemoryDB.shared.undoVocabLearning(word: rec.word) }
        }
        if let extra = undo.extraLearnRecord {
            engine?.userLexicon.undoLearn(extra)
            learningQueue.async { AICognitiveMemoryDB.shared.undoVocabLearning(word: extra.word) }
        }
        if undo.learnRecord != nil || undo.extraLearnRecord != nil {
            invalidateEngineAndCandidateCaches()
        }
    }

    /// 当前处于哪一类可恢复缓冲区（用于校验 `.restoreComposing` 撤销记录的目标上下文）。
    private var currentComposingRestoreTarget: KeyboardUndoRestoreTarget {
        if isTranslateMode { return .translateSource }
        if panelSearchTarget != nil { return .panelSearch }
        if aiPromptDraft != nil { return .aiDraft }
        return .pinyin
    }

    func restoreUndoBuffer() {
        syncInputPrivacyStateIfNeeded()
        let isComposingRestore = undoHistory.current?.operation == .restoreComposing
        guard activePanel != .ai, isComposingRestore || (aiPromptDraft == nil && !isTranslateMode) else {
            clearUndoBuffer()
            return
        }
        if let pending = undoHistory.current,
           pending.operation == .restoreComposing,
           let target = pending.restoreTarget,
           target != currentComposingRestoreTarget {
            clearUndoBuffer()
            toolbarView.showTransientNotice("输入位置已变化，已取消撤销")
            return
        }
        guard PrivacyGate.allowsEphemeralTextBuffer(
                  isSecureField: isSecureField,
                  isIncognito: settings.incognitoModeEnabled
              ),
              let undo = undoHistory.popValid(
                  documentBeforeInput: textDocumentProxy.documentContextBeforeInput,
                  now: CACurrentMediaTime()
              ) else {
            // 必须在 removeAll() 清零标记前读取 wasLastPopRejected
            let wasRejected = undoHistory.wasLastPopRejected
            undoHistory.removeAll()
            undoHideTimer?.invalidate()
            undoHideTimer = nil
            refreshToolbar()
            if wasRejected {
                toolbarView.showTransientNotice("内容已变化，为避免误删，已取消撤销")
            }
            return
        }
        if let expectedDoc = undo.hostDocumentIdentifier,
           expectedDoc != textDocumentProxy.documentIdentifier {
            undoHideTimer?.invalidate()
            undoHideTimer = nil
            refreshToolbar()
            toolbarView.showTransientNotice("输入框已切换，已取消撤销")
            return
        }
        undoHideTimer?.invalidate()
        undoHideTimer = nil
        lastSelectionUndo = nil
        switch undo.operation {
        case .restoreComposing:
            if isTranslateMode {
                translateSourceBuffer = undo.originalText
                scheduleLiveTranslation(for: undo.originalText)
            } else if aiPromptDraft != nil {
                aiPromptDraft = undo.originalText
            } else {
                rawComposing = undo.originalText
                recomputeCandidates()
            }
        case .restoreDeleted:
            _ = insertFinalText(undo.originalText, checkPairing: false, recordTypingStats: false)
        case .removeInserted:
            performEdit {
                for _ in 0..<undo.currentText.count { self.textDocumentProxy.deleteBackward() }
            }
            invalidateHostContextSnapshot()
        case .replaceText:
            performEdit {
                for _ in 0..<undo.currentText.count { self.textDocumentProxy.deleteBackward() }
                self.textDocumentProxy.insertText(undo.originalText)
            }
            invalidateHostContextSnapshot()
        }
        if let selection = undo.selectionUndo {
            undoSelectionLearning(selection)
            recordTypingStatsIfAllowed { TypingStatsStore.shared.recordQuickUndo(context: $0) }
            if !selection.rawComposing.isEmpty, aiPromptDraft == nil, !isTranslateMode {
                rawComposing = selection.rawComposing
                lastCommittedWord = selection.prevLastCommittedWord
                recomputeCandidates()
            }
        }
        refreshUI()
    }
}
