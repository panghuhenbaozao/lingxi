import Foundation

extension PinyinEngine {
    // MARK: - 引擎 3.0：中英数混输直出 & 点击任意音节局部单字反查

    /// 当拼音串中包含阿拉伯数字（如 `mingtian3dianjian`）或嵌入高频英文缩写（如 `fayigepdfgeiwo`）时，
    /// 自动分段解码中文并无缝拼合英文/数字，免切换键盘直接输出整句。
    func attemptMixedChineseDigitEnglishDecode(
        raw: String,
        settings: LingxiSettings,
        contextBeforeCursor: String?,
        cancellationCheck: () -> Bool = { false }
    ) -> (tokens: [PinyinToken], candidates: [PinyinCandidate])? {
        guard !cancellationCheck() else { return nil }
        let lower = raw.lowercased()
        enum Piece { case py(String), literal(String) }
        var pieces: [Piece] = []
        var idx = lower.startIndex

        // 1. 先按数字块切分
        var buf = ""
        while idx < lower.endIndex {
            if cancellationCheck() { return nil }
            let ch = lower[idx]
            if ch.isNumber {
                if !buf.isEmpty { pieces.append(.py(buf)); buf = "" }
                var numStr = ""
                while idx < lower.endIndex && (lower[idx].isNumber || lower[idx] == ".") {
                    if cancellationCheck() { return nil }
                    numStr.append(lower[idx])
                    idx = lower.index(after: idx)
                }
                pieces.append(.literal(numStr))
                continue
            }
            buf.append(ch)
            idx = lower.index(after: idx)
        }
        if !buf.isEmpty { pieces.append(.py(buf)) }

        // 2. 在无法全部切分为完整全拼音节的字母片段中，尝试识别常见内嵌英文词（如 pdf/ppt/bug/api/app/ios）
        var refined: [Piece] = []
        var foundMixedLiteral = pieces.contains { if case .literal = $0 { return true }; return false }
        for piece in pieces {
            if cancellationCheck() { return nil }
            guard case .py(let segText) = piece, segText.count >= 3 else {
                refined.append(piece)
                continue
            }
            let rawSegs = segmenter.segmentations(raw: segText, scheme: .quanpin)
            let isCleanCompletePinyin = rawSegs.first?.allSatisfy({ $0.kind == .complete }) ?? false
            if isCleanCompletePinyin {
                refined.append(piece)
                continue
            }
            var splitDone = false
            for entry in PinyinEngineTables.embeddedEnglishTokens where segText.contains(entry.lower) {
                if cancellationCheck() { return nil }
                if let range = segText.range(of: entry.lower) {
                    let left = String(segText[..<range.lowerBound])
                    let right = String(segText[range.upperBound...])
                    let leftSeg = left.isEmpty ? [] : (segmenter.segmentations(raw: left, scheme: .quanpin).first ?? [])
                    let rightSeg = right.isEmpty ? [] : (segmenter.segmentations(raw: right, scheme: .quanpin).first ?? [])
                    let leftOK = left.isEmpty || (!leftSeg.isEmpty && leftSeg.allSatisfy({ $0.kind == .complete }))
                    let rightOK = right.isEmpty || (!rightSeg.isEmpty && rightSeg.allSatisfy({ $0.kind == .complete }))
                    if leftOK && rightOK && (!left.isEmpty || !right.isEmpty) {
                        if !left.isEmpty { refined.append(.py(left)) }
                        refined.append(.literal(entry.display))
                        if !right.isEmpty { refined.append(.py(right)) }
                        foundMixedLiteral = true
                        splitDone = true
                        break
                    }
                }
            }
            if !splitDone { refined.append(piece) }
        }

        guard foundMixedLiteral else { return nil }

        var pieceOptions: [[String]] = []
        var assembledTokens: [PinyinToken] = []
        var cursorOffset = 0
        for p in refined {
            if cancellationCheck() { return nil }
            switch p {
            case .literal(let lit):
                pieceOptions.append([lit])
                assembledTokens.append(PinyinToken(text: lit, raw: lit, kind: .complete, end: cursorOffset + lit.count))
                cursorOffset += lit.count
            case .py(let pyPart):
                let segs = segmenter.segmentations(raw: pyPart, scheme: .quanpin)
                let (subSeg, subCands) = evaluateSegmentations(
                    segs,
                    isT9: false,
                    settings: settings,
                    contextMap: [:],
                    limit: 5,
                    cancellationCheck: cancellationCheck
                )
                if cancellationCheck() { return nil }
                guard !subCands.isEmpty else { return nil }
                pieceOptions.append(Array(subCands.prefix(4).map(\.word)))
                for t in subSeg {
                    assembledTokens.append(PinyinToken(text: t.text, raw: t.raw, kind: t.kind, end: cursorOffset + t.end))
                }
                cursorOffset += pyPart.count
            }
        }
        let primaryJoined = pieceOptions.compactMap(\.first).joined()
        guard !primaryJoined.isEmpty else { return nil }
        var outCands: [PinyinCandidate] = [
            PinyinCandidate(
                word: primaryJoined,
                py: "",
                lp: 12.0,
                consumed: raw.count,
                isExact: true,
                source: .dictionary
            )
        ]
        var seen = Set<String>([primaryJoined])
        // 为主中文分片补充次选组合，避免中数混输时候选栏只剩唯一孤词
        if let varyIdx = pieceOptions.lastIndex(where: { $0.count > 1 }) {
            for alt in pieceOptions[varyIdx].dropFirst() {
                var parts = pieceOptions.compactMap(\.first)
                parts[varyIdx] = alt
                let word = parts.joined()
                if seen.insert(word).inserted {
                    outCands.append(PinyinCandidate(
                        word: word,
                        py: "",
                        lp: 11.0 - Double(outCands.count) * 0.2,
                        consumed: raw.count,
                        isExact: false,
                        source: .dictionary
                    ))
                }
            }
        }
        return (assembledTokens, outCands)
    }

    /// 针对长句中用户点选的任意单个音节，快速返回其全部同音单字（含规范字与扩展生僻字），用于「免退格回溯改字」。
    func candidatesForSingleToken(
        _ token: PinyinToken,
        isT9: Bool,
        settings: LingxiSettings,
        limit: Int = 360
    ) -> [PinyinCandidate] {
        engineLock.lock()
        defer { engineLock.unlock() }
        let single = lookup(tokens: [token], start: 0, end: 1, openEnd: false, isT9: isT9, settings: settings)
            .filter { $0.word.count == 1 }
        return Array(single.prefix(limit))
    }

    // MARK: - 音节匹配

    static func t9DigitByte(for ascii: UInt8) -> UInt8? {
        switch ascii {
        case 97...99, 65...67: return 50   // a-c -> '2'
        case 100...102, 68...70: return 51 // d-f -> '3'
        case 103...105, 71...73: return 52 // g-i -> '4'
        case 106...108, 74...76: return 53 // j-l -> '5'
        case 109...111, 77...79: return 54 // m-o -> '6'
        case 112...115, 80...83: return 55 // p-s -> '7'
        case 116...118, 84...86: return 56 // t-v -> '8'
        case 119...122, 87...90: return 57 // w-z -> '9'
        default: return nil
        }
    }

    func matchT9Token(_ token: PinyinToken, syllable: Substring, allowPrefix: Bool) -> (matched: Bool, exact: Bool, usedFuzzy: Bool) {
        if token.kind == .invalid { return (false, false, false) }
        if let locked = token.lockedSyllable {
            let ok = (syllable == locked[...])
            return (ok, ok, false)
        }
        var sylIt = syllable.utf8.makeIterator()
        var tokIt = token.text.utf8.makeIterator()
        while let tc = tokIt.next() {
            var matchedNext = false
            while let sc = sylIt.next() {
                guard let digit = Self.t9DigitByte(for: sc) else { continue }
                if digit != tc { return (false, false, false) }
                matchedNext = true
                break
            }
            if !matchedNext { return (false, false, false) }
        }
        var hasRemainingDigits = false
        while let sc = sylIt.next() {
            if Self.t9DigitByte(for: sc) != nil {
                hasRemainingDigits = true
                break
            }
        }
        if !hasRemainingDigits { return (true, true, false) }
        if token.kind == .partial || allowPrefix {
            return (true, token.kind == .partial, false)
        }
        return (false, false, false)
    }

    func match26Token(
        _ token: PinyinToken,
        syllable: Substring,
        allowPrefix: Bool,
        fuzzy: FuzzyPinyinOptions
    ) -> (matched: Bool, exact: Bool, usedFuzzy: Bool) {
        if token.kind == .invalid { return (false, false, false) }
        let tokSlice = token.text[...]
        if syllable == tokSlice { return (true, true, false) }
        if (token.kind == .partial || allowPrefix) && syllable.hasPrefix(tokSlice) {
            return (true, token.kind == .partial, false)
        }
        guard fuzzy.isAnyEnabled else { return (false, false, false) }

        let normToken = normalizeFuzzy(token.text, options: fuzzy)
        let normSyl = normalizeFuzzy(String(syllable), options: fuzzy)
        if normSyl == normToken { return (true, true, true) }
        if (token.kind == .partial || allowPrefix) && normSyl.hasPrefix(normToken) {
            return (true, token.kind == .partial, true)
        }
        return (false, false, false)
    }

    func normalizeFuzzy(_ s: String, options: FuzzyPinyinOptions) -> String {
        var r = s
        if options.zhZ && r.hasPrefix("zh") { r = "z" + String(r.dropFirst(2)) }
        else if options.chC && r.hasPrefix("ch") { r = "c" + String(r.dropFirst(2)) }
        else if options.shS && r.hasPrefix("sh") { r = "s" + String(r.dropFirst(2)) }
        else if options.nl && r.hasPrefix("n") { r = "l" + String(r.dropFirst(1)) }
        else if options.rl && r.hasPrefix("r") { r = "l" + String(r.dropFirst(1)) }
        else if options.huangWang && r == "huang" { r = "wang" }
        else if options.fh && r.hasPrefix("f") { r = "h" + String(r.dropFirst(1)) }

        if options.ianIang && r.hasSuffix("iang") { r = String(r.dropLast(1)) }
        else if options.uanUang && r.hasSuffix("uang") { r = String(r.dropLast(1)) }
        else if options.anAng && r.hasSuffix("ang") { r = String(r.dropLast(1)) }
        else if options.anAi && r.hasSuffix("ai") { r = String(r.dropLast(1)) + "n" }
        else if options.unIong && r.hasSuffix("iong") { r = String(r.dropLast(4)) + "un" }
        else if options.unIong && r == "yong" { r = "yun" }
        else if options.unOng && r.hasSuffix("un") &&
                    !r.hasPrefix("j") && !r.hasPrefix("q") && !r.hasPrefix("x") && !r.hasPrefix("y") {
            r = String(r.dropLast(2)) + "ong"
        }

        if options.engOng && !r.hasSuffix("iong") && r != "yong" && r.hasSuffix("ong") {
            r = String(r.dropLast(3)) + "eng"
        }
        if options.enEng && r.hasSuffix("eng") { r = String(r.dropLast(1)) }
        if options.inIng && r.hasSuffix("ing") { r = String(r.dropLast(1)) }
        return r
    }

    func expandedAbbrs(for span: [PinyinToken], fuzzy: FuzzyPinyinOptions) -> [String] {
        var abbrs = [""]
        for token in span {
            guard let ch = token.text.first else { return [] }
            var choices: [Character] = [ch]
            if fuzzy.nl {
                if ch == "n" { choices.append("l") }
                else if ch == "l" { choices.append("n") }
            }
            if fuzzy.rl {
                if ch == "r" { choices.append("l") }
                else if ch == "l" && !choices.contains("r") { choices.append("r") }
            }
            if fuzzy.fh {
                if ch == "f" { choices.append("h") }
                else if ch == "h" { choices.append("f") }
            }
            if fuzzy.huangWang {
                if "huang".hasPrefix(token.text) && !choices.contains("w") {
                    choices.append("w")
                } else if "wang".hasPrefix(token.text) && !choices.contains("h") {
                    choices.append("h")
                }
            }
            var next: [String] = []
            for prefix in abbrs {
                for c in choices {
                    next.append(prefix + String(c))
                    if next.count >= 12 { break }
                }
                if next.count >= 12 { break }
            }
            abbrs = next
        }
        return abbrs
    }

    func fuzzyBitmask(_ f: FuzzyPinyinOptions) -> Int {
        var m = 0
        if f.zhZ { m |= 1 << 0 }
        if f.chC { m |= 1 << 1 }
        if f.shS { m |= 1 << 2 }
        if f.nl { m |= 1 << 3 }
        if f.rl { m |= 1 << 4 }
        if f.fh { m |= 1 << 5 }
        if f.anAng { m |= 1 << 6 }
        if f.enEng { m |= 1 << 7 }
        if f.inIng { m |= 1 << 8 }
        if f.ianIang { m |= 1 << 9 }
        if f.uanUang { m |= 1 << 10 }
        if f.unOng { m |= 1 << 11 }
        if f.anAi { m |= 1 << 12 }
        if f.huangWang { m |= 1 << 13 }
        if f.unIong { m |= 1 << 14 }
        if f.engOng { m |= 1 << 15 }
        return m
    }
}
