import Foundation

extension PinyinEngine {
    // MARK: - 纠错与候选评估

    func evaluateTypoVariants(
        _ variants: [String],
        settings: LingxiSettings,
        contextMap: [String: Double],
        cancellationCheck: () -> Bool = { false }
    ) -> (seg: [PinyinToken], cands: [PinyinCandidate], topLP: Double)? {
        var bestFix: (seg: [PinyinToken], cands: [PinyinCandidate], topLP: Double)?
        for variant in variants {
            if cancellationCheck() { return nil }
            let segs = segmenter.segmentations(raw: variant, scheme: .quanpin, cacheResult: false)
            if cancellationCheck() { return nil }
            let completeSegs = segs.filter { $0.allSatisfy { $0.kind == .complete } }
            guard !completeSegs.isEmpty else { continue }
            let (seg, cands) = evaluateSegmentations(
                completeSegs,
                isT9: false,
                settings: settings,
                contextMap: contextMap,
                limit: 6,
                cancellationCheck: cancellationCheck
            )
            if cancellationCheck() { return nil }
            guard let top = cands.first, top.word.count >= 2 else { continue }
            if bestFix.map({ top.lp > $0.topLP }) ?? true {
                bestFix = (seg, cands, top.lp)
            }
        }
        return bestFix
    }

    func attemptTypoFix(
        raw: String,
        rawSeg: [PinyinToken],
        settings: LingxiSettings,
        contextMap: [String: Double],
        cancellationCheck: () -> Bool = { false }
    ) -> (seg: [PinyinToken], cands: [PinyinCandidate], topLP: Double)? {
        let chars = Array(raw)
        guard chars.count >= 3 else { return nil }
        var variants: [String] = []
        var seenVars = Set<String>()
        func addVariant(_ v: String, into list: inout [String]) {
            if seenVars.insert(v).inserted {
                list.append(v)
            }
        }

        // 1. 相邻字母换位（nihoa -> nihao）或误重击去重（niihao -> nihao）
        for idx in 0..<(chars.count - 1) {
            if cancellationCheck() { return nil }
            if chars[idx] != chars[idx + 1] {
                var sw = chars
                sw.swapAt(idx, idx + 1)
                addVariant(String(sw), into: &variants)
            } else {
                var dedup = chars
                dedup.remove(at: idx)
                addVariant(String(dedup), into: &variants)
            }
        }

        // 2. 单字符多余误触删除（zhkngguo 等多按了一键的情况）
        if chars.count >= 4 {
            for idx in 0..<chars.count {
                if cancellationCheck() { return nil }
                var del = chars
                del.remove(at: idx)
                addVariant(String(del), into: &variants)
            }
        }

        // 3. 疑似打错字符位置上的 QWERTY 邻键替换（zhkngguo k->o 等）
        var suspectIndices = Set<Int>()
        for tok in rawSeg where tok.kind == .invalid || (tok.kind == .partial && tok.raw.count == 1) {
            let p = max(0, min(chars.count - 1, tok.end - 1))
            suspectIndices.insert(max(0, p - 1))
            suspectIndices.insert(p)
            suspectIndices.insert(min(chars.count - 1, p + 1))
        }
        for pos in suspectIndices.sorted() {
            if cancellationCheck() { return nil }
            for rep in PinyinEngineTables.adjacentKeys[chars[pos]] ?? [] {
                var sub = chars
                sub[pos] = rep
                addVariant(String(sub), into: &variants)
            }
        }

        if let hit = evaluateTypoVariants(variants, settings: settings, contextMap: contextMap, cancellationCheck: cancellationCheck) {
            return hit
        }

        // 4. 漏敲元音兜底插入（zhngguo -> zhongguo, shurfa -> shurufa）
        var insertPositions: [Int] = []
        var seenPos = Set<Int>()
        for pos in suspectIndices.sorted() {
            for idx in [pos, min(chars.count, pos + 1)] where seenPos.insert(idx).inserted {
                insertPositions.append(idx)
            }
        }
        var vowelVariants: [String] = []
        for pos in insertPositions {
            if cancellationCheck() { return nil }
            for vowel in "aeiou" {
                var ins = chars
                ins.insert(vowel, at: pos)
                addVariant(String(ins), into: &vowelVariants)
            }
        }
        return evaluateTypoVariants(vowelVariants, settings: settings, contextMap: contextMap, cancellationCheck: cancellationCheck)
    }

    func attemptCompleteSwapOrNasalFix(
        raw: String,
        bestSeg: [PinyinToken],
        rawIsExact: Bool,
        rawTopLP: Double,
        settings: LingxiSettings,
        contextMap: [String: Double],
        cancellationCheck: () -> Bool = { false }
    ) -> (cand: PinyinCandidate, seg: [PinyinToken], promoteToFirst: Bool)? {
        let chars = Array(raw)
        enum VariantKind {
            case swapOrNasalOrFuzzy
            case adjacentInitial
        }
        var vars: [(text: String, kind: VariantKind)] = []
        var seen = Set<String>([raw])
        func add(_ v: String, kind: VariantKind) {
            if seen.insert(v).inserted {
                vars.append((v, kind))
            }
        }

        // 1. 相邻字母换位（meiyuo -> meiyou）
        for idx in 0..<(chars.count - 1) where chars[idx] != chars[idx + 1] {
            var sw = chars
            sw.swapAt(idx, idx + 1)
            add(String(sw), kind: .swapOrNasalOrFuzzy)
        }
        // 2. 前后鼻音单 g 误敲（shengme -> shenme, penyou -> pengyou）
        for idx in 0..<(chars.count - 1) where "aei".contains(chars[idx]) && chars[idx + 1] == "n" {
            if idx + 2 < chars.count && chars[idx + 2] == "g" {
                var dropG = chars
                dropG.remove(at: idx + 2)
                add(String(dropG), kind: .swapOrNasalOrFuzzy)
            } else {
                var addG = chars
                addG.insert("g", at: idx + 2)
                add(String(addG), kind: .swapOrNasalOrFuzzy)
            }
        }
        // 3. WowType fuzzy_fallback：模糊音未开时，对硬拼输入尝试平翘舌/前后鼻音音节替换（如 yingai->应该, zidao->知道）
        if settings.fuzzyFallbackEnabled {
            let sylTexts = bestSeg.map(\.text)
            for (sIdx, st) in sylTexts.enumerated() {
                var alts: [String] = []
                for (dg, sg) in [("zh", "z"), ("ch", "c"), ("sh", "s")] {
                    if st.hasPrefix(dg) {
                        alts.append(sg + String(st.dropFirst(2)))
                    } else if st.hasPrefix(sg) {
                        alts.append(dg + String(st.dropFirst(1)))
                    }
                }
                for (finA, finB) in [("ang", "an"), ("eng", "en"), ("ing", "in")] {
                    if st.hasSuffix(finA) {
                        alts.append(String(st.dropLast(3)) + finB)
                    } else if st.hasSuffix(finB) {
                        alts.append(String(st.dropLast(2)) + finA)
                    }
                }
                for alt in alts {
                    var rep = sylTexts
                    rep[sIdx] = alt
                    add(rep.joined(), kind: .swapOrNasalOrFuzzy)
                }
            }
        }
        // 4. 音节首字母邻键替换（mihao -> nihao）：仅在 <=3 音节时尝试，并严格校验原句得分，绝不劫持正常双词短语（如 tashuo/quna）！
        if bestSeg.count <= 3 {
            for tok in bestSeg {
                let startIdx = tok.end - tok.raw.count
                guard startIdx >= 0, startIdx < chars.count else { continue }
                let first = chars[startIdx]
                if let reps = PinyinEngineTables.adjacentKeys[first], !reps.isEmpty {
                    for rep in reps {
                        var sub = chars
                        sub[startIdx] = rep
                        add(String(sub), kind: .adjacentInitial)
                    }
                }
            }
        }

        // 零 Beam-Search 直接整词查表（提速 ~30x，消除多音节输入每键跑几十次动态规划的卡顿！）
        let sylCount = Double(max(2, bestSeg.count))
        let avgPerSylLP = rawTopLP / sylCount
        var best: (cand: PinyinCandidate, seg: [PinyinToken], promoteToFirst: Bool, score: Double)?

        for item in vars {
            if cancellationCheck() { return nil }
            let vSegs = segmenter.segmentations(raw: item.text, scheme: .quanpin, cacheResult: false)
                .filter { $0.allSatisfy { $0.kind == .complete } }
            guard !vSegs.isEmpty else { continue }
            for vSeg in vSegs where vSeg.count <= maxPhraseLen {
                if cancellationCheck() { return nil }
                let exactHits = lookup(
                    tokens: vSeg,
                    start: 0,
                    end: vSeg.count,
                    openEnd: false,
                    isT9: false,
                    settings: settings,
                    maxResults: 1,
                    cancellationCheck: cancellationCheck
                )
                guard let rawTop = exactHits.first, rawTop.isExact, rawTop.word.count >= 2 else { continue }
                let ctxBonus = (contextMap[rawTop.word] ?? 0.0) * Self.contextBigramWeight
                let effLP = rawTop.lp + ctxBonus
                guard effLP > -11.0 else { continue }

                let adjusted = PinyinCandidate(
                    word: rawTop.word,
                    py: rawTop.py,
                    lp: effLP,
                    consumed: raw.count,
                    isExact: false,
                    source: rawTop.source
                )

                switch item.kind {
                case .swapOrNasalOrFuzzy:
                    // 原输入若已拼成自然高分短语（如「他说」「去哪」avgPerSylLP > -9.3），不强抢首位，仅对真正错拼（美哟/生么/自到）置顶
                    let shouldPromote = (!rawIsExact && avgPerSylLP < -9.3) || (effLP > rawTopLP + 4.2)
                    let acceptSecondary = !rawIsExact && effLP > -9.2 && avgPerSylLP < -8.4
                    if shouldPromote || acceptSecondary {
                        let rankScore = effLP + (shouldPromote ? 2.0 : 0.0)
                        if best.map({ rankScore > $0.score }) ?? true {
                            best = (adjusted, vSeg, shouldPromote, rankScore)
                        }
                    }
                case .adjacentInitial:
                    // 邻键首字母替换（如 mihao -> 你好）门槛更严：原句必须是低分生硬单字拼接（avgPerSylLP < -10.1）且目标为超高频词才置顶；
                    // 否则仅温和放入第 2 候选位，彻底杜绝正常聊天短语被邻键词覆盖！
                    let shouldPromote = !rawIsExact && avgPerSylLP < -10.1 && effLP > -9.5
                    let acceptSecondary = !rawIsExact && avgPerSylLP < -9.4 && effLP > -8.8
                    if shouldPromote || acceptSecondary {
                        let rankScore = effLP + (shouldPromote ? 1.5 : -0.5)
                        if best.map({ rankScore > $0.score }) ?? true {
                            best = (adjusted, vSeg, shouldPromote, rankScore)
                        }
                    }
                }
            }
        }
        return best.map { ($0.cand, $0.seg, $0.promoteToFirst) }
    }

    func attemptTailAdjacentFix(
        raw: String,
        rawTopLP: Double,
        settings: LingxiSettings,
        contextMap: [String: Double],
        cancellationCheck: () -> Bool = { false }
    ) -> PinyinCandidate? {
        let chars = Array(raw)
        guard chars.count >= 3 else { return nil }
        var best: PinyinCandidate?
        for pos in [chars.count - 1, chars.count - 2] {
            if cancellationCheck() { return nil }
            for rep in PinyinEngineTables.adjacentKeys[chars[pos]] ?? [] {
                if cancellationCheck() { return nil }
                var sub = chars
                sub[pos] = rep
                let vSegs = segmenter.segmentations(raw: String(sub), scheme: .quanpin, cacheResult: false)
                    .filter { $0.allSatisfy { $0.kind == .complete } }
                for vSeg in vSegs where vSeg.count <= maxPhraseLen {
                    if cancellationCheck() { return nil }
                    let hits = lookup(
                        tokens: vSeg,
                        start: 0,
                        end: vSeg.count,
                        openEnd: false,
                        isT9: false,
                        settings: settings,
                        maxResults: 1,
                        cancellationCheck: cancellationCheck
                    )
                    if let top = hits.first, top.isExact, top.word.count >= 2 {
                        let effLP = top.lp + (contextMap[top.word] ?? 0.0) * Self.contextBigramWeight
                        if effLP > rawTopLP + 2.8 && effLP > -10.8 {
                            if best.map({ effLP > $0.lp }) ?? true {
                                best = PinyinCandidate(word: top.word, py: top.py, lp: effLP, consumed: raw.count, isExact: false, source: top.source)
                            }
                        }
                    }
                }
            }
        }
        return best
    }
}
