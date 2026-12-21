import Foundation
import SQLite3

extension PinyinEngine {
    // MARK: - 英文词表精确与前缀联想 (melt_eng)

    func exactEnglish(for raw: String) -> String? {
        engineLock.lock()
        defer { engineLock.unlock() }
        let lower = raw.lowercased()
        guard lower.count >= 2, lower.allSatisfy({ $0.isASCII && $0.isLetter }), let stmt = enExactStmt else {
            return nil
        }
        sqlite3_reset(stmt)
        defer { sqlite3_reset(stmt) }
        sqlite3_clear_bindings(stmt)
        lower.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
        if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) {
            return String(cString: ptr)
        }
        return nil
    }

    func queryEnglish(prefix: String, limit: Int = 8) -> [String] {
        engineLock.lock()
        defer { engineLock.unlock() }
        let lower = prefix.lowercased()
        guard !lower.isEmpty, lower.allSatisfy({ $0.isASCII && $0.isLetter }), let stmt = enStmt else {
            return []
        }
        guard let lastScalar = lower.unicodeScalars.last,
              let nextScalar = UnicodeScalar(lastScalar.value + 1) else {
            return []
        }

        let startsUpper = prefix.first?.isUppercase == true
        var words: [String] = []
        var seen = Set<String>()

        func pushCandidate(_ rawWord: String) {
            var word = rawWord
            if startsUpper, let first = word.first, first.isLowercase {
                word = first.uppercased() + String(word.dropFirst())
            }
            if word != prefix && seen.insert(word.lowercased()).inserted {
                words.append(word)
            }
        }

        // 1. 高频缩略词补全与常见拼写纠错（dont->don't / teh->the / recieve->receive）
        if let corrected = PinyinEngineTables.englishAutoCorrections[lower] {
            pushCandidate(corrected)
        }

        // 2. 标准词典前缀补全
        let upperBound = String(lower.dropLast()) + String(nextScalar)
        sqlite3_reset(stmt)
        defer { sqlite3_reset(stmt) }
        sqlite3_clear_bindings(stmt)
        lower.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
        upperBound.withCString { sqlite3_bind_text(stmt, 2, $0, -1, Self.sqliteTransient) }
        sqlite3_bind_int(stmt, 3, Int32(limit))

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let ptr = sqlite3_column_text(stmt, 0) else { continue }
            pushCandidate(String(cString: ptr))
            if words.count >= limit { break }
        }

        // 3. 无前缀命中时的 1-Edit 极速拼写容错（相邻颠倒 emial->email / 误重按 helllo->hello / 误多按 appple->apple）
        if words.isEmpty && lower.count >= 3 && lower.count <= 16, let exactStmt = enExactStmt {
            let chars = Array(lower)
            var probes: [String] = []
            probes.reserveCapacity(chars.count * 2 + 2)

            // 3a. 相邻字母颠倒（如 wrod -> word, iphnoe -> iphone）
            for i in 0..<(chars.count - 1) where chars[i] != chars[i + 1] {
                var swapped = chars
                swapped.swapAt(i, i + 1)
                probes.append(String(swapped))
            }
            // 3b. 连按重复字母折叠（如 helllo -> hello, goood -> good）
            var collapsed: [Character] = []
            var hadRun = false
            for ch in chars {
                if collapsed.count >= 2 && collapsed[collapsed.count - 1] == ch && collapsed[collapsed.count - 2] == ch {
                    hadRun = true
                    continue
                }
                collapsed.append(ch)
            }
            if hadRun {
                probes.append(String(collapsed))
            }
            // 3c. 单字误多按删除（如 keybaord / thiss）
            for i in 0..<chars.count {
                var trimmed = chars
                trimmed.remove(at: i)
                probes.append(String(trimmed))
            }

            var tried = Set<String>()
            defer { sqlite3_reset(exactStmt) }
            for probe in probes where tried.insert(probe).inserted {
                sqlite3_reset(exactStmt)
                sqlite3_clear_bindings(exactStmt)
                probe.withCString { sqlite3_bind_text(exactStmt, 1, $0, -1, Self.sqliteTransient) }
                if sqlite3_step(exactStmt) == SQLITE_ROW, let ptr = sqlite3_column_text(exactStmt, 0) {
                    pushCandidate(String(cString: ptr))
                    if words.count >= min(3, limit) { break }
                }
            }
        }

        return Array(words.prefix(limit))
    }

    // MARK: - 二元上下文下一词预测 & 光标上文消歧图

    func predictNext(after prevWord: String, userLearning: Bool, limit: Int = 10) -> [String] {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard !prevWord.isEmpty else { return [] }
        var seen = Set<String>()
        var out: [String] = []

        if userLearning {
            for w in userLexicon.predictNext(after: prevWord, limit: limit) where seen.insert(w).inserted {
                out.append(w)
            }
        }
        for (w, _) in sysBigrams(after: prevWord) where seen.insert(w).inserted {
            out.append(w)
            if out.count >= limit { break }
        }
        return Array(out.prefix(limit))
    }

    func contextBonusMap(from context: String?, userLearning: Bool) -> [String: Double] {
        guard let context, !context.isEmpty else { return [:] }
        // 1. 端侧零延迟结构化语境消歧（支持末尾数字+量词、星期/序数、高频动宾搭配）
        var merged = ContextualReranker.bonusMap(forContextBeforeCursor: context)

        // 2. 系统 Bigram + 个人习惯 Bigram
        let hanChars = trailingHanCharacters(from: context, maxLength: 8)
        guard !hanChars.isEmpty else { return merged }
        for len in stride(from: min(4, hanChars.count), through: 1, by: -1) {
            let sub = String(hanChars[(hanChars.count - len)..<hanChars.count])
            let scale = 1.0 + 0.15 * Double(len - 1)
            for (nextW, bonus) in combinedBigramMap(after: sub, userLearning: userLearning) {
                let weighted = bonus * scale
                if weighted > (merged[nextW] ?? 0.0) {
                    merged[nextW] = weighted
                }
            }
        }
        return merged
    }

    /// 通过 `idx_glide_word (word, lp DESC)` 覆盖索引一次性收集所有可与上文末尾 1~2 字拼成常用词的候选后缀，
    /// 把原先每次候选循环最多 15,378 次 SQLite 点查压为至多 2 次索引范围扫描 + O(1) 集合查询。
    func mergedPairCandidateWords(forContext context: String?) -> Set<String> {
        guard let context, !context.isEmpty, let stmt = wordPrefixStmt else {
            return []
        }
        let hanChars = trailingHanCharacters(from: context, maxLength: 4)
        guard !hanChars.isEmpty else { return [] }

        var suffixes = Set<String>()
        for len in stride(from: min(2, hanChars.count), through: 1, by: -1) {
            let prefix = String(hanChars[(hanChars.count - len)..<hanChars.count])
            let upper = prefix + "\u{10FFFF}"
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            prefix.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
            upper.withCString { sqlite3_bind_text(stmt, 2, $0, -1, Self.sqliteTransient) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let ptr = sqlite3_column_text(stmt, 0) else { continue }
                let fullWord = String(cString: ptr)
                guard fullWord.hasPrefix(prefix), fullWord.count > len else { continue }
                let suffix = String(fullWord.dropFirst(len))
                if !suffix.isEmpty && suffix.count <= 3 {
                    suffixes.insert(suffix)
                }
            }
        }
        return suffixes
    }

    /// WowType `MERGED_PAIR_SCORE`：上文末尾 1~2 字与候选连起来本身是常用词（如 我+要=我要, 不+会=不会）时保底给 1.5 分。
    func mergedPairBonus(context: String?, word: String) -> Double {
        guard let context, !context.isEmpty, !word.isEmpty, word.count <= 3, let stmt = wordExactStmt else {
            return 0.0
        }
        let hanChars = trailingHanCharacters(from: context, maxLength: 4)
        guard !hanChars.isEmpty else { return 0.0 }
        defer { sqlite3_reset(stmt) }
        for len in stride(from: min(2, hanChars.count), through: 1, by: -1) {
            let combined = String(hanChars[(hanChars.count - len)..<hanChars.count]) + word
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            combined.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                let lp = sqlite3_column_double(stmt, 0)
                if lp > -13.0 {
                    return Self.mergedPairScore
                }
            }
        }
        return 0.0
    }

    func trailingHanCharacters(from context: String, maxLength: Int) -> [Character] {
        var trailing: [Character] = []
        for ch in context.suffix(maxLength).reversed() {
            guard let scalar = ch.unicodeScalars.first,
                  (0x4E00...0x9FFF).contains(scalar.value) else { break }
            trailing.append(ch)
        }
        return Array(trailing.reversed())
    }

    func sysBigrams(after prevWord: String) -> [(next: String, bonus: Double)] {
        if let hit = sysBigramCache[prevWord] {
            // LRU：命中提升至队尾，避免高频前驱词按 FIFO 被误淘汰
            if sysBigramOrder.last != prevWord { sysBigramOrder.removeAll { $0 == prevWord }; sysBigramOrder.append(prevWord) }
            return hit
        }
        guard let stmt = sysBigramStmt else { return [] }
        sqlite3_reset(stmt)
        defer { sqlite3_reset(stmt) }
        sqlite3_clear_bindings(stmt)
        prevWord.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }

        var rows: [(String, Double)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let ptr = sqlite3_column_text(stmt, 0) else { continue }
            let bonus = sqlite3_column_double(stmt, 1)
            rows.append((String(cString: ptr), bonus))
        }
        if sysBigramCache.count >= Self.maxBigramCacheEntries, let oldest = sysBigramOrder.first {
            sysBigramOrder.removeFirst()
            sysBigramCache.removeValue(forKey: oldest)
        }
        sysBigramCache[prevWord] = rows
        sysBigramOrder.append(prevWord)
        return rows
    }

    func combinedBigramMap(after prevWord: String, userLearning: Bool) -> [String: Double] {
        guard !prevWord.isEmpty else { return [:] }
        var map: [String: Double] = [:]
        for (nextW, bonus) in sysBigrams(after: prevWord) {
            map[nextW] = bonus
        }
        if userLearning {
            for (nextW, bonus) in userLexicon.bigramBonuses(after: prevWord) {
                map[nextW] = max(map[nextW] ?? 0.0, bonus)
            }
        }
        return map
    }
}
