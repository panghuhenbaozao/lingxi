import UIKit

extension KeyboardViewController {
    // MARK: - 拼音 / 英文 / 纠错处理核心

    func handleCharacterInput(_ ch: String, literal: Bool = false) {
        if let swipeCmd = KeyboardSwipeCommand.parse(ch) {
            executeSwipeCommand(swipeCmd)
            return
        }
        markUserKeystroke()
        syncInputPrivacyStateIfNeeded()
        lastSpaceTapTime = 0
        clearUndoBuffer()
        lastSelectionUndo = nil

        if isEnglishMode {
            let converted = SmartPunctuation.convert(ch, style: settings.punctuationStyle,
                beforeCursor: activeContextBeforeCursor, isEnglishMode: true, field: punctuationField,
                literal: literal, openDoubleQuote: &openDoubleQuote, openSingleQuote: &openSingleQuote)
            let styled = applyActiveStylishFont(converted)
            insertFinalText(styled, checkPairing: true)
            if ch.count == 1, let s = ch.unicodeScalars.first, CharacterSet.letters.contains(s),
               settings.stylishFontID == StylishFontStyle.normal.rawValue {
                englishComposing.append(ch)
                recomputeEnglishSuggestions()
            } else {
                englishComposing = ""
                updateIdleSuggestions()
            }
            if shiftState == .shifted {
                shiftState = .lowercase
                refreshCanvas()
            }
            autoCapitalizeIfNeeded()
            return
        }

        // 双拼 / 五笔下使用大写 `V` 启动工具模式、大写 `U` 启动拆字与笔画反查模式（不与小写 v/u 键冲突）
        if !isUsingT9Layout && settings.inputScheme != .quanpin && (ch == "V" || ch == "U") && rawComposing.isEmpty {
            rawComposing = ch
            recomputeCandidates()
            return
        }

        // 若前一次是滑行输入生成的待选词，继续敲普通字母前先保持自然衔接
        isLastInputFromGlide = false

        // 微软 / 搜狗 / 紫光双拼：分号键 `;` 作为韵母 ing 参与组合
        if !literal && !isUsingT9Layout && settings.inputScheme.usesSemicolonFinal && ch == ";" && !rawComposing.isEmpty &&
            !SmartCandidateHelper.isVToolQuery(rawComposing, scheme: settings.inputScheme) {
            rawComposing.append(";")
            recomputeCandidates()
            return
        }

        // 五笔 86 模式输入流（a-y 4码、四码唯一自动上屏、第5码顶字、空码重敲清空、z 临时拼音与反查）
        if !isUsingT9Layout && settings.inputScheme.isWubi && !rawComposing.hasPrefix("V") && !rawComposing.hasPrefix("U") {
            if ch.count == 1, let scalar = ch.unicodeScalars.first, scalar.isASCII, CharacterSet.letters.contains(scalar) {
                let lower = ch.lowercased()
                if rawComposing.hasPrefix("z") {
                    rawComposing.append(lower)
                    recomputeCandidates()
                    return
                }
                if rawComposing.isEmpty && lower == "z" {
                    rawComposing = "z"
                    recomputeCandidates()
                    return
                }
                if let firstChar = lower.first, firstChar >= "a" && firstChar <= "y" {
                    if wubiEmptyCode {
                        rawComposing = ""
                        wubiEmptyCode = false
                        wubiDisplayBuffer = nil
                    } else if rawComposing.count >= 4 {
                        // 第 5 码顶字：先把当前 4 码首候选上屏，再用新码开启下一字
                        if let top = currentCandidates.first {
                            commitCandidate(top)
                        } else {
                            clearAllComposing()
                        }
                    }
                    rawComposing.append(lower)
                    recomputeCandidates(allowWubiAutoCommit: true)
                    return
                }
            }
        }

        // 中文模式下输入字母进入拼音/双拼/V工具组合
        if ch.count == 1, let scalar = ch.unicodeScalars.first, CharacterSet.letters.contains(scalar) {
            rawComposing.append(ch.lowercased())
            recomputeCandidates()
            return
        }

        if !rawComposing.isEmpty {
            let isVToolHead = (settings.inputScheme == .quanpin && rawComposing.lowercased().hasPrefix("v"))
                || (settings.inputScheme != .quanpin && rawComposing.hasPrefix("V"))
            let isVToolBody = isVToolHead &&
                rawComposing.dropFirst().allSatisfy { $0.isNumber || "+-*/%^().=".contains($0) }
            if isDigitOrMath(ch),
               (isVToolBody || rawComposing.allSatisfy({ $0.isNumber || "+-*/%^().=".contains($0) })) {
                rawComposing.append(ch)
                recomputeCandidates()
                return
            }
            // 中英数零切换混输：全拼拼音串（>=2 字母）中直接敲数字（如 mingtian3dianjian -> 明天3点见）保持组合态
            if settings.inputScheme == .quanpin && !isUsingT9Layout && ch.count == 1 && ch.allSatisfy(\.isNumber) && !isVToolHead && rawComposing.count >= 2 && rawComposing.contains(where: \.isLetter) {
                rawComposing.append(ch)
                recomputeCandidates()
                return
            }
            if wubiEmptyCode {
                clearAllComposing()
            } else {
                ensureCandidatesFreshBeforeCommit()
                if let top = currentCandidates.first {
                    commitCandidate(top)
                } else {
                    commitRawIfNeeded()
                }
            }
        }

        let finalPunct = SmartPunctuation.convert(
            ch,
            style: settings.punctuationStyle,
            beforeCursor: activeContextBeforeCursor,
            smartQuotePairing: settings.smartQuotePairing,
            isEnglishMode: isEnglishMode,
            field: punctuationField,
            literal: literal,
            openDoubleQuote: &openDoubleQuote,
            openSingleQuote: &openSingleQuote
        )
        insertFinalText(finalPunct, checkPairing: true)
        updateIdleSuggestions()
    }

    private func isDigitOrMath(_ s: String) -> Bool {
        s.count == 1 && "0123456789+-*/%^().=".contains(s)
    }

    func handleSpaceTap() {
        markUserKeystroke()
        syncInputPrivacyStateIfNeeded()
        lastSelectionUndo = nil

        if !isEnglishMode && !rawComposing.isEmpty {
            let isBareVTool = (rawComposing.lowercased() == "v" && settings.inputScheme == .quanpin)
                || (rawComposing == "V" && settings.inputScheme != .quanpin)
            if isBareVTool, CustomWordStore.match(rawInput: rawComposing).isEmpty {
                clearAllComposing()
                switchToPanel(.clipboard)
                return
            }
            if wubiEmptyCode {
                clearAllComposing()
                refreshUI()
                return
            }
            ensureCandidatesFreshBeforeCommit()
            if let top = currentCandidates.first {
                commitCandidate(top)
            } else {
                commitRawIfNeeded()
            }
            return
        }
        // 英文空格确认纠错（默认关闭）：把明显拼错的英文整词改为词典正确拼写，可一键撤销。
        // 先像普通空格一样结束当前英文词（清空 englishComposing 与联想候选），避免纠错后继续打字把旧前缀接回去。
        let pendingEnglishWord = englishComposing
        englishComposing = ""
        currentCandidates = []
        if isEnglishMode, !pendingEnglishWord.isEmpty,
           applyEnglishSpaceCorrectionIfNeeded(typed: pendingEnglishWord) {
            lastSpaceTapTime = CACurrentMediaTime()
            return
        }

        if aiPromptDraft != nil && !isPrivateInputContext {
            clearUndoBuffer()
            insertFinalText(" ", checkPairing: false)
            refreshUI()
            return
        }

        if isTranslateMode && !isPrivateInputContext {
            // 实时翻译模式下按空格自然输入空格（不误断英文句子）；按回车「译·上屏」或点上方「上屏」提交译文
            if !translateSourceBuffer.isEmpty {
                clearUndoBuffer()
                insertFinalText(" ", checkPairing: false)
                refreshUI()
            }
            return
        }

        // 普通空格或双空格标点会改变宿主正文，使先前空闲候选的“撤销插入”后缀校验失效；
        // 先隐藏过期撤销入口，组合态候选提交仍由 commitCandidate 保留其专属撤销记录。
        clearUndoBuffer()
        let now = CACurrentMediaTime()
        if settings.doubleSpacePeriod,
           now - lastSpaceTapTime < 0.55,
           let replacement = SmartPunctuation.doubleSpaceReplacement(
               beforeCursor: textDocumentProxy.documentContextBeforeInput,
               style: settings.punctuationStyle, isEnglishMode: isEnglishMode, field: punctuationField) {
            lastSpaceTapTime = 0
            performEdit {
                self.textDocumentProxy.deleteBackward()
                self.textDocumentProxy.insertText(replacement)
            }
            // 同步本地快照，确保 autoCapitalizeIfNeeded 读到替换后的 ". " 而非旧文本。
            invalidateHostContextSnapshot()
            refreshHostContextSnapshot(includeSelection: false)
            autoCapitalizeIfNeeded()
            refreshUI()
            return
        }
        lastSpaceTapTime = now
        insertFinalText(" ", checkPairing: false)
        autoCapitalizeIfNeeded()
        refreshUI()
    }

    func handleReturnTap() {
        let now = CACurrentMediaTime()
        lastUserKeystrokeTime = now
        syncInputPrivacyStateIfNeeded()
        lastSpaceTapTime = 0
        lastSelectionUndo = nil
        // 回车会改变宿主正文或触发发送，先使空闲候选/上一轮插入的撤销入口失效。
        // 组合态提交若产生新上屏内容，会由 commitCandidate / insertFinalText 重新建立对应记录。
        clearUndoBuffer()

        if aiPromptDraft != nil && !isPrivateInputContext && rawComposing.isEmpty {
            handleToolbarAction(.sendAIPrompt)
            return
        }
        if !isEnglishMode && !rawComposing.isEmpty {
            commitRawIfNeeded()
            return
        }
        if isTranslateMode && !isPrivateInputContext && !translateSourceBuffer.isEmpty {
            if !translatePreviewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                commitTranslatedOutput()
            } else {
                triggerTranslation(immediately: true)
            }
            return
        }

        // 先快照 AI 润色差异，避免在发送临界路径上做磁盘 I/O 阻塞 "\n" 投递
        let aiOrigSnapshot = lastAIInsertedText
        let beforeSnapshot = (aiOrigSnapshot != nil)
            ? textDocumentProxy.documentContextBeforeInput?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        // 发送前彻底清净残留状态，并记录 lastReturnTapTime 供 textDidChange 防吞字保护窗使用
        lastReturnTapTime = now
        lastAIInsertedText = nil
        englishComposing = ""
        lastCommittedWord = nil
        currentCandidates = []
        isCandidatesExpanded = false
        pendingPhraseSegments.removeAll()
        openDoubleQuote = false
        openSingleQuote = false
        clearMarkedTextIfNeeded()

        // 回车 / 发送键永远直接投递给宿主输入框（微信发送、Safari 搜索、备忘录换行），绝不允许被翻译框或草稿拦截吞掉！
        performEdit {
            self.textDocumentProxy.insertText("\n")
        }
        invalidateHostContextSnapshot()
        refreshUI()
        autoCapitalizeIfNeeded()

        if !settings.incognitoModeEnabled, !isSecureField,
           let aiOrig = aiOrigSnapshot,
           let finalBefore = beforeSnapshot,
           !finalBefore.isEmpty, finalBefore != aiOrig, finalBefore.count <= 400 {
            DispatchQueue.global(qos: .utility).async {
                var cfg = AIConfig.load()
                guard cfg.autoDiffLearnEnabled else { return }
                AIAutoInsightService.learnFromUserEditDiff(aiOriginal: aiOrig, userFinal: finalBefore, into: &cfg.styleDNA)
                cfg.save()
            }
        }
    }

    func performBackspace(isRepeat: Bool = false) {
        markUserKeystroke()
        syncInputPrivacyStateIfNeeded()
        lastSpaceTapTime = 0
        if !rawComposing.isEmpty {
            lastSelectionUndo = nil
            // 若刚刚是滑行输入生成的整词，按一次退格直接清空整段滑行拼音（Gboard / 微信输入法同款手感）
            if isLastInputFromGlide {
                isLastInputFromGlide = false
                clearAllComposing()
                refreshUI()
                return
            }
            rawComposing.removeLast()
            // 若 T9 锁定音节已超过剩余数字长度，回退最后一个锁
            let lockedDigits = lockedT9Syllables.reduce(0) { $0 + PinyinSegmenter.t9Code(for: $1).count }
            if lockedDigits > rawComposing.replacingOccurrences(of: "'", with: "").count, !lockedT9Syllables.isEmpty {
                lockedT9Syllables.removeLast()
            }
            if rawComposing.isEmpty {
                clearAllComposing()
                refreshUI()
            } else {
                recomputeCandidates()
            }
            return
        }

        // 已上屏后按 ⌫：绝不把旧拼音重新拉回屏幕（避免“打出去的字还在、拼音又回来了”的干扰体验）。
        // 仅在静默后台撤回刚刚误学的词频记录，然后直接执行标准单字符退格删除。
        if !isRepeat, KeyboardInputPrivacyPolicy.allowsQuickUndoExecution(isPrivateInputContext: isPrivateInputContext),
           let selUndo = lastSelectionUndo, !selUndo.isExpired {
            lastSelectionUndo = nil
            // 私密上下文中绝不使用/撤销上一输入框留下的词库学习记录，也不记录快速撤销统计。
            if !isPrivateInputContext {
                recordTypingStatsIfAllowed { TypingStatsStore.shared.recordQuickUndo(context: $0) }
                if KeyboardInputPrivacyPolicy.allowsQuickUndoLearning(
                    isPrivateInputContext: isPrivateInputContext,
                    allowsPersonalLearningMutation: allowsPersonalLearningMutation
                ) {
                    recordHabitUndoLearn()
                    if let rec = selUndo.learnRecord {
                        engine?.userLexicon.undoLearn(rec)
                        learningQueue.async { AICognitiveMemoryDB.shared.undoVocabLearning(word: rec.word) }
                    }
                    if let extra = selUndo.extraLearnRecord {
                        engine?.userLexicon.undoLearn(extra)
                        learningQueue.async { AICognitiveMemoryDB.shared.undoVocabLearning(word: extra.word) }
                    }
                    if selUndo.learnRecord != nil || selUndo.extraLearnRecord != nil {
                        invalidateEngineAndCandidateCaches()
                    }
                }
            }
        }
        lastSelectionUndo = nil

        if let draft = aiPromptDraft, !isPrivateInputContext {
            if !draft.isEmpty {
                aiPromptDraft = String(draft.dropLast())
            }
            refreshUI()
            return
        }

        if isTranslateMode && !isPrivateInputContext && !translateSourceBuffer.isEmpty {
            translateSourceBuffer.removeLast()
            if translateSourceBuffer.isEmpty {
                cancelLiveTranslation()
                translatePreviewText = ""
                translateErrorText = nil
                refreshToolbar()
            } else {
                scheduleLiveTranslation(for: translateSourceBuffer)
            }
            return
        }

        let deletedCharForUndo: String? = {
            guard !isPrivateInputContext, !isRepeat else { return nil }
            let left: Character? = hostSnapshot.isValid
                ? hostSnapshot.beforeInput?.last
                : textDocumentProxy.documentContextBeforeInput?.last
            guard let left else { return nil }
            return String(left)
        }()
        clearUndoBuffer()
        if !englishComposing.isEmpty {
            englishComposing.removeLast()
            recomputeEnglishSuggestions()
        }
        pendingPhraseSegments.removeAll()
        lastCommittedWord = nil
        clearMarkedTextIfNeeded()
        recordHabitDelete()
        recordTypingStatsIfAllowed { TypingStatsStore.shared.recordDelete(count: 1, context: $0) }
        var pairedDelete = false
        performEdit {
            // 成对括号智能退格连删：先用本地快照检查前字是否为左括号/左引号，仅命中时才发 XPC 查右字，
            // 将普通退格的跨进程 XPC 次数降低 95% 以上！
            let cachedLeft: Character? = self.hostSnapshot.isValid
                ? self.hostSnapshot.beforeInput?.last
                : self.textDocumentProxy.documentContextBeforeInput?.last
            if !isRepeat,
               self.settings.autoPairPunctuation,
               let left = cachedLeft,
               "([{（「『《“‘\"'".contains(left),
               let right = self.textDocumentProxy.documentContextAfterInput?.first,
               PairedBracketHelper.isMatchingPair(left: left, right: right) {
                pairedDelete = true
                self.textDocumentProxy.adjustTextPosition(byCharacterOffset: 1)
                self.textDocumentProxy.deleteBackward()
                self.textDocumentProxy.deleteBackward()
            } else {
                self.textDocumentProxy.deleteBackward()
            }
        }
        // 普通单字符退格也进入撤销历史（成对括号连删与私密上下文除外），
        // 记录须在删除后的快照更新前完成，以便撤销时校验光标前文本仍是删除后的结果。
        if !pairedDelete, let deleted = deletedCharForUndo {
            setUndoBuffer(text: deleted, title: "恢复删除", deletedCount: 1)
        }
        if hostSnapshot.isValid, let cur = hostSnapshot.beforeInput, !cur.isEmpty {
            hostSnapshot.beforeInput = String(cur.dropLast())
            hostSnapshot.selectedText = nil
        } else {
            invalidateHostContextSnapshot()
        }
        if englishComposing.isEmpty && !currentCandidates.isEmpty {
            currentCandidates = []
            refreshToolbar()
        }
        autoCapitalizeIfNeeded()
        syncSmartQuoteStateFromHost()
    }

    func performSwipeDelete() {
        syncInputPrivacyStateIfNeeded()
        let privateContext = isPrivateInputContext
        lastSelectionUndo = nil

        if !rawComposing.isEmpty {
            let cleared = rawComposing
            clearAllComposing()
            if privateContext {
                clearUndoBuffer()
            } else {
                setUndoBuffer(text: cleared, wasComposing: true, title: "恢复拼音")
            }
            refreshUI()
            return
        }

        if let draft = aiPromptDraft, !draft.isEmpty {
            // AI 草稿、面板搜索词与翻译源文本都只在键盘内部，从未写入宿主正文，必须按草稿类型记录。
            if privateContext {
                clearUndoBuffer()
            } else {
                setUndoBuffer(text: draft, wasComposing: true, title: panelSearchTarget != nil ? "恢复搜索词" : "恢复 AI 草稿")
            }
            aiPromptDraft = ""
            refreshToolbar()
            return
        }

        if isTranslateMode && !translateSourceBuffer.isEmpty {
            if privateContext {
                clearUndoBuffer()
            } else {
                setUndoBuffer(text: translateSourceBuffer, wasComposing: true, title: "恢复翻译原文")
            }
            cancelLiveTranslation()
            translateSourceBuffer = ""
            translatePreviewText = ""
            translateErrorText = nil
            refreshToolbar()
            return
        }

        englishComposing = ""
        guard let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty else { return }
        let boundaries: Set<Character> = ["\n", "。", "，", "？", "！", ".", ",", "?", "!", " "]
        var count = 0
        var deletedReversed: [Character] = []
        for ch in before.reversed() {
            if count > 0 && boundaries.contains(ch) { break }
            if !privateContext { deletedReversed.append(ch) }
            count += 1
            if count >= 16 { break }
        }
        recordTypingStatsIfAllowed { TypingStatsStore.shared.recordDelete(count: count, context: $0) }
        if privateContext {
            // 密码框/无痕模式仍按预期删除，但绝不把被删正文写入撤销缓冲。
            clearUndoBuffer()
        } else {
            let deleted = String(deletedReversed.reversed())
            setUndoBuffer(text: deleted, title: "恢复删除", deletedCount: count)
        }
        performEdit {
            for _ in 0..<count {
                self.textDocumentProxy.deleteBackward()
            }
        }
        invalidateHostContextSnapshot()
        syncSmartQuoteStateFromHost()
        refreshToolbar()
    }

    func clearAllComposing(clearMarkedInHost: Bool = true) {
        invalidateCandidateComputation(preservingCandidatePriority: false)
        if clearMarkedInHost {
            clearMarkedTextIfNeeded()
        }
        composition.clearComposing()
    }

    private func clearMarkedTextIfNeeded() {
        guard hasActiveMarkedText else { return }
        hasActiveMarkedText = false
        activeMarkedTextLength = 0
        performEdit {
            self.textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            self.textDocumentProxy.unmarkText()
        }
    }

    func recomputeEnglishSuggestions() {
        guard !englishComposing.isEmpty else {
            updateIdleSuggestions()
            return
        }
        let kbType = cachedKeyboardType
        let contextBefore = activeContextBeforeCursor
        var cands = SmartCandidateHelper.contextCompletions(
            beforeCursor: contextBefore,
            isEmailField: kbType == .emailAddress,
            isURLField: kbType == .URL || kbType == .webSearch,
            englishPrefix: englishComposing
        )
        var seen = Set(cands.map(\.word))
        if let engine {
            for (idx, w) in engine.queryEnglish(prefix: englishComposing, limit: 8).enumerated()
            where seen.insert(w).inserted {
                cands.append(PinyinCandidate(
                    word: w,
                    py: "",
                    lp: Double(-idx),
                    consumed: englishComposing.count,
                    isExact: false,
                    source: .englishDirect
                ))
            }
        }
        currentCandidates = cands
        if isCandidatesExpanded {
            mountSubpanelIfNeeded(expandedCandidates)
            expandedCandidates.update(candidates: currentCandidates)
        }
        refreshToolbar()
    }

    func ensureCandidatesFreshBeforeCommit() {
        guard candidateComputeTask != nil, !rawComposing.isEmpty else { return }
        // 提交前同步重算：先把待发布任务摘掉但不取消，让它在后台把当前输入扫进引擎 LRU 缓存；
        // 主线程的同步查询会在 engineLock 上等它完成后直接命中缓存，避免「先取消后台扫描、主线程再重扫一遍」。
        let pending = candidateComputeTask
        candidateComputeTask = nil
        recomputeCandidates(allowWubiAutoCommit: false, forceSynchronous: true)
        pending?.cancel()
    }

    func invalidateEngineAndCandidateCaches() {
        engine?.invalidateCache()
        if let candidateService {
            Task { await candidateService.invalidateCache() }
        }
    }

    func invalidateCandidateComputation(preservingCandidatePriority: Bool) {
        let previousGeneration = candidateGeneration
        candidateComputeTask?.cancel()
        candidateComputeTask = nil
        candidateGeneration &+= 1
        candidatePriorityState.advance(
            from: previousGeneration,
            to: candidateGeneration,
            preserving: preservingCandidatePriority
        )
    }

    /// 把一次异步候选查询提交给 CandidateService，并带着代际/宿主/输入快照校验发布结果。
    /// T9 短输入与 26 键长输入共用同一套发布守卫，避免两处复制粘贴出现漂移。
    private func launchAsyncCandidates(
        request req: CandidateRequest,
        expectedGen: UInt64,
        rawSnap: String,
        lockedSnap: [String],
        expectedHostFieldGen: UInt64,
        hostFieldSnap: KeyboardHostFieldSnapshot,
        requestedExpanded: Bool,
        isT9: Bool
    ) {
        guard let service = candidateService, let engine = self.engine else { return }
        // 后台 actor 捕获 service/engine 强引用是必要的：控制器被释放时仍让扫描跑完并入 LRU 缓存，下一次键盘唤起直接命中。
        candidateComputeTask = Task { [weak self] in
            let res = await service.compute(req, generation: expectedGen)
            await MainActor.run { [weak self] in
                guard let self,
                      !Task.isCancelled,
                      self.canPublishAsyncCandidates(
                          expectedGeneration: expectedGen,
                          expectedHostFieldGeneration: expectedHostFieldGen,
                          expectedHostField: hostFieldSnap
                      ),
                      self.rawComposing == rawSnap,
                      self.isUsingT9Layout == isT9,
                      self.lockedT9Syllables == lockedSnap,
                      self.settings.inputScheme == req.scheme,
                      CandidateQueryPolicy.shouldPublishAsyncResult(
                          requestedExpanded: requestedExpanded,
                          currentExpanded: self.isCandidatesExpanded
                      ) else {
                    return
                }
                self.candidateComputeTask = nil
                guard let res else { return }
                if isT9 {
                    self.currentTokens = res.tokens
                    self.t9LeftSyllables = res.leftSyllables
                    self.currentCorrectedHint = nil
                    let asyncMerged = self.mergeT9EmojiExtras(into: res.candidates, raw: rawSnap, settings: req.settings)
                    self.applyCandidateResult(
                        self.candidatePriorityState.applying(to: asyncMerged, generation: expectedGen),
                        settings: req.settings
                    )
                } else {
                    self.currentTokens = res.tokens
                    self.currentCorrectedHint = res.correctedHint
                    let asyncMerged = self.mergePinyinExtras(
                        base: res.candidates,
                        raw: rawSnap,
                        isVTool: false,
                        settings: req.settings,
                        engine: engine
                    )
                    let publishedCandidates = self.candidatePriorityState.applying(
                        to: asyncMerged,
                        generation: expectedGen
                    )
                    self.applyCandidateResult(publishedCandidates, settings: req.settings)
                }
            }
        }
    }

    func recomputeCandidates(
        allowWubiAutoCommit: Bool = false,
        forceSynchronous: Bool = false,
        preserveCandidatePriority: Bool = false
    ) {
        let perfToken = Perf.begin("candidate.compute")
        defer { Perf.end(perfToken) }
        invalidateCandidateComputation(preservingCandidatePriority: preserveCandidatePriority)

        // 每次输入或退格重算候选时，必须退出音节局部回改态，避免旧句缓存污染新候选选词
        editingSyllableIndex = nil
        savedSentenceCandidatesBeforeEdit = []
        guard !rawComposing.isEmpty else {
            wubiEmptyCode = false
            wubiDisplayBuffer = nil
            uModeDisplayBuffer = nil
            updateIdleSuggestions()
            return
        }
        guard let engine else {
            currentTokens = []
            currentCorrectedHint = nil
            wubiEmptyCode = false
            wubiDisplayBuffer = nil
            uModeDisplayBuffer = nil
            currentCandidates = [PinyinCandidate(word: rawComposing, py: "", lp: 0, consumed: rawComposing.count, isExact: false, source: .englishDirect)]
            refreshUI()
            return
        }

        let contextBefore = activeContextBeforeCursor
        var merged: [PinyinCandidate]
        wubiEmptyCode = false
        wubiDisplayBuffer = nil
        uModeDisplayBuffer = nil

        if !isUsingT9Layout && SmartCandidateHelper.isUToolQuery(rawComposing, scheme: settings.inputScheme) {
            let uRes = engine.queryUMode(raw: rawComposing, limit: 36)
            currentTokens = []
            currentCorrectedHint = nil
            uModeDisplayBuffer = uRes.displayBuffer
            merged = uRes.candidates
            let hadUModeHits = !merged.isEmpty
            // 修复「点 u 不显示字母 / 输 u 开头英文无候选」Bug：
            // 始终保留原文与英文前缀直出候选（如 u / ui / url / user / update），同时完整保留拆字/笔画命中置顶！
            var seenU = Set(merged.map(\.word))
            if seenU.insert(rawComposing).inserted {
                merged.insert(
                    PinyinCandidate(
                        word: rawComposing,
                        py: "",
                        lp: hadUModeHits ? -5.0 : 0.0,
                        consumed: rawComposing.count,
                        isExact: true,
                        source: .englishDirect
                    ),
                    at: hadUModeHits ? min(1, merged.count) : 0
                )
            }
            if settings.smartEnglishCandidate {
                for (idx, ew) in engine.queryEnglish(prefix: rawComposing, limit: 6).enumerated()
                where seenU.insert(ew).inserted {
                    merged.append(PinyinCandidate(
                        word: ew,
                        py: "",
                        lp: -2.0 - Double(idx) * 0.1,
                        consumed: rawComposing.count,
                        isExact: ew.lowercased() == rawComposing.lowercased(),
                        source: .englishDirect
                    ))
                }
            }
        } else if isUsingT9Layout {
            // T9 短输入治理：以前只有 >= 8 键才异步，2~3 键就会在主线程同步扫完整 t9_abbr 桶（'99' 桶 7,689 行）。
            // 现在只要有候选服务、非密码/无痕上下文、非强制同步，就从 1 键起全部走 CandidateService 后台线程；
            // 缓存命中时 actor 内直接返回（不走 SQLite），首次查询也不阻塞按键帧。
            let shouldComputeAsync = CandidateQueryPolicy.shouldComputeT9Async(
                digitCount: rawComposing.filter(\.isNumber).count,
                forceSynchronous: forceSynchronous,
                hasService: candidateService != nil && engine != nil,
                allowsAsyncComputation: KeyboardInputPrivacyPolicy.allowsAsyncCandidateComputation(isPrivateInputContext: isPrivateInputContext)
            )
            if shouldComputeAsync {
                let expectedGen = candidateGeneration
                let rawSnap = rawComposing
                let settingsSnap = settings
                let lockedSnap = lockedT9Syllables
                let requestedExpanded = isCandidatesExpanded
                let hostFieldSnap = currentHostFieldSnapshot
                let expectedHostFieldGen = syncHostFieldGeneration(snapshot: hostFieldSnap)
                let req = CandidateRequest(
                    raw: rawSnap,
                    scheme: settingsSnap.inputScheme,
                    isT9: true,
                    lockedT9Syllables: lockedSnap,
                    contextBeforeCursor: contextBefore,
                    settings: settingsSnap,
                    limit: CandidateQueryPolicy.limit(isExpanded: isCandidatesExpanded)
                )
                // 先清掉上一位数字或空闲联想留下的旧候选，避免把上一串数字的词当成当前候选误点；
                // 组词条仍显示 rawComposing，异步结果通常在一帧内发布并整表替换。
                currentCandidates = []
                currentTokens = []
                t9LeftSyllables = []
                launchAsyncCandidates(
                    request: req,
                    expectedGen: expectedGen,
                    rawSnap: rawSnap,
                    lockedSnap: lockedSnap,
                    expectedHostFieldGen: expectedHostFieldGen,
                    hostFieldSnap: hostFieldSnap,
                    requestedExpanded: requestedExpanded,
                    isT9: true
                )
                syncInlineMarkedTextIfEnabled()
                refreshToolbar()
                return
            }

            let res = engine.queryT9(
                digits: rawComposing,
                lockedSyllables: lockedT9Syllables,
                settings: settings,
                contextBeforeCursor: contextBefore,
                limit: CandidateQueryPolicy.limit(isExpanded: isCandidatesExpanded)
            )
            currentTokens = res.tokens
            t9LeftSyllables = res.leftSyllables
            currentCorrectedHint = nil
            merged = mergeT9EmojiExtras(into: res.candidates, raw: rawComposing, settings: settings)
        } else if settings.inputScheme.isWubi && !rawComposing.hasPrefix("V") {
            let res = engine.queryWubi(
                raw: rawComposing,
                settings: settings,
                contextBeforeCursor: contextBefore,
                limit: 36
            )
            currentTokens = []
            currentCorrectedHint = nil
            wubiEmptyCode = res.isEmptyCode
            wubiDisplayBuffer = res.displayBuffer
            merged = res.candidates

            if allowWubiAutoCommit && res.isUnique4 && settings.wubiAutoCommitUnique4, let only = merged.first {
                currentCandidates = merged
                commitCandidate(only)
                return
            }

            // 五笔下同样支持自定义短语与首位候选 Emoji 推荐
            if !res.isTempPinyin {
                let customMatches = CustomWordStore.match(rawInput: rawComposing)
                for (idx, entry) in customMatches.enumerated() {
                    let cand = PinyinCandidate(word: entry.expandedWord, py: "", lp: 15.0 - Double(idx) * 0.1, consumed: rawComposing.count, isExact: true, source: .smartHelper)
                    if !merged.contains(where: { $0.word == cand.word }) {
                        merged.insert(cand, at: idx)
                    }
                }
            }
            if settings.emojiSuggestionEnabled, let topWord = merged.first?.word {
                var existing = Set(merged.map(\.word))
                var insertAt = min(4, merged.count)
                for rec in EmojiCatalog.recommendForTopCandidate(topWord) where existing.insert(rec.word).inserted {
                    merged.insert(
                        PinyinCandidate(word: rec.word, py: "", lp: -4.0, consumed: rawComposing.count, isExact: false, source: .smartHelper),
                        at: min(insertAt, merged.count)
                    )
                    insertAt += 1
                }
            }
        } else {
            let isVTool = SmartCandidateHelper.isVToolQuery(rawComposing, scheme: settings.inputScheme)
            if !isVTool, CandidateQueryPolicy.shouldComputePinyinAsync(
                length: rawComposing.count,
                forceSynchronous: forceSynchronous,
                hasService: candidateService != nil && engine != nil,
                allowsAsyncComputation: KeyboardInputPrivacyPolicy.allowsAsyncCandidateComputation(isPrivateInputContext: isPrivateInputContext)
            ) {
                let expectedGen = candidateGeneration
                let rawSnap = rawComposing
                let settingsSnap = settings
                let requestedExpanded = isCandidatesExpanded
                let hostFieldSnap = currentHostFieldSnapshot
                let expectedHostFieldGen = syncHostFieldGeneration(snapshot: hostFieldSnap)
                let req = CandidateRequest(
                    raw: rawSnap,
                    scheme: settingsSnap.inputScheme,
                    isT9: false,
                    lockedT9Syllables: [],
                    contextBeforeCursor: contextBefore,
                    settings: settingsSnap,
                    limit: CandidateQueryPolicy.limit(isExpanded: isCandidatesExpanded)
                )
                launchAsyncCandidates(
                    request: req,
                    expectedGen: expectedGen,
                    rawSnap: rawSnap,
                    lockedSnap: [],
                    expectedHostFieldGen: expectedHostFieldGen,
                    hostFieldSnap: hostFieldSnap,
                    requestedExpanded: requestedExpanded,
                    isT9: false
                )
                syncInlineMarkedTextIfEnabled()
                refreshToolbar()
                return
            }

            let baseCandidates: [PinyinCandidate]
            if isVTool {
                currentTokens = []
                currentCorrectedHint = nil
                baseCandidates = []
            } else {
                let res = engine.query(raw: rawComposing, settings: settings, contextBeforeCursor: contextBefore, limit: CandidateQueryPolicy.limit(isExpanded: isCandidatesExpanded))
                currentTokens = res.tokens
                currentCorrectedHint = res.correctedHint
                baseCandidates = res.candidates
            }
            merged = mergePinyinExtras(
                base: baseCandidates,
                raw: rawComposing,
                isVTool: isVTool,
                settings: settings,
                engine: engine
            )
        }
        let prioritized = candidatePriorityState.applying(to: merged, generation: candidateGeneration)
        applyCandidateResult(prioritized, settings: settings)
    }

    private func mergeT9EmojiExtras(into candidates: [PinyinCandidate], raw: String, settings: LingxiSettings) -> [PinyinCandidate] {
        var merged = candidates
        // 九宫格 Emoji 推荐温和排在第 5 位（index 4），绝不挤占前 4 个核心中文候选词位！
        if settings.emojiSuggestionEnabled, let topWord = merged.first?.word {
            var existing = Set(merged.map(\.word))
            var insertAt = min(4, merged.count)
            for rec in EmojiCatalog.recommendForTopCandidate(topWord) where existing.insert(rec.word).inserted {
                merged.insert(
                    PinyinCandidate(word: rec.word, py: "", lp: -4.0, consumed: raw.count, isExact: false, source: .smartHelper),
                    at: min(insertAt, merged.count)
                )
                insertAt += 1
            }
        }
        return merged
    }

    private func mergePinyinExtras(
        base: [PinyinCandidate],
        raw: String,
        isVTool: Bool,
        settings: LingxiSettings,
        engine: PinyinEngine
    ) -> [PinyinCandidate] {
        var merged = base
        let enWords = (settings.smartEnglishCandidate && !isVTool) ? engine.queryEnglish(prefix: raw, limit: 4) : []
        let helperCands = SmartCandidateHelper.extraCandidates(
            forRawInput: raw,
            settings: settings,
            consumedLength: raw.count,
            englishWords: enWords,
            topChineseWord: merged.first?.word,
            isSecureField: isSecureField
        )
        var existingWords = Set(merged.map(\.word))
        var frontInsertIndex = 0
        // 保护前 4 个核心中文候选词位不被表情/日期打乱，体验看齐微信输入法
        var emojiInsertIndex = min(4, merged.count)
        for hc in helperCands where existingWords.insert(hc.word).inserted {
            if hc.source == .smartHelper && hc.lp > 0 {
                merged.insert(hc, at: frontInsertIndex)
                frontInsertIndex += 1
                emojiInsertIndex = min(frontInsertIndex + 4, merged.count)
            } else if hc.source == .smartHelper {
                let idx = min(emojiInsertIndex, merged.count)
                merged.insert(hc, at: idx)
                emojiInsertIndex += 1
            } else {
                merged.append(hc)
            }
        }

        let isBareVTool = (raw.lowercased() == "v" && settings.inputScheme == .quanpin)
            || (raw == "V" && settings.inputScheme != .quanpin)
        if isBareVTool && frontInsertIndex == 0 {
            let toolboxHint = PinyinCandidate(
                word: "🧰 打开百宝箱（空格）",
                py: "",
                lp: 20.0,
                consumed: 1,
                isExact: true,
                source: .smartHelper
            )
            merged.insert(toolboxHint, at: 0)
        }
        return merged
    }

    private func applyCandidateResult(_ candidates: [PinyinCandidate], settings: LingxiSettings) {
        let finalList: [PinyinCandidate]
        // 若开启繁体中文输出，保持英文/数字/符号不变，对中文候选实时转为繁体（保留五笔编码提示）
        if settings.traditionalChineseEnabled {
            finalList = candidates.map { c in
                let converted = (c.source == .englishDirect) ? c.word : ChineseScriptConverter.toTraditional(c.word, variant: settings.traditionalVariant)
                return PinyinCandidate(
                    word: converted,
                    py: c.py,
                    lp: c.lp,
                    consumed: c.consumed,
                    isExact: c.isExact,
                    source: c.source,
                    codeHint: c.codeHint
                )
            }
        } else {
            finalList = candidates
        }

        currentCandidates = finalList
        // 关键零延迟优化：折叠态绝不重建隐藏的展开网格（此前每按一键都在后台重排上百个隐藏按钮！）
        syncExpandedCandidatesIfVisible()
        syncInlineMarkedTextIfEnabled()
        refreshUI()
    }

    func syncExpandedCandidatesIfVisible() {
        guard isCandidatesExpanded else { return }
        mountSubpanelIfNeeded(expandedCandidates)
        let sylLabels: [String] = currentTokens.count >= 2
            ? currentTokens.map { $0.lockedSyllable ?? $0.text }
            : []
        expandedCandidates.update(
            candidates: currentCandidates,
            syllables: sylLabels,
            activeSyllableIndex: editingSyllableIndex
        )
    }

    private func syncInlineMarkedTextIfEnabled() {
        guard settings.inlineComposingEnabled, aiPromptDraft == nil, !isTranslateMode, !isEnglishMode else {
            clearMarkedTextIfNeeded()
            return
        }
        let marked: String
        if candidateComputeTask != nil {
            marked = rawComposing
        } else {
            marked = currentCorrectedHint ?? (currentTokens.isEmpty ? rawComposing : PinyinSegmenter.displayPinyin(for: currentTokens))
        }
        guard !marked.isEmpty else {
            clearMarkedTextIfNeeded()
            return
        }
        hasActiveMarkedText = true
        activeMarkedTextLength = marked.count
        performEdit {
            self.textDocumentProxy.setMarkedText(marked, selectedRange: NSRange(location: marked.utf16.count, length: 0))
        }
    }

    func selectCandidate(at index: Int) {
        guard currentCandidates.indices.contains(index) else { return }
        let tappedCandidate = currentCandidates[index]
        let tappedRank = index
        if candidateComputeTask != nil && !rawComposing.isEmpty {
            let glidePriority = candidatePriorityState.generation == candidateGeneration
                ? candidatePriorityState.candidates
                : []
            let pending = candidateComputeTask
            candidateComputeTask = nil
            recomputeCandidates(
                allowWubiAutoCommit: false,
                forceSynchronous: true,
                preserveCandidatePriority: true
            )
            pending?.cancel()
            let selectableCandidates = currentCandidates + glidePriority
            guard let refreshedCandidate = CandidateSelection.resolve(tappedCandidate, in: selectableCandidates) else {
                refreshUI()
                return
            }
            let refreshedRank = currentCandidates.firstIndex {
                $0.word == refreshedCandidate.word && $0.py == refreshedCandidate.py && $0.source == refreshedCandidate.source
            } ?? tappedRank
            selectCandidate(refreshedCandidate, candidateRank: refreshedRank)
            return
        }
        selectCandidate(tappedCandidate, candidateRank: tappedRank)
    }

    private func selectCandidate(_ cand: PinyinCandidate, candidateRank index: Int) {
        markUserKeystroke()
        syncInputPrivacyStateIfNeeded()
        lastSpaceTapTime = 0
        // 选词反馈：一次按键级震动 + 一声音效即可，不再叠加 triggerCursorTick（双震会粘连）。
        feedback.triggerKeyFeedback(tone: .letter, settings: settings, hasFullAccess: hasFullAccess)
        feedback.triggerCursorSound(settings: settings)
        clearUndoBuffer()
        if rawComposing.count >= 2 && VModeToolEngine.isPasswordQuery(String(rawComposing.dropFirst())) {
            skipNextDraftCapture = true
        }
        speakSelectedCandidateIfEnabled(cand.word)

        // 点击拼音条音节「免退格局部换字」：把选中的同音单字直接拼回整句第 idx 位并恢复整句首位！
        if let editIdx = editingSyllableIndex, !savedSentenceCandidatesBeforeEdit.isEmpty {
            let baseList = savedSentenceCandidatesBeforeEdit
            editingSyllableIndex = nil
            savedSentenceCandidatesBeforeEdit = []
            if let baseSent = baseList.first {
                var chars = Array(baseSent.word)
                if editIdx >= 0 && editIdx < chars.count, let newCh = cand.word.first {
                    chars[editIdx] = newCh
                    let patchedWord = String(chars)
                    let patchedCand = PinyinCandidate(
                        word: patchedWord,
                        py: baseSent.py,
                        lp: baseSent.lp + 2.0,
                        consumed: baseSent.consumed,
                        isExact: true,
                        source: baseSent.source
                    )
                    var merged = [patchedCand] + baseList.filter { $0.word != patchedWord }
                    if merged.isEmpty { merged = [patchedCand] }
                    candidatePriorityState.replace(with: merged, generation: candidateGeneration)
                    currentCandidates = merged
                    isCandidatesExpanded = false
                    refreshUI()
                    return
                }
            }
        }

        // 英文模式下点选补全词或滑行替换词，替换掉已输入的前缀或刚滑行上屏的词
        if isEnglishMode && cand.source == .englishDirect {
            let expectedPrefix: String
            if !englishComposing.isEmpty {
                expectedPrefix = englishComposing
            } else if let glideUndo = lastSelectionUndo, glideUndo.rawComposing.isEmpty, !glideUndo.committedText.isEmpty {
                expectedPrefix = glideUndo.committedText
            } else {
                expectedPrefix = ""
            }
            if !expectedPrefix.isEmpty {
                let prevWord = lastSelectionUndo?.prevLastCommittedWord
                englishComposing = ""
                currentCandidates = []
                let kbType = textDocumentProxy.keyboardType ?? .default
                let suppressSpace = (kbType == .emailAddress || kbType == .URL || kbType == .webSearch || cand.word.contains("."))
                let trailing = suppressSpace ? "" : " "
                let replacement = cand.word + trailing
                if !isPrivateInputContext, aiPromptDraft != nil {
                    var d = aiPromptDraft ?? ""
                    let del = InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: expectedPrefix, documentBeforeInput: d)
                    if del > 0 { d.removeLast(del) }
                    aiPromptDraft = d + replacement
                    refreshUI()
                } else if !isPrivateInputContext, isTranslateMode {
                    let del = InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: expectedPrefix, documentBeforeInput: translateSourceBuffer)
                    if del > 0 { translateSourceBuffer.removeLast(del) }
                    appendToTranslateSource(replacement)
                } else {
                    let safeDeleteLen = InputStabilityGuard.safeEnglishReplacementDeleteLength(
                        expectedPrefix: expectedPrefix,
                        documentBeforeInput: textDocumentProxy.documentContextBeforeInput
                    )
                    performEdit {
                        for _ in 0..<safeDeleteLen {
                            self.textDocumentProxy.deleteBackward()
                        }
                        self.textDocumentProxy.insertText(replacement)
                    }
                    invalidateHostContextSnapshot()
                    let netChars = max(0, replacement.count - safeDeleteLen)
                    if netChars > 0 {
                        recordTypingStatsIfAllowed {
                            TypingStatsStore.shared.recordCommit(text: String(replacement.suffix(netChars)), context: $0)
                        }
                    }
                    if !KeyboardInputPrivacyPolicy.allowsSelectionUndoCreation(isPrivateInputContext: isPrivateInputContext) {
                        lastSelectionUndo = nil
                    } else {
                        lastSelectionUndo = SelectionUndoRecord(
                            committedText: replacement,
                            rawComposing: "",
                            prevLastCommittedWord: prevWord,
                            inTranslateBuffer: false,
                            learnRecord: nil,
                            extraLearnRecord: nil
                        )
                    }
                    refreshToolbar()
                }
                return
            }
        }

        commitCandidate(cand, candidateRank: index)
    }

    func commitCandidate(_ cand: PinyinCandidate, candidateRank: Int? = 0) {
        syncInputPrivacyStateIfNeeded()
        isCandidatesExpanded = false
        editingSyllableIndex = nil
        savedSentenceCandidatesBeforeEdit = []
        clearUndoBuffer()
        let isBareVTool = (rawComposing.lowercased() == "v" && settings.inputScheme == .quanpin)
            || (rawComposing == "V" && settings.inputScheme != .quanpin)
        if cand.source == .smartHelper && isBareVTool && cand.word.contains("百宝箱") {
            clearAllComposing()
            switchToPanel(.clipboard)
            return
        }
        if let rank = candidateRank, cand.source != .smartHelper {
            recordTypingStatsIfAllowed { TypingStatsStore.shared.recordCandidateRank(rank, context: $0) }
        }

        let prevRaw = rawComposing
        let wasInTranslate = isTranslateMode
        let prevWord = lastCommittedWord
        let outputWord = (settings.traditionalChineseEnabled && cand.source != .englishDirect)
            ? ChineseScriptConverter.toTraditional(cand.word, variant: settings.traditionalVariant)
            : cand.word
        // 关键防吞字优化：当直接上屏到宿主输入框时，绝不先发 setMarkedText("") + unmarkText() 再 insertText（3次异步XPC易丢字），
        // 而是由 insertText 单次原子替换并取消 markedText；仅重定向到 AI 草稿/翻译框时才单独清理宿主 markedText。
        let replacingMarkedLen: Int
        if aiPromptDraft == nil && !isTranslateMode {
            replacingMarkedLen = hasActiveMarkedText ? activeMarkedTextLength : 0
            hasActiveMarkedText = false
            activeMarkedTextLength = 0
        } else {
            replacingMarkedLen = 0
            clearMarkedTextIfNeeded()
        }
        if isLastInputFromGlide {
            recordTypingStatsIfAllowed { TypingStatsStore.shared.recordGlideWord(context: $0) }
            recordHabitGlideWord()
        }
        if currentCorrectedHint != nil {
            recordTypingStatsIfAllowed { TypingStatsStore.shared.recordCorrection(context: $0) }
            recordHabitTypoCorrection()
        }
        if allowsTypingHabitTracking && settings.inputScheme == .quanpin && !prevRaw.isEmpty && !cand.py.isEmpty {
            let detected = TypingHabitTracker.detectPinyinConfusions(rawInput: prevRaw, resolvedPinyin: cand.py)
            recordHabitConfusions(detected)
        }
        let actualInserted = insertFinalText(outputWord, checkPairing: false, replacingMarkedLength: replacingMarkedLen)

        // 若用户选择了带 Emoji 的推荐候选（如「今天好开心😊」或独立「😊」），同步记入 RecentEmojiStore
        if cand.source == .smartHelper {
            if isBareVTool || rawComposing.lowercased().hasPrefix("v") {
                recordHabitVMode()
            }
            for character in cand.word where character.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) {
                if !settings.incognitoModeEnabled && !isSecureField {
                    RecentEmojiStore.record(String(character), isSecureField: isSecureField)
                }
                recordHabitEmojiPick()
                break
            }
        }

        var learnedRecord: UserLearnRecord?
        var combinedLearnRecord: UserLearnRecord?
        let allowPrivacyLearning = allowsPersonalLearning
        if allowPrivacyLearning && cand.source != .wubi, !cand.py.isEmpty {
            let recordBigram = settings.bigramPredictionEnabled && prevWord != nil && (rawComposing.isEmpty || pendingPhraseSegments.isEmpty)
            let prevForRecord = recordBigram ? prevWord : nil
            learnedRecord = engine?.userLexicon.learn(word: cand.word, py: cand.py, prevWord: prevForRecord, isSecureField: isSecureField)
            if let prevForRecord {
                engine?.userLexicon.learnBigram(prev: prevForRecord, next: cand.word, isSecureField: isSecureField)
            }
            if learnedRecord != nil {
                invalidateEngineAndCandidateCaches()
                let learnedWord = cand.word
                let learnedPy = cand.py
                learningQueue.async {
                    AICognitiveMemoryDB.shared.recordVocabLearning(word: learnedWord, pinyin: learnedPy)
                }
            }
            pendingPhraseSegments.append((cand.word, cand.py))
        }
        lastCommittedWord = isPrivateInputContext ? nil : cand.word

        let consumed = min(cand.consumed, rawComposing.count)
        if consumed > 0 && consumed < rawComposing.count {
            lastSelectionUndo = nil
            rawComposing.removeFirst(consumed)
            if rawComposing.hasPrefix("'") { rawComposing.removeFirst() }
            lockedT9Syllables.removeAll()
            recomputeCandidates()
        } else {
            candidateComputeTask?.cancel()
            candidateComputeTask = nil
            candidateGeneration &+= 1
            rawComposing = ""
            lockedT9Syllables.removeAll()
            t9LeftSyllables.removeAll()
            let wasCorrected = (currentCorrectedHint != nil)
            currentTokens = []
            currentCorrectedHint = nil
            wubiEmptyCode = false
            wubiDisplayBuffer = nil
            uModeDisplayBuffer = nil
            isLastInputFromGlide = false
            if allowPrivacyLearning && cand.source != .wubi && pendingPhraseSegments.count >= 2 {
                let combinedWord = pendingPhraseSegments.map(\.word).joined()
                let combinedPy = pendingPhraseSegments.map(\.py).joined(separator: "'")
                // 对齐 WowType COMPOSED_WORD_MAX_CHARS = 4：仅将 4 字以内分段拼出的新词（人名/术语/成语）收入自造词库
                if combinedWord.count <= 4 {
                    combinedLearnRecord = engine?.userLexicon.learn(word: combinedWord, py: combinedPy, isSecureField: isSecureField)
                    invalidateEngineAndCandidateCaches()
                    learningQueue.async {
                        AICognitiveMemoryDB.shared.recordVocabLearning(word: combinedWord, pinyin: combinedPy)
                    }
                }
            }
            pendingPhraseSegments.removeAll()
            if !prevRaw.isEmpty && aiPromptDraft == nil &&
                KeyboardInputPrivacyPolicy.allowsSelectionUndoCreation(isPrivateInputContext: isPrivateInputContext) {
                let selectionRecord = SelectionUndoRecord(
                    committedText: actualInserted,
                    rawComposing: prevRaw,
                    prevLastCommittedWord: prevWord,
                    inTranslateBuffer: wasInTranslate,
                    learnRecord: learnedRecord,
                    extraLearnRecord: combinedLearnRecord
                )
                lastSelectionUndo = selectionRecord
                if !wasInTranslate && !actualInserted.isEmpty {
                    setInsertionUndo(
                        actualInserted,
                        title: wasCorrected ? "撤销纠错" : "撤销选词",
                        selectionUndo: selectionRecord
                    )
                }
            } else {
                // 空闲态（rawComposing 为空）点选预测/建议候选：没有可回退的拼音串，不建立 lastSelectionUndo，
                // 但文本确实已插入宿主，必须补一条插入撤销，否则「撤销」无从回退这次上屏。
                lastSelectionUndo = nil
                if prevRaw.isEmpty && !actualInserted.isEmpty && aiPromptDraft == nil && !wasInTranslate &&
                    KeyboardInputPrivacyPolicy.allowsSelectionUndoCreation(isPrivateInputContext: isPrivateInputContext) {
                    setInsertionUndo(actualInserted, title: "撤销插入", selectionUndo: nil)
                }
            }
            updateIdleSuggestions()
        }
    }

    func commitRawIfNeeded() {
        syncInputPrivacyStateIfNeeded()
        guard !rawComposing.isEmpty else { return }
        let clean = rawComposing.replacingOccurrences(of: "'", with: "")
        let willInsertToHost = !clean.isEmpty && aiPromptDraft == nil && !isTranslateMode
        let replacingMarkedLen = (willInsertToHost && hasActiveMarkedText) ? activeMarkedTextLength : 0
        clearAllComposing(clearMarkedInHost: !willInsertToHost)
        if !clean.isEmpty {
            insertFinalText(clean, checkPairing: false, replacingMarkedLength: replacingMarkedLen)
        }
        refreshUI()
    }

    func updateIdleSuggestions() {
        guard rawComposing.isEmpty && englishComposing.isEmpty else { return }
        syncInputPrivacyStateIfNeeded()
        let perfToken = Perf.begin("candidate.idle")
        defer { Perf.end(perfToken) }
        var suggestions: [PinyinCandidate] = []
        let kbType = cachedKeyboardType
        let contextBefore = activeContextBeforeCursor

        // 1. 实时算式求值（同时支持 `125*8=` 与未敲等号的 `125*8`）
        if aiPromptDraft == nil,
           let before = hostSnapshot.beforeInput, !before.isEmpty {
            let tail = String(before.suffix(48))
            let exprSlice: String
            if let eqStart = tail.lastIndex(where: { !($0.isNumber || "+-*/%×÷^().=".contains($0)) }) {
                exprSlice = String(tail[tail.index(after: eqStart)...])
            } else {
                exprSlice = tail
            }
            if let calc = InlineCalculator.evaluateIfExpression(exprSlice) {
                let output = exprSlice.hasSuffix("=") ? calc.result : "=\(calc.result)"
                suggestions.append(PinyinCandidate(word: output, py: "", lp: 10, consumed: 0, isExact: true, source: .smartHelper))
            }
        }

        // 2. 上下文邮箱域名与网址前后缀快捷补全（@ -> gmail.com / qq.com / 163.com）
        if !isSecureField {
            suggestions.append(contentsOf: SmartCandidateHelper.contextCompletions(
                beforeCursor: contextBefore,
                isEmailField: kbType == .emailAddress,
                isURLField: kbType == .URL || kbType == .webSearch,
                englishPrefix: ""
            ))
        }

        // 2.5 灵犀 8.0 · 0ms 光标内「第二大脑」上下文幽灵召回（刚打出「地址/税号/邮箱/手机」或笔记标题，免开面板直接浮出）
        if !isSecureField && !settings.incognitoModeEnabled, let beforeText = contextBefore, !beforeText.isEmpty {
            for (idx, recall) in AmbientContextRecallEngine.recallForBeforeCursor(
                beforeText,
                isIncognito: settings.incognitoModeEnabled,
                isSecureField: isSecureField,
                limit: 3
            ).enumerated() {
                suggestions.append(PinyinCandidate(
                    word: recall.text,
                    py: "",
                    lp: 8.5 - Double(idx) * 0.2,
                    consumed: 0,
                    isExact: true,
                    source: .smartHelper
                ))
            }
        }

        // 3. 中文场景下的 Emoji 推荐与二元上下文下一词预测
        if !isEnglishMode && !isSecureField {
            // Emoji 推荐以「刚上屏的那个词」为输入，它依赖 lastCommittedWord，单独门控。
            if settings.emojiSuggestionEnabled, let lastWord = lastCommittedWord {
                for emoji in SmartCandidateHelper.emojiPredictions(forCommittedWord: lastWord) {
                    suggestions.append(PinyinCandidate(word: emoji, py: "", lp: 2.0, consumed: 0, isExact: false, source: .smartHelper))
                }
            }
            if settings.bigramPredictionEnabled, let engine {
                // 上文不再只用「刚上屏的那一个词」：取光标前 1~4 字的连续汉字片段，越长权重越高，
                // 与候选排序阶段的上文观对齐。打完「今天天气」后，『今天天气』『天气』都会参与预测，
                // 而不只是『天气』。
                // 注意这一支**不依赖** lastCommittedWord：进程刚启动、撤销重做之后它可能是 nil，
                // 而光标前的正文仍然可用。只有正文里找不到汉字时才退回 lastCommittedWord。
                var contextKeys = IdlePredictionContext.keys(fromBeforeCursor: contextBefore)
                if contextKeys.isEmpty, let lastWord = lastCommittedWord,
                   IdlePredictionContext.isEntirelyHan(lastWord) {
                    contextKeys = [IdlePredictionContext.Key(text: lastWord, weight: IdlePredictionContext.minimumWeight, length: lastWord.count)]
                }
                // 同一个下一词只保留它最好的分数；分数 = 上文权重 - 名次 × 极小量，
                // 保证更长（信息量更大）的上文整体排在前，同一名次内顺序也稳定。
                // 分数落在 (0, 1]，再减 1 映射到 (-1, 0]：与此前 `lp: -idx` 的量级一致，
                // 不会压过 Emoji 与智能助手候选。
                var bestScore: [String: Double] = [:]
                for key in contextKeys {
                    let nextWords = engine.predictNext(
                        after: key.text,
                        userLearning: settings.userLearningEnabled,
                        limit: 10
                    )
                    for (idx, w) in nextWords.enumerated() {
                        let score = key.weight - Double(idx) * 0.001
                        if score > (bestScore[w] ?? -.infinity) { bestScore[w] = score }
                    }
                }
                let ranked = bestScore.sorted { lhs, rhs in
                    lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key
                }
                for w in ranked.prefix(10).map(\.key) {
                    let word = settings.traditionalChineseEnabled ? ChineseScriptConverter.toTraditional(w, variant: settings.traditionalVariant) : w
                    suggestions.append(PinyinCandidate(
                        word: word,
                        py: "",
                        lp: (bestScore[w] ?? 0) - 1.0,
                        consumed: 0,
                        isExact: false,
                        source: .prediction
                    ))
                }
            }
        }

        currentCandidates = suggestions
        refreshUI()
    }

    func handleLongPressCandidate(at index: Int) {
        guard currentCandidates.indices.contains(index) else { return }
        let cand = currentCandidates[index]
        guard cand.source == .dictionary || cand.source == .userLearned else { return }
        feedback.triggerCursorTick(settings: settings)
        feedback.triggerCursorSound(settings: settings)
        let isPinned = engine?.userLexicon.isPinned(word: cand.word, py: cand.py) ?? false
        toolbarView.showWordActionBar(word: cand.word, py: cand.py, isPinned: isPinned)
    }
}
