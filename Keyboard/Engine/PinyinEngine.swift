import Foundation
import SQLite3

/// 高性能拼音 / 双拼 / T9 / 五笔86 统一查询与 Beam-Search 语言模型解码引擎 v4（全面对齐 WowType）。
///
/// - 基于雾凇拼音 39.6 万现代词库（融合 WowType 热词/Tatoeba 口语词频/去脏词）+ 20.3 万二元搭配 + 2.2 万英文 + 9.3 万五笔 86
/// - 只读 SQLite 连接（关闭 mmap 并限制 ~1MB 页缓存，严守 iOS 键盘扩展内存红线）
/// - 支持精确保护 (`protectExact`)、补全长度惩罚、儿化音、光标上文消歧、中英直出排位、4 路错拼容错与五笔 86 固定序/顶字/z 反查
final class PinyinEngine {
    static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static let invalidLP = -40.0
    static let wordBoundaryPenalty = 3.2
    static let contextBigramWeight = 0.65
    static let mergedPairScore = 1.5
    static let partialCompletionPenalty = 1.2
    static let fuzzyPenalty = -0.65
    /// 严控键盘扩展内存红线（48–60MB Jetsam）：既限制缓存桶数，也对总缓存词条数设 12,000 硬上限（~1.2MB）
    private static let maxCacheEntries = 56
    private static let maxTotalCachedRows = 12_000
    static let maxBigramCacheEntries = 48

    private var db: OpaquePointer?
    private var dbURL: URL?
    private var abbrStmt: OpaquePointer?
    private var t9Stmt: OpaquePointer?
    var wordExactStmt: OpaquePointer?
    var wordPrefixStmt: OpaquePointer?
    var enStmt: OpaquePointer?
    var enExactStmt: OpaquePointer?
    var sysBigramStmt: OpaquePointer?
    var wubiExactStmt: OpaquePointer?
    var wubiPrefixStmt: OpaquePointer?
    var wubiReverseStmt: OpaquePointer?
    var chaiziExactStmt: OpaquePointer?
    var chaiziPrefixStmt: OpaquePointer?
    var strokeExactStmt: OpaquePointer?
    var strokePrefixStmt: OpaquePointer?
    private var glideZhStmt: OpaquePointer?
    private(set) var maxPhraseLen: Int = 8

    let segmenter: PinyinSegmenter
    let userLexicon: UserLexicon

    private struct CacheKey: Hashable {
        let isT9: Bool
        let tokens: [String]
        let kinds: [PinyinToken.Kind]
        let locked: [String?]
        let openEnd: Bool
        let fuzzyMask: Int
        let learnThreshold: Int
        let revision: UInt64
    }

    private struct CachedRow {
        let word: String
        let py: String
        let lp: Double
        let exact: Bool
        let isUser: Bool
    }

    private var cache: [CacheKey: [CachedRow]] = [:]
    private var cacheOrder: [CacheKey] = []
    private var totalCachedRows: Int = 0

    var sysBigramCache: [String: [(next: String, bonus: Double)]] = [:]
    var sysBigramOrder: [String] = []
    /// 递归并发锁：保护只读 SQLite 复用预处理语句与内存缓存，防止预热/打字/内存警告并发竞态
    let engineLock = NSRecursiveLock()

    init(databaseURL: URL? = nil, userLexicon: UserLexicon = UserLexicon()) {
        self.userLexicon = userLexicon
        self.segmenter = PinyinSegmenter()

        let resolvedURL = databaseURL ?? Bundle.main.url(forResource: "pinyin", withExtension: "sqlite")
        self.dbURL = resolvedURL
        if let resolvedURL {
            openSystemDict(at: resolvedURL)
        }
        SupplementLexicon.shared.ensureLoaded(nearDatabaseURL: resolvedURL)
    }

    deinit {
        if let abbrStmt { sqlite3_finalize(abbrStmt) }
        if let t9Stmt { sqlite3_finalize(t9Stmt) }
        if let wordExactStmt { sqlite3_finalize(wordExactStmt) }
        if let wordPrefixStmt { sqlite3_finalize(wordPrefixStmt) }
        if let enStmt { sqlite3_finalize(enStmt) }
        if let enExactStmt { sqlite3_finalize(enExactStmt) }
        if let sysBigramStmt { sqlite3_finalize(sysBigramStmt) }
        if let wubiExactStmt { sqlite3_finalize(wubiExactStmt) }
        if let wubiPrefixStmt { sqlite3_finalize(wubiPrefixStmt) }
        if let wubiReverseStmt { sqlite3_finalize(wubiReverseStmt) }
        if let chaiziExactStmt { sqlite3_finalize(chaiziExactStmt) }
        if let chaiziPrefixStmt { sqlite3_finalize(chaiziPrefixStmt) }
        if let strokeExactStmt { sqlite3_finalize(strokeExactStmt) }
        if let strokePrefixStmt { sqlite3_finalize(strokePrefixStmt) }
        if let glideZhStmt { sqlite3_finalize(glideZhStmt) }
        if let db { sqlite3_close(db) }
    }

    private func openSystemDict(at url: URL) {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        self.db = handle
        sqlite3_exec(handle, "PRAGMA mmap_size = 0; PRAGMA cache_size = -1024;", nil, nil, nil)

        var metaStmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, "SELECT value FROM meta WHERE key = 'max_len'", -1, &metaStmt, nil) == SQLITE_OK,
           let metaStmt {
            if sqlite3_step(metaStmt) == SQLITE_ROW, let ptr = sqlite3_column_text(metaStmt, 0) {
                maxPhraseLen = max(4, min(8, Int(String(cString: ptr)) ?? 8))
            }
            sqlite3_finalize(metaStmt)
        }

        // 完整覆盖所有首字母缩写桶（abbr 最大桶 915 条，t9_abbr 最大桶 '99' 为 7,689 条），
        // 彻底根治九宫格与单音节生僻字因 SQL LIMIT 过小导致的漏字/缺词问题！
        sqlite3_prepare_v2(handle, "SELECT word, py, lp FROM dict WHERE abbr = ? ORDER BY lp DESC LIMIT 3000", -1, &abbrStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word, py, lp FROM dict WHERE t9_abbr = ? ORDER BY lp DESC LIMIT 8000", -1, &t9Stmt, nil)
        sqlite3_prepare_v2(handle, "SELECT lp FROM glide_dict WHERE word = ? ORDER BY lp DESC LIMIT 1", -1, &wordExactStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word FROM glide_dict WHERE word > ? AND word < ? AND lp > -13.0", -1, &wordPrefixStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word FROM en_dict WHERE lower >= ? AND lower < ? ORDER BY rank DESC LIMIT ?", -1, &enStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word FROM en_dict WHERE lower = ? LIMIT 1", -1, &enExactStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT next, bonus FROM sys_bigrams WHERE prev = ? ORDER BY bonus DESC LIMIT 128", -1, &sysBigramStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word FROM wubi WHERE code = ? ORDER BY weight DESC, ord ASC LIMIT ?", -1, &wubiExactStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word, code FROM wubi WHERE code > ? AND code < ? ORDER BY weight DESC, ord ASC LIMIT ?", -1, &wubiPrefixStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT code FROM wubi WHERE word = ? ORDER BY length(code) ASC, ord ASC LIMIT 6", -1, &wubiReverseStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word, py FROM chaizi WHERE code = ? ORDER BY weight DESC LIMIT ?", -1, &chaiziExactStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word, py FROM chaizi WHERE code > ? AND code < ? ORDER BY length(code) ASC, weight DESC LIMIT ?", -1, &chaiziPrefixStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word, py FROM strokes WHERE code = ? ORDER BY weight DESC LIMIT ?", -1, &strokeExactStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT word, py FROM strokes WHERE code > ? AND code < ? GROUP BY word, py ORDER BY MIN(length(code)) ASC, MAX(weight) DESC, word ASC LIMIT ?", -1, &strokePrefixStmt, nil)
        sqlite3_prepare_v2(handle, "SELECT py_flat, py, word, lp FROM glide_dict WHERE first_c = ? AND last_c = ? ORDER BY lp DESC LIMIT 56", -1, &glideZhStmt, nil)
    }

    func invalidateCache() {
        engineLock.lock()
        defer { engineLock.unlock() }
        cache.removeAll(keepingCapacity: true)
        cacheOrder.removeAll(keepingCapacity: true)
        totalCachedRows = 0
    }

    /// 响应 iOS `didReceiveMemoryWarning()`，主动清空查询与二元缓存并释放 SQLite 页缓存，严防 Jetsam 杀掉键盘扩展。
    func releaseMemory() {
        engineLock.lock()
        defer { engineLock.unlock() }
        cache.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
        totalCachedRows = 0
        sysBigramCache.removeAll(keepingCapacity: false)
        sysBigramOrder.removeAll(keepingCapacity: false)
        segmenter.clearCache()
        userLexicon.releaseMemory()
        SupplementLexicon.shared.releaseMemory()
        if let db { sqlite3_db_release_memory(db) }
    }

    // MARK: - 26键查询（全拼 + 7种双拼 + 儿化音 + 光标上文消歧 + 中英排位 + 4路纠错）

    func query(
        raw: String,
        settings: LingxiSettings,
        contextBeforeCursor: String? = nil,
        limit: Int = 128,
        cancellationCheck: () -> Bool = { false },
        geoContext: GeoLocationContext? = nil
    ) -> (tokens: [PinyinToken], candidates: [PinyinCandidate], correctedHint: String?) {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard !cancellationCheck() else { return ([], [], nil) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], [], nil) }
        let lower = trimmed.lowercased()
        let geoSnapshot = settings.geoLocationBoostEnabled ? (geoContext ?? GeoLocationContext.load()) : GeoLocationContext()

        // 0. 中英数混输直出（含内嵌数字如 mingtian3dianjian -> 明天3点见，或含非法拼音段的常见英文缩写如 fayigepdfgeiwo -> 发一个PDF给我）
        let effectiveScheme: InputScheme = settings.inputScheme.isWubi ? .quanpin : settings.inputScheme
        if effectiveScheme == .quanpin && !lower.hasPrefix("v") && lower.count >= 3 && lower.contains(where: \.isNumber),
           let mixed = attemptMixedChineseDigitEnglishDecode(
                raw: trimmed,
                settings: settings,
                contextBeforeCursor: contextBeforeCursor,
                cancellationCheck: cancellationCheck
           ) {
            guard !cancellationCheck() else { return ([], [], nil) }
            return (mixed.tokens, mixed.candidates, nil)
        }

        let ctxMap = settings.bigramPredictionEnabled
            ? contextBonusMap(from: contextBeforeCursor, userLearning: settings.userLearningEnabled)
            : [:]
        let segs = segmenter.segmentations(raw: trimmed, scheme: effectiveScheme)
        guard !cancellationCheck() else { return ([], [], nil) }
        // 单音节放宽至 420（100% 覆盖规范字+生僻字），多音节长输入放宽至 260（确保打很多字时首音节单字仍完整保留 140+ 字不截断！）
        let isSingleSyllableQuery = segs.contains { $0.count == 1 }
        let effectiveLimit: Int
        if limit >= 64 {
            effectiveLimit = isSingleSyllableQuery ? max(limit, 420) : max(limit, 260)
        } else {
            effectiveLimit = limit
        }
        var (bestSeg, out) = evaluateSegmentations(
            segs,
            isT9: false,
            settings: settings,
            contextMap: ctxMap,
            rawContext: contextBeforeCursor,
            limit: effectiveLimit,
            cancellationCheck: cancellationCheck
        )
        guard !cancellationCheck() else { return ([], [], nil) }

        let hasInvalid = bestSeg.contains { $0.kind == .invalid }
        let hasNonCompleteCluster: Bool = {
            var run = 0
            for t in bestSeg {
                if t.kind != .complete {
                    run += 1
                    if run >= 2 { return true }
                } else {
                    run = 0
                }
            }
            return false
        }()
        let allInitials = !bestSeg.isEmpty && bestSeg.allSatisfy { $0.raw.count == 1 }
        let allComplete = !bestSeg.isEmpty && bestSeg.allSatisfy { $0.kind == .complete }
        let hasAwkwardPartial = bestSeg.count >= 2 && !allInitials && bestSeg.contains { $0.kind == .partial }

        // 1. 儿化音：wanr -> wan'er(玩儿), zher -> zhe'er(这儿), yidianr -> 一点儿, haowanr -> 好玩儿
        if effectiveScheme == .quanpin,
           lower.count >= 3,
           lower.hasSuffix("r"),
           !allComplete,
           !lower.contains("'") {
            let erRaw = String(lower.dropLast()) + "'er"
            let erSegs = segmenter.segmentations(raw: erRaw, scheme: .quanpin, cacheResult: false)
                .filter { $0.allSatisfy { $0.kind == .complete } }
            if !erSegs.isEmpty {
                let (_, erOut) = evaluateSegmentations(
                    erSegs,
                    isT9: false,
                    settings: settings,
                    contextMap: ctxMap,
                    limit: 8,
                    cancellationCheck: cancellationCheck
                )
                let erHits = erOut.filter { $0.word.hasSuffix("儿") }.map {
                    PinyinCandidate(word: $0.word, py: $0.py, lp: $0.lp, consumed: trimmed.count, isExact: true, source: $0.source)
                }
                if !erHits.isEmpty {
                    let erSet = Set(erHits.map(\.word))
                    out = erHits + out.filter { !erSet.contains($0.word) }
                }
            }
        }

        // 2. 英文精确词直出排位（WowType 规则）：
        //    - 非合法全拼（github/wechat/deepseek/iphone）直接排第 1 位，跳过无谓拼音纠错；
        //    - 同时是合法全拼的英文词（like/danger）留前 5 位给中文，精确放第 6 位（index 5）。
        let exactEn = (settings.smartEnglishCandidate && effectiveScheme == .quanpin) ? exactEnglish(for: lower) : nil
        if let exactEn, !allComplete {
            let strongInitialHit = allInitials && (out.first.map { $0.isExact && $0.lp > -11.5 } ?? false)
            if !strongInitialHit {
                let enCand = PinyinCandidate(word: exactEn, py: "", lp: 5.0, consumed: trimmed.count, isExact: true, source: .englishDirect)
                out = [enCand] + out.filter { $0.word != exactEn }
                guard !cancellationCheck() else { return ([], [], nil) }
                return (bestSeg, Array(out.prefix(effectiveLimit)), nil)
            }
        }

        // 3. 智能 4 路容错 + 合法全拼换位/鼻音/末位邻键容错（严格保护正常成句不被邻键误劫持，仅对 <=4 音节执行高速查表）
        var correctedHint: String?
        if settings.typoCorrectionEnabled && effectiveScheme == .quanpin && !trimmed.contains("'"),
           !lower.hasPrefix("v"),
           (3...16).contains(trimmed.count) {
            if hasInvalid || hasAwkwardPartial {
                if let fix = attemptTypoFix(
                    raw: lower,
                    rawSeg: bestSeg,
                    settings: settings,
                    contextMap: ctxMap,
                    cancellationCheck: cancellationCheck
                ) {
                    let rawTopLP = out.first?.lp ?? -Double.infinity
                    // 仅含合法混简拼（无 invalid）时，需命中高频词 (> -11.5) 才覆盖，避免「拥吻」抢走「用中文」
                    let allowPromote = hasInvalid || (fix.topLP > -11.5 && fix.topLP - 3.8 > rawTopLP)
                    if allowPromote {
                        correctedHint = PinyinSegmenter.displayPinyin(for: fix.seg)
                        let promoted = fix.cands.prefix(3).map {
                            PinyinCandidate(word: $0.word, py: $0.py, lp: $0.lp, consumed: trimmed.count, isExact: false, source: $0.source)
                        }
                        let promotedSet = Set(promoted.map(\.word))
                        out = promoted + out.filter { !promotedSet.contains($0.word) }
                    }
                }
            } else if allComplete && (2...4).contains(bestSeg.count) && trimmed.count <= 14 {
                let rawIsExact = out.first?.isExact ?? false
                let rawTopLP = out.first?.lp ?? -25.0
                let hasStrongExact = rawIsExact && rawTopLP > -12.5
                if !hasStrongExact {
                    // 3a. 换位（meiyuo -> 没有）+ 前后鼻音单 g 误敲（shengme -> 什么, penyou -> 朋友）+ 平翘舌模糊兜底
                    if let strongFix = attemptCompleteSwapOrNasalFix(
                        raw: lower,
                        bestSeg: bestSeg,
                        rawIsExact: rawIsExact,
                        rawTopLP: rawTopLP,
                        settings: settings,
                        contextMap: ctxMap,
                        cancellationCheck: cancellationCheck
                    ) {
                        let cand = PinyinCandidate(
                            word: strongFix.cand.word,
                            py: strongFix.cand.py,
                            lp: strongFix.cand.lp,
                            consumed: trimmed.count,
                            isExact: false,
                            source: strongFix.cand.source
                        )
                        if strongFix.promoteToFirst {
                            correctedHint = PinyinSegmenter.displayPinyin(for: strongFix.seg)
                            out = [cand] + out.filter { $0.word != cand.word }
                        } else if !out.prefix(2).contains(where: { $0.word == cand.word }) {
                            out = out.filter { $0.word != cand.word }
                            out.insert(cand, at: min(1, out.count))
                        }
                    } else if bestSeg.count == 2 {
                        // 3b. 末位邻键高频词放第 2 位（tianqu -> [天区, 天气]，保护精确首词）
                        if let adjCand = attemptTailAdjacentFix(
                            raw: lower,
                            rawTopLP: rawTopLP,
                            settings: settings,
                            contextMap: ctxMap,
                            cancellationCheck: cancellationCheck
                        ),
                           !out.prefix(2).contains(where: { $0.word == adjCand.word }) {
                            out.insert(adjCand, at: min(1, out.count))
                        }
                    }
                }
            }
        }

        // 3.5 单音节平翘舌/前后鼻音温和兜底（如未开模糊音时打 ze 也能在第 4~5 位看到「这」，打 si 能看到「是」，打 zi 能看到「只/知」）
        if settings.fuzzyFallbackEnabled && effectiveScheme == .quanpin && allComplete && bestSeg.count == 1 {
            let syl = bestSeg[0].text
            var fuzzyAlts: [String] = []
            for (dg, sg) in [("zh", "z"), ("ch", "c"), ("sh", "s")] {
                if syl.hasPrefix(dg) {
                    fuzzyAlts.append(sg + String(syl.dropFirst(2)))
                } else if syl.hasPrefix(sg) {
                    fuzzyAlts.append(dg + String(syl.dropFirst(1)))
                }
            }
            for (finA, finB) in [("ang", "an"), ("eng", "en"), ("ing", "in")] {
                if syl.hasSuffix(finA) {
                    fuzzyAlts.append(String(syl.dropLast(3)) + finB)
                } else if syl.hasSuffix(finB) {
                    fuzzyAlts.append(String(syl.dropLast(2)) + finA)
                }
            }
            // 保护单音节歧义精确多字词（如 xian -> 索引 3 的「西安」），避免在不同 limit 下被兜底单字挤出 Top-5
            var insertPos = min(3, out.count)
            while insertPos < out.count && out[insertPos].isExact && out[insertPos].word.count >= 2 {
                insertPos += 1
            }
            var existingWords = Set(out.map(\.word))
            for alt in fuzzyAlts where segmenter.validSyllables.contains(alt) {
                let altTok = PinyinToken(text: alt, raw: trimmed, kind: .complete, end: trimmed.count)
                let hits = lookup(tokens: [altTok], start: 0, end: 1, openEnd: false, isT9: false, settings: settings)
                for h in hits.prefix(2) where h.word.count == 1 && h.lp > -8.6 && existingWords.insert(h.word).inserted {
                    let fallbackCand = PinyinCandidate(
                        word: h.word,
                        py: h.py,
                        lp: h.lp - 1.5,
                        consumed: trimmed.count,
                        isExact: false,
                        source: .dictionary
                    )
                    out.insert(fallbackCand, at: min(insertPos, out.count))
                    insertPos += 1
                }
            }
        }

        // 4. 合法全拼同时又是英文词（like / danger）排第 6 位（index 5）
        if let exactEn, allComplete {
            let enCand = PinyinCandidate(word: exactEn, py: "", lp: -20.0, consumed: trimmed.count, isExact: false, source: .englishDirect)
            out = out.filter { $0.word != exactEn }
            out.insert(enCand, at: min(5, out.count))
        }

        // 4.5 中英内嵌缩写混输（如 fayigepdfgeiwo -> 发一个PDF给我）：放在常规纠错之后，不劫持正常中文错拼纠错
        if effectiveScheme == .quanpin && (hasInvalid || hasNonCompleteCluster) && lower.count >= 5 && correctedHint == nil,
           let mixed = attemptMixedChineseDigitEnglishDecode(
                raw: trimmed,
                settings: settings,
                contextBeforeCursor: contextBeforeCursor,
                cancellationCheck: cancellationCheck
           ) {
            let mixedWords = Set(mixed.candidates.map(\.word))
            out = mixed.candidates + out.filter { !mixedWords.contains($0.word) }
        }

        // 5. 实时地理位置与周边 POI 动态提权（当前所在城市/区县/街道/商圈/车站精准命中，不劫持日常短词）
        if settings.geoLocationBoostEnabled && effectiveScheme == .quanpin && !lower.hasPrefix("v") {
            let geoHits = geoSnapshot.matchCandidates(rawInput: lower, isT9: false, limit: 3)
            if !geoHits.isEmpty {
                let cleanLower = lower.replacingOccurrences(of: "'", with: "")
                var promotedTop: [PinyinCandidate] = []
                var promotedSecondary: [PinyinCandidate] = []
                for entry in geoHits {
                    let flatPy = entry.pinyin.replacingOccurrences(of: "'", with: "")
                    let isFullExact = (flatPy == cleanLower)
                    let isLongAbbrExact = (entry.abbr == cleanLower && cleanLower.count >= 4)
                    let cand = PinyinCandidate(
                        word: entry.word,
                        py: entry.pinyin,
                        lp: entry.boostScore,
                        consumed: trimmed.count,
                        isExact: isFullExact,
                        source: .userLearned
                    )
                    if isFullExact || isLongAbbrExact {
                        promotedTop.append(cand)
                    } else {
                        promotedSecondary.append(cand)
                    }
                }
                let injectedSet = Set((promotedTop + promotedSecondary).map(\.word))
                out = out.filter { !injectedSet.contains($0.word) }
                if !promotedTop.isEmpty {
                    out = promotedTop + out
                }
                if !promotedSecondary.isEmpty {
                    let insertIdx = min(max(2, promotedTop.count + 1), out.count)
                    out.insert(contentsOf: promotedSecondary, at: insertIdx)
                }
            }
        }

        guard !cancellationCheck() else { return ([], [], nil) }
        return (bestSeg, Array(out.prefix(effectiveLimit)), correctedHint)
    }

    // MARK: - 滑行输入词候选桶检索 (供 GlideTypingDecoder 调用)

    func fetchGlidePool(
        startKeys: [Character],
        endKeys: [Character],
        isEnglish: Bool
    ) -> [(pyFlat: String, py: String, word: String, lp: Double)] {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard !startKeys.isEmpty, !endKeys.isEmpty else { return [] }
        var out: [(String, String, String, Double)] = []

        if isEnglish {
            guard let stmt = enStmt else { return [] }
            let endSet = Set(endKeys)
            for sKey in startKeys {
                let lower = String(sKey)
                guard let scalar = lower.unicodeScalars.first,
                      let nextScalar = UnicodeScalar(scalar.value + 1) else { continue }
                let upper = String(nextScalar)
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                lower.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
                upper.withCString { sqlite3_bind_text(stmt, 2, $0, -1, Self.sqliteTransient) }
                sqlite3_bind_int(stmt, 3, 220)
                var rankIdx = 0
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let ptr = sqlite3_column_text(stmt, 0) else { continue }
                    let word = String(cString: ptr)
                    let lw = word.lowercased()
                    rankIdx += 1
                    if lw.count >= 2, let lastC = lw.last, endSet.contains(lastC) {
                        let pseudoLP = -8.0 - Double(rankIdx) * 0.03
                        out.append((lw, "", word, pseudoLP))
                    }
                }
            }
        } else {
            guard let stmt = glideZhStmt else { return [] }
            for sKey in startKeys {
                let sStr = String(sKey)
                for eKey in endKeys {
                    let eStr = String(eKey)
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    sStr.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
                    eStr.withCString { sqlite3_bind_text(stmt, 2, $0, -1, Self.sqliteTransient) }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        guard let pfPtr = sqlite3_column_text(stmt, 0),
                              let pPtr = sqlite3_column_text(stmt, 1),
                              let wPtr = sqlite3_column_text(stmt, 2) else { continue }
                        let lp = sqlite3_column_double(stmt, 3)
                        out.append((String(cString: pfPtr), String(cString: pPtr), String(cString: wPtr), lp))
                    }
                }
            }
        }
        return out
    }

    // MARK: - T9 九宫格查询

    func queryT9(
        digits: String,
        lockedSyllables: [String],
        settings: LingxiSettings,
        contextBeforeCursor: String? = nil,
        limit: Int = 128,
        cancellationCheck: () -> Bool = { false },
        geoContext: GeoLocationContext? = nil
    ) -> (tokens: [PinyinToken], candidates: [PinyinCandidate], leftSyllables: [String]) {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard !cancellationCheck() else { return ([], [], []) }
        let geoSnapshot = settings.geoLocationBoostEnabled ? (geoContext ?? GeoLocationContext.load()) : GeoLocationContext()
        let ctxMap = settings.bigramPredictionEnabled
            ? contextBonusMap(from: contextBeforeCursor, userLearning: settings.userLearningEnabled)
            : [:]
        let segs = segmenter.t9Segmentations(digits: digits, lockedPrefixes: lockedSyllables)
        guard !cancellationCheck() else { return ([], [], []) }
        let isSingleSyllableT9 = segs.contains { $0.count == 1 }
        let effectiveLimit: Int
        if limit >= 64 {
            effectiveLimit = isSingleSyllableT9 ? max(limit, 420) : max(limit, 260)
        } else {
            effectiveLimit = limit
        }
        let (bestSeg, rawOut) = evaluateSegmentations(
            segs,
            isT9: true,
            settings: settings,
            contextMap: ctxMap,
            rawContext: contextBeforeCursor,
            limit: effectiveLimit,
            cancellationCheck: cancellationCheck
        )
        guard !cancellationCheck() else { return ([], [], []) }
        var out = rawOut
        if settings.geoLocationBoostEnabled && digits.count >= 4 {
            let geoHits = geoSnapshot.matchCandidates(rawInput: digits, isT9: true, limit: 2)
            if !geoHits.isEmpty {
                let geoCands = geoHits.map { entry in
                    PinyinCandidate(
                        word: entry.word,
                        py: entry.pinyin,
                        lp: entry.boostScore,
                        consumed: digits.count,
                        isExact: true,
                        source: .userLearned
                    )
                }
                let set = Set(geoCands.map(\.word))
                out = geoCands + out.filter { !set.contains($0.word) }
            }
        }
        let leftSyls = segmenter.candidateSyllablesForT9Prefix(digits, lockedCount: lockedSyllables.count, tokens: bestSeg)
        guard !cancellationCheck() else { return ([], [], []) }
        return (bestSeg, Array(out.prefix(effectiveLimit)), leftSyls)
    }

    func evaluateSegmentations(
        _ segs: [[PinyinToken]],
        isT9: Bool,
        settings: LingxiSettings,
        contextMap: [String: Double],
        rawContext: String? = nil,
        limit: Int,
        cancellationCheck: () -> Bool = { false }
    ) -> (bestSeg: [PinyinToken], candidates: [PinyinCandidate]) {
        guard !segs.isEmpty else { return ([], []) }

        var sentences: [PinyinCandidate] = []
        var exactFull: [PinyinCandidate] = []
        var extendedFull: [PinyinCandidate] = []
        var bestSeg = segs[0]
        var bestScore = -Double.infinity
        let hasSingleSyllableSeg = segs.contains { $0.count == 1 && $0[0].kind != .invalid }
        // 预先一次性构建上文合词集合与跨切分二元缓存，消除候选循环中高达上万次的逐词 SQLite 点查与重复查库
        let mergedPairWords = settings.bigramPredictionEnabled ? mergedPairCandidateWords(forContext: rawContext) : Set<String>()
        let mergedPairWeighted = Self.mergedPairScore * Self.contextBigramWeight
        var sharedBigramCache: [String: [String: Double]] = [:]

        for tokens in segs {
            if cancellationCheck() { break }
            let n = tokens.count
            var full = (n <= maxPhraseLen)
                ? lookup(tokens: tokens, start: 0, end: n, openEnd: true, isT9: isT9, settings: settings, cancellationCheck: cancellationCheck)
                : []
            // 关键防淹没机制：当输入本身是一个合法单音节（如 T9 `94`=yi/xi、`944`=zhi、`9826`=xuan）时，
            // 纯单键简拼切分（如 `[9,4]`、`[9,4,4]`）仅保留前 20 个超高频常用短语（如「一个」「这个」「喜欢」），
            // 严禁数千条低频简拼双字/三字词涌入 exactFull 把单音节常用字/生僻字（如 壹/薏/栀/祉/痔/煊）挤出候选池！
            if hasSingleSyllableSeg && n >= 2 && tokens.allSatisfy({ $0.kind == .partial && $0.raw.count == 1 }) {
                full = Array(full.filter { $0.isExact && $0.lp > -11.8 }.prefix(20))
            }
            let sents = (n > 1)
                ? decodeSentenceBeam(
                    tokens: tokens,
                    isT9: isT9,
                    settings: settings,
                    contextMap: contextMap,
                    sharedBigramCache: &sharedBigramCache,
                    maxAlts: 2,
                    cancellationCheck: cancellationCheck
                )
                : []
            if cancellationCheck() { break }
            sentences.append(contentsOf: sents)

            var fullBestExact = -Double.infinity
            for cand in full {
                var ctxBonus = (contextMap[cand.word] ?? 0.0) * Self.contextBigramWeight
                if settings.bigramPredictionEnabled && ctxBonus < mergedPairWeighted && cand.isExact && mergedPairWords.contains(cand.word) {
                    ctxBonus = mergedPairWeighted
                }
                let adjusted = ctxBonus > 0
                    ? PinyinCandidate(word: cand.word, py: cand.py, lp: cand.lp + ctxBonus, consumed: cand.consumed, isExact: cand.isExact, source: cand.source)
                    : cand
                if adjusted.isExact {
                    exactFull.append(adjusted)
                    if adjusted.lp > fullBestExact { fullBestExact = adjusted.lp }
                } else {
                    extendedFull.append(adjusted)
                }
            }

            let topScore = max(fullBestExact - Self.wordBoundaryPenalty, sents.first?.lp ?? -Double.infinity)
            if topScore > bestScore {
                bestScore = topScore
                bestSeg = tokens
            }
        }

        sentences.sort { $0.lp > $1.lp }
        exactFull.sort { $0.lp > $1.lp }
        extendedFull.sort { $0.lp > $1.lp }

        var uniqueSentences: [PinyinCandidate] = []
        var seenSentWords = Set<String>()
        for s in sentences where seenSentWords.insert(s.word).inserted {
            uniqueSentences.append(s)
        }
        var keptSentences: [PinyinCandidate] = []
        if let firstSent = uniqueSentences.first {
            keptSentences.append(firstSent)
            if uniqueSentences.count > 1, uniqueSentences[1].lp >= firstSent.lp - 1.5 {
                keptSentences.append(uniqueSentences[1])
            }
        }

        var output: [PinyinCandidate] = []
        var seenWords = Set<String>()
        func appendUnique(_ cand: PinyinCandidate) {
            if seenWords.insert(cand.word).inserted {
                output.append(cand)
            }
        }

        // WowType protect_exact_input：整输入正好是一个实在的精确词时，保护它排在第 1 位（不被单字拼凑或前缀补全抢走）
        let allComplete = bestSeg.allSatisfy { $0.kind == .complete }
        let protectExact = (exactFull.first.map { $0.lp > -17.0 } ?? false) && (allComplete || bestSeg.count == 1)

        if protectExact {
            for c in exactFull { appendUnique(c) }
            for c in keptSentences { appendUnique(c) }
        } else {
            if let topSent = keptSentences.first,
               exactFull.first.map({ topSent.lp > $0.lp - Self.wordBoundaryPenalty + 1e-9 }) ?? true {
                appendUnique(topSent)
            }
            for c in exactFull { appendUnique(c) }
            for c in keptSentences { appendUnique(c) }
        }

        // 单音节歧义词保护（如 xian -> 先/现/显/西安）：把双音节高权重精确词放入 Top-4
        if bestSeg.count == 1 && segs.count > 1,
           let multi = exactFull.first(where: { $0.word.count >= 2 && $0.lp > -13.5 }),
           !output.prefix(4).contains(where: { $0.word == multi.word }) {
            output.removeAll { $0.word == multi.word }
            output.insert(multi, at: min(3, output.count))
        }

        let prefixUpper = min(bestSeg.count - 1, maxPhraseLen)
        if bestSeg.count >= 2 && limit >= 12 {
            // 对齐微信/搜狗长句分字选词黄金排位：
            //   1) 整句与完整词 (exactFull / keptSentences) 居首；
            //   2) 紧跟最核心的 2~4 个前段词组（如「这里的」「这里」），方便分步组词；
            //   3) 立刻在首屏第 4~6 位放上首音节最高频单字（如「这」「我」），无需向右狂翻几十个词就能一键选单字！
            //   4) 随后展开完整首音节单字池（保底最高 140 字）与其余中间词组、前缀补全词。
            let singleChars = lookup(tokens: bestSeg, start: 0, end: 1, openEnd: false, isT9: isT9, settings: settings, cancellationCheck: cancellationCheck)
                .filter { $0.word.count == 1 }
            let guaranteedSingleQuota = min(singleChars.count, max(36, min(160, (limit * 3) / 5)))

            var primaryPrefixes: [PinyinCandidate] = []
            var secondaryPrefixes: [PinyinCandidate] = []
            if prefixUpper >= 2 {
                for k in stride(from: prefixUpper, through: 2, by: -1) {
                    let prefixCands = lookup(tokens: bestSeg, start: 0, end: k, openEnd: false, isT9: isT9, settings: settings, cancellationCheck: cancellationCheck)
                    // 最长前段与双字前段各提取 1~2 个精品词放在首屏单字之前，其余后置避免淹没单字
                    let frontCap = (k == 2) ? 2 : (k == prefixUpper ? 1 : 0)
                    let tierCap = (k >= 4) ? 3 : (k == 3 ? 4 : 6)
                    for (idx, c) in prefixCands.prefix(tierCap).enumerated() {
                        if idx < frontCap && primaryPrefixes.count < 3 {
                            primaryPrefixes.append(c)
                        } else {
                            secondaryPrefixes.append(c)
                        }
                    }
                    if prefixCands.count > tierCap {
                        secondaryPrefixes.append(contentsOf: prefixCands.dropFirst(tierCap).prefix(10))
                    }
                }
            }

            // 先放至多 3 个最常用前段词组（确保整句+常用词后紧邻首屏单字！）
            for c in primaryPrefixes {
                if output.count >= 4 { break }
                appendUnique(c)
            }

            // 首屏直出首音节前 4 个核心单字（如打 zhelidedongxi 首屏直接可见「这」「着」，实现丝滑逐字/分步上屏！）
            let firstScreenSingleCount = min(4, guaranteedSingleQuota)
            for c in singleChars.prefix(firstScreenSingleCount) { appendUnique(c) }

            // 紧随其后放次级前段词组与少量高分前缀补全
            for c in primaryPrefixes { appendUnique(c) }
            for c in secondaryPrefixes.prefix(8) {
                if output.count < max(8, limit - guaranteedSingleQuota) {
                    appendUnique(c)
                }
            }
            for c in extendedFull.prefix(8) {
                if output.count < max(8, limit - guaranteedSingleQuota) {
                    appendUnique(c)
                }
            }

            // 追加全部保底单字（最高 160 字），保证展开面板「只看单字」即使在 10 音节长句下也能找到所有常用字与次常用字！
            if guaranteedSingleQuota > firstScreenSingleCount {
                for c in singleChars[firstScreenSingleCount..<guaranteedSingleQuota] {
                    appendUnique(c)
                }
            }

            // 用剩余配额回填其余词组、扩展补全与生僻单字
            for c in secondaryPrefixes.dropFirst(8) {
                if output.count >= limit { break }
                appendUnique(c)
            }
            for c in extendedFull.dropFirst(8) {
                if output.count >= limit { break }
                appendUnique(c)
            }
            if singleChars.count > guaranteedSingleQuota {
                for c in singleChars.dropFirst(guaranteedSingleQuota) {
                    if output.count >= limit { break }
                    appendUnique(c)
                }
            }
        } else {
            for c in extendedFull { appendUnique(c) }
            if prefixUpper >= 1 {
                for k in stride(from: prefixUpper, through: 1, by: -1) {
                    let prefixCands = lookup(tokens: bestSeg, start: 0, end: k, openEnd: false, isT9: isT9, settings: settings, cancellationCheck: cancellationCheck)
                    for c in prefixCands { appendUnique(c) }
                    if output.count >= limit { break }
                }
            }
        }

        return (bestSeg, Array(output.prefix(limit)))
    }

    // MARK: - 片段查询

    func lookup(
        tokens: [PinyinToken],
        start: Int,
        end: Int,
        openEnd: Bool,
        isT9: Bool,
        settings: LingxiSettings,
        maxResults: Int? = nil,
        cancellationCheck: () -> Bool = { false }
    ) -> [PinyinCandidate] {
        let span = Array(tokens[start..<end])
        if span.contains(where: { $0.kind == .invalid }) {
            return []
        }

        let fuzzyMask = isT9 ? 0 : fuzzyBitmask(settings.fuzzy)
        let learnThreshold = settings.userLearningEnabled ? max(1, settings.autoLearnThreshold) : 0
        let revision = userLexicon.cacheRevision
        let key = CacheKey(
            isT9: isT9,
            tokens: span.map(\.text),
            kinds: span.map(\.kind),
            locked: span.map(\.lockedSyllable),
            openEnd: openEnd,
            fuzzyMask: fuzzyMask,
            learnThreshold: learnThreshold,
            revision: revision
        )

        let cachedRows: [CachedRow]
        if let hit = cache[key] {
            // LRU：命中提升至队尾，避免高频音节桶按 FIFO 被误淘汰
            if cacheOrder.last != key { cacheOrder.removeAll { $0 == key }; cacheOrder.append(key) }
            cachedRows = hit
        } else if !openEnd,
                  let openKey = Optional(CacheKey(
                      isT9: isT9,
                      tokens: key.tokens,
                      kinds: key.kinds,
                      locked: key.locked,
                      openEnd: true,
                      fuzzyMask: fuzzyMask,
                      learnThreshold: learnThreshold,
                      revision: revision
                  )),
                  let openHit = cache[openKey] {
            // 复用已缓存的 openEnd=true 超集桶并过滤 exact 行，避免同一片段重复全桶扫描 SQLite
            if cacheOrder.last != openKey { cacheOrder.removeAll { $0 == openKey }; cacheOrder.append(openKey) }
            cachedRows = openHit.filter(\.exact)
        } else {
            cachedRows = fetchRows(span: span, openEnd: openEnd, isT9: isT9, settings: settings, cancellationCheck: cancellationCheck)
            if cancellationCheck() { return [] }
            storeInCache(key: key, rows: cachedRows)
        }

        let consumed = span.last?.end ?? 0
        let rowsSlice = maxResults.map { cachedRows.prefix($0) } ?? cachedRows[...]
        return rowsSlice.map {
            PinyinCandidate(
                word: $0.word,
                py: $0.py,
                lp: $0.lp,
                consumed: consumed,
                isExact: $0.exact,
                source: $0.isUser ? .userLearned : .dictionary
            )
        }
    }

    private func storeInCache(key: CacheKey, rows: [CachedRow]) {
        // 单次极端超大桶跳过缓存，防止单个九宫格桶瞬间占满内存预算；上限内的大桶（如 99 桶 7,689 行）按 LRU 整体缓存
        guard rows.count <= Self.maxTotalCachedRows else { return }
        if let existing = cache.removeValue(forKey: key) {
            totalCachedRows = max(0, totalCachedRows - existing.count)
            cacheOrder.removeAll { $0 == key }
        }
        while (cache.count >= Self.maxCacheEntries || totalCachedRows + rows.count > Self.maxTotalCachedRows),
              let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            if let removed = cache.removeValue(forKey: oldest) {
                totalCachedRows = max(0, totalCachedRows - removed.count)
            }
        }
        cache[key] = rows
        cacheOrder.append(key)
        totalCachedRows += rows.count
    }

    private func fetchRows(
        span: [PinyinToken],
        openEnd: Bool,
        isT9: Bool,
        settings: LingxiSettings,
        cancellationCheck: () -> Bool = { false }
    ) -> [CachedRow] {
        let abbrs: [String]
        if isT9 {
            let t9Abbr = span.compactMap { tok -> Character? in
                if let locked = tok.lockedSyllable, let first = locked.first {
                    return PinyinSegmenter.t9Code(for: String(first)).first
                }
                return tok.text.first
            }
            abbrs = t9Abbr.count == span.count ? [String(t9Abbr)] : []
        } else {
            abbrs = expandedAbbrs(for: span, fuzzy: settings.fuzzy)
        }
        guard !abbrs.isEmpty else { return [] }

        var exactRows: [CachedRow] = []
        var extendedRows: [CachedRow] = []
        var bestByWord: [String: CachedRow] = [:]

        func matchSpan(py: String) -> (exact: Bool, usedFuzzy: Bool, compPenalty: Double)? {
            var allExact = true
            var usedFuzzy = false
            var compPenalty = 0.0
            var idx = 0
            var segStart = py.startIndex
            let endIdx = py.endIndex

            while segStart < endIdx {
                while segStart < endIdx && py[segStart] == "'" {
                    segStart = py.index(after: segStart)
                }
                guard segStart < endIdx else { break }
                var segEnd = segStart
                while segEnd < endIdx && py[segEnd] != "'" {
                    segEnd = py.index(after: segEnd)
                }
                guard idx < span.count else { return nil }
                let tok = span[idx]
                let syl = py[segStart..<segEnd]
                let allowPrefix = openEnd && idx == span.count - 1
                let match = isT9
                    ? matchT9Token(tok, syllable: syl, allowPrefix: allowPrefix)
                    : match26Token(tok, syllable: syl, allowPrefix: allowPrefix, fuzzy: settings.fuzzy)
                guard match.matched else { return nil }
                allExact = allExact && match.exact
                usedFuzzy = usedFuzzy || match.usedFuzzy
                // WowType 补全长度惩罚：多字母残缺音节（如 weish 中的 sh）按缺失字母数扣分，让「为啥」胜过「卫生」
                if !isT9 && tok.kind == .partial && tok.text.count >= 2 && syl.count > tok.text.count {
                    compPenalty += Self.partialCompletionPenalty * Double(syl.count - tok.text.count)
                }
                idx += 1
                segStart = segEnd
            }
            guard idx == span.count else { return nil }
            return (allExact, usedFuzzy, compPenalty)
        }

        func recordMatched(word: String, py: String, baseLP: Double, isUser: Bool, match: (exact: Bool, usedFuzzy: Bool, compPenalty: Double)) {
            let finalLP = baseLP + (match.usedFuzzy ? Self.fuzzyPenalty : 0.0) - match.compPenalty
            let row = CachedRow(word: word, py: py, lp: finalLP, exact: match.exact, isUser: isUser)
            if let existing = bestByWord[word] {
                // 致命缺陷修复：精确音节匹配 (exact == true) 必须永远优先于开放前缀补全 (exact == false)！
                // 此前仅比较 existing.lp >= row.lp，导致「这」(zhei -6.064) 在 openEnd=true 时先把「这」锁死为 exact=false，
                // 随后真正的精确匹配「这」(zhe -6.064) 因 lp 相等被直接丢弃，致使打 zhe 时「这」沉到 90+ 生僻字之后彻底打不出来！
                // 同理修复「嗯」(eng 遮蔽 en)、「称」(cheng 遮蔽 chen)、「得」(dei 遮蔽 de) 等全部 23 组多音前缀遮蔽问题！
                if existing.exact && !row.exact {
                    return
                }
                if existing.exact == row.exact && existing.lp >= row.lp {
                    return
                }
            }
            bestByWord[word] = row
        }

        func consider(word: String, py: String, baseLP: Double, isUser: Bool) {
            guard let matched = matchSpan(py: py) else { return }
            recordMatched(word: word, py: py, baseLP: baseLP, isUser: isUser, match: matched)
        }

        var userBoostByKey: [String: Double] = [:]
        let applyNegativeImmunity = settings.userLearningEnabled && userLexicon.hasNegativePenalties
        if settings.userLearningEnabled {
            for u in userLexicon.lookup(abbrList: abbrs, isT9: isT9, minFrequency: settings.autoLearnThreshold) {
                userBoostByKey["\(u.word)|\(u.py)"] = u.boost
                guard let matched = matchSpan(py: u.py) else { continue }
                let penalty = applyNegativeImmunity ? userLexicon.rejectionPenalty(word: u.word, py: u.py) : 0.0
                recordMatched(word: u.word, py: u.py, baseLP: -10.5 + u.boost - penalty, isUser: true, match: matched)
            }
        }

        let stmt = isT9 ? t9Stmt : abbrStmt
        if let stmt {
            for abbr in abbrs {
                if cancellationCheck() { return [] }
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                abbr.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
                var scannedRows = 0
                while sqlite3_step(stmt) == SQLITE_ROW {
                    scannedRows += 1
                    if scannedRows & 127 == 0 && cancellationCheck() { sqlite3_reset(stmt); return [] }
                    guard let pPtr = sqlite3_column_text(stmt, 1) else { continue }
                    let py = String(cString: pPtr)
                    // 先按音节匹配过滤再分配 word 字符串与查罚分锁，避免大桶（如 T9 '99' 7,689 行）>95% 未命中行白费开销
                    guard let matched = matchSpan(py: py) else { continue }
                    guard let wPtr = sqlite3_column_text(stmt, 0) else { continue }
                    let word = String(cString: wPtr)
                    let lp = sqlite3_column_double(stmt, 2)
                    let boost = userBoostByKey.isEmpty ? 0.0 : (userBoostByKey["\(word)|\(py)"] ?? 0.0)
                    let penalty = applyNegativeImmunity ? userLexicon.rejectionPenalty(word: word, py: py) : 0.0
                    recordMatched(word: word, py: py, baseLP: lp + boost - penalty, isUser: boost > 0, match: matched)
                }
            }
        }

        // 合并轻量补充词包：现代口语热词 + 四字成语 + Unicode BMP 全量扩展生僻单字（如 幵/龘/人名古籍字）
        for abbr in abbrs {
            for item in SupplementLexicon.shared.phrases(forAbbr: abbr, isT9: isT9, nearDatabaseURL: dbURL) {
                guard let matched = matchSpan(py: item.py) else { continue }
                let boost = userBoostByKey.isEmpty ? 0.0 : (userBoostByKey["\(item.word)|\(item.py)"] ?? 0.0)
                let penalty = applyNegativeImmunity ? userLexicon.rejectionPenalty(word: item.word, py: item.py) : 0.0
                recordMatched(word: item.word, py: item.py, baseLP: item.lp + boost - penalty, isUser: boost > 0, match: matched)
            }
        }
        if span.count == 1 {
            let tok = span[0]
            func appendRareChars(for syl: String) {
                let rareStr = SupplementLexicon.shared.rareCharacters(forSyllable: syl, nearDatabaseURL: dbURL)
                guard !rareStr.isEmpty else { return }
                var idx = 0
                for ch in rareStr {
                    let w = String(ch)
                    let boost = userBoostByKey.isEmpty ? 0.0 : (userBoostByKey["\(w)|\(syl)"] ?? 0.0)
                    let penalty = applyNegativeImmunity ? userLexicon.rejectionPenalty(word: w, py: syl) : 0.0
                    let baseLP = (boost > 0) ? (-10.5 + boost - penalty) : (-22.0 - Double(idx) * 0.008 - penalty)
                    consider(word: w, py: syl, baseLP: baseLP, isUser: boost > 0)
                    idx += 1
                }
            }
            if !isT9 && !settings.fuzzy.isAnyEnabled {
                if tok.kind != .invalid && PinyinSyllables.allSet.contains(tok.text) {
                    appendRareChars(for: tok.text)
                }
            } else if isT9, let locked = tok.lockedSyllable {
                if tok.kind != .invalid && PinyinSyllables.allSet.contains(locked) {
                    appendRareChars(for: locked)
                }
            } else {
                for syl in PinyinSyllables.all {
                    let match = isT9
                        ? matchT9Token(tok, syllable: syl[...], allowPrefix: false)
                        : match26Token(tok, syllable: syl[...], allowPrefix: false, fuzzy: settings.fuzzy)
                    guard match.matched && match.exact else { continue }
                    // 纯单声母简拼（如仅敲下 'y' 或 T9 '9' 且并非完整音节）不展开上千生僻单字；敲定完整音节（如 yi / jian / da / 94 / 5426）时 100% 完整返回！
                    if tok.kind == .partial && tok.lockedSyllable == nil && syl != tok.text {
                        if isT9 && (segmenter.sylToT9[syl] ?? PinyinSegmenter.t9Code(for: syl)) != tok.text {
                            continue
                        } else if !isT9 {
                            continue
                        }
                    }
                    appendRareChars(for: syl)
                }
            }
        }

        for row in bestByWord.values {
            if row.exact { exactRows.append(row) }
            else { extendedRows.append(row) }
        }
        exactRows.sort { $0.lp > $1.lp }
        extendedRows.sort { $0.lp > $1.lp }
        return exactRows + extendedRows
    }
}
