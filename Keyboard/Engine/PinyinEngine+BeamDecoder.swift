import Foundation

extension PinyinEngine {
    // MARK: - Beam-Search 二元语言模型整句解码

    struct BeamState {
        let score: Double
        let words: [String]
        let pys: [String]
    }

    func decodeSentenceBeam(
        tokens: [PinyinToken],
        isT9: Bool,
        settings: LingxiSettings,
        contextMap: [String: Double],
        sharedBigramCache: inout [String: [String: Double]],
        maxAlts: Int = 2,
        timeBudgetSeconds: TimeInterval = 0.080,
        maxStateExpansions: Int = 2_000,
        cancellationCheck: () -> Bool = { false }
    ) -> [PinyinCandidate] {
        let n = tokens.count
        guard n > 0 else { return [] }
        let beamWidth = 3
        let spanTopK = 4
        // 仅当末尾音节未打完（partial）时允许开放前缀补全，避免 zhongdi 被「重点」压过「种地」
        let allowTailExt = tokens.last?.kind == .partial
        // 常规 1~12 音节句子严格执行确定性完整 Beam-Search（不受调试构建或偶发 I/O 抖动影响）；
        // 仅对超长连续输入（>12 音节）启用安全时间与扩展数熔断，防止极端长串卡顿。
        let enforceSafetyFuse = n > 12
        let deadline = CFAbsoluteTimeGetCurrent() + timeBudgetSeconds
        var expansionCount = 0
        var timedOut = false

        var states: [[BeamState]] = Array(repeating: [], count: n + 1)
        states[0] = [BeamState(score: 0.0, words: [], pys: [])]

        for j in 1...n {
            if cancellationCheck() { return [] }
            if enforceSafetyFuse && (CFAbsoluteTimeGetCurrent() >= deadline || expansionCount >= maxStateExpansions) {
                timedOut = true
                break
            }

            var pool: [BeamState] = []
            let lower = max(0, j - maxPhraseLen)

            for i in lower..<j {
                if cancellationCheck() { return [] }
                guard !states[i].isEmpty else { continue }
                if enforceSafetyFuse && (CFAbsoluteTimeGetCurrent() >= deadline || expansionCount >= maxStateExpansions) {
                    timedOut = true
                    break
                }
                let spanCands = lookup(
                    tokens: tokens,
                    start: i,
                    end: j,
                    openEnd: (j == n && allowTailExt),
                    isT9: isT9,
                    settings: settings,
                    maxResults: spanTopK,
                    cancellationCheck: cancellationCheck
                )
                let choices: [(word: String, py: String, baseScore: Double)]
                if !spanCands.isEmpty {
                    choices = spanCands.prefix(spanTopK).map { ($0.word, $0.py, $0.lp - Self.wordBoundaryPenalty) }
                } else if j - i == 1 && tokens[i].kind == .invalid {
                    choices = [(tokens[i].raw, "", Self.invalidLP)]
                } else {
                    continue
                }

                for prevState in states[i] {
                    if cancellationCheck() { return [] }
                    let prevWord = prevState.words.last ?? ""
                    let bgMap: [String: Double]
                    if settings.bigramPredictionEnabled && !prevWord.isEmpty {
                        if let cachedBg = sharedBigramCache[prevWord] {
                            bgMap = cachedBg
                        } else {
                            let computed = combinedBigramMap(after: prevWord, userLearning: settings.userLearningEnabled)
                            sharedBigramCache[prevWord] = computed
                            bgMap = computed
                        }
                    } else {
                        bgMap = [:]
                    }

                    for choice in choices {
                        if cancellationCheck() { return [] }
                        let bgBonus = bgMap[choice.word] ?? 0.0
                        let ctxBonus = (i == 0) ? ((contextMap[choice.word] ?? 0.0) * Self.contextBigramWeight) : 0.0
                        let nextScore = prevState.score + choice.baseScore + bgBonus + ctxBonus
                        var nextWords = prevState.words
                        nextWords.append(choice.word)
                        var nextPys = prevState.pys
                        if !choice.py.isEmpty { nextPys.append(choice.py) }
                        pool.append(BeamState(score: nextScore, words: nextWords, pys: nextPys))
                        expansionCount += 1
                    }
                }
            }

            if timedOut { break }

            pool.sort { $0.score > $1.score }
            var kept: [BeamState] = []
            var seenLast = Set<String>()
            for st in pool {
                if let last = st.words.last, seenLast.insert(last).inserted {
                    kept.append(st)
                    if kept.count >= beamWidth { break }
                }
            }
            states[j] = kept
        }

        let consumed = tokens.last?.end ?? 0
        if timedOut || states[n].isEmpty {
            let fallback = greedyCompleteTail(
                from: states,
                tokens: tokens,
                allowTailExt: allowTailExt,
                isT9: isT9,
                settings: settings,
                consumed: consumed,
                cancellationCheck: cancellationCheck
            )
            if cancellationCheck() { return [] }
            if states[n].isEmpty {
                return [fallback]
            }
        }

        return states[n].prefix(maxAlts).map { st in
            PinyinCandidate(
                word: st.words.joined(),
                py: st.pys.joined(separator: "'"),
                lp: st.score,
                consumed: consumed,
                isExact: false,
                source: .dictionary
            )
        }
    }

    /// Beam Search 超预算或达到最大状态扩展数时，从已解出最远前缀出发执行最长匹配贪心兜底。
    func greedyCompleteTail(
        from states: [[BeamState]],
        tokens: [PinyinToken],
        allowTailExt: Bool,
        isT9: Bool,
        settings: LingxiSettings,
        consumed: Int,
        cancellationCheck: () -> Bool = { false }
    ) -> PinyinCandidate {
        let n = tokens.count
        var anchor = 0
        for idx in stride(from: n, through: 0, by: -1) where !states[idx].isEmpty {
            anchor = idx
            break
        }
        var words = states[anchor].first?.words ?? []
        var pys = states[anchor].first?.pys ?? []
        var totalScore = states[anchor].first?.score ?? 0.0

        var pos = anchor
        while pos < n {
            if cancellationCheck() { break }
            let upper = min(n, pos + maxPhraseLen)
            var matched = false
            for end in stride(from: upper, through: pos + 1, by: -1) {
                if cancellationCheck() { break }
                let cands = lookup(
                    tokens: tokens,
                    start: pos,
                    end: end,
                    openEnd: (end == n && allowTailExt),
                    isT9: isT9,
                    settings: settings,
                    maxResults: 1,
                    cancellationCheck: cancellationCheck
                )
                if let top = cands.first {
                    words.append(top.word)
                    if !top.py.isEmpty { pys.append(top.py) }
                    totalScore += (top.lp - Self.wordBoundaryPenalty)
                    pos = end
                    matched = true
                    break
                }
            }
            if !matched {
                words.append(tokens[pos].raw)
                totalScore += Self.invalidLP
                pos += 1
            }
        }

        return PinyinCandidate(
            word: words.joined(),
            py: pys.joined(separator: "'"),
            lp: totalScore,
            consumed: consumed,
            isExact: false,
            source: .dictionary
        )
    }
}
