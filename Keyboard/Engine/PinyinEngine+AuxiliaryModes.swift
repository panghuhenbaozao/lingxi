import Foundation
import SQLite3

extension PinyinEngine {
    // MARK: - 五笔 86（固定表序、剩余码提示、四码唯一自动上屏、z 临时拼音与五笔编码反查）

    func queryWubi(
        raw: String,
        settings: LingxiSettings,
        contextBeforeCursor: String? = nil,
        limit: Int = 36
    ) -> WubiQueryResult {
        engineLock.lock()
        defer { engineLock.unlock() }
        let lower = raw.lowercased()
        guard !lower.isEmpty else {
            return WubiQueryResult(candidates: [], isEmptyCode: false, isUnique4: false, isTempPinyin: false, displayBuffer: "")
        }

        // 1. z 键引导临时拼音 + 反查每个词条的最短/完整五笔编码（如 `znihao` -> `你好 wqvb`、`zriqi` -> 日期）
        if lower.hasPrefix("z") {
            let body = String(lower.dropFirst())
            if body.isEmpty {
                return WubiQueryResult(
                    candidates: [],
                    isEmptyCode: false,
                    isUnique4: false,
                    isTempPinyin: true,
                    displayBuffer: "z·临时拼音"
                )
            }
            var pySettings = settings
            pySettings.inputScheme = .quanpin
            let (tokens, pyCands, _) = query(raw: body, settings: pySettings, contextBeforeCursor: contextBeforeCursor, limit: limit)
            var out: [PinyinCandidate] = []
            // 支持 zriqi / zshijian / zxingqi 快捷日期时间
            for dt in DateTimeHelper.candidates(forNormalizedPinyin: body) {
                out.append(PinyinCandidate(word: dt, py: "", lp: 10.0, consumed: lower.count, isExact: true, source: .smartHelper))
            }
            for c in pyCands {
                let rev = settings.wubiShowCodeHints ? wubiReverseHint(for: c.word) : ""
                out.append(PinyinCandidate(
                    word: c.word,
                    py: c.py,
                    lp: c.lp,
                    consumed: lower.count,
                    isExact: c.isExact,
                    source: c.source,
                    codeHint: rev
                ))
            }
            let disp = "z·" + (tokens.isEmpty ? body : PinyinSegmenter.displayPinyin(for: tokens))
            return WubiQueryResult(
                candidates: Array(out.prefix(limit)),
                isEmptyCode: out.isEmpty,
                isUnique4: false,
                isTempPinyin: true,
                displayBuffer: disp
            )
        }

        // 2. 标准五笔 86 查表（仅 a-y，1~4 码，严格按码表原序不动态调频）
        guard lower.count <= 4,
              lower.allSatisfy({ $0 >= "a" && $0 <= "y" }),
              let exactStmt = wubiExactStmt else {
            return WubiQueryResult(candidates: [], isEmptyCode: true, isUnique4: false, isTempPinyin: false, displayBuffer: lower)
        }

        var exactWords: [PinyinCandidate] = []
        var seen = Set<String>()
        sqlite3_reset(exactStmt)
        sqlite3_clear_bindings(exactStmt)
        lower.withCString { sqlite3_bind_text(exactStmt, 1, $0, -1, Self.sqliteTransient) }
        sqlite3_bind_int(exactStmt, 2, Int32(limit))
        while sqlite3_step(exactStmt) == SQLITE_ROW {
            guard let ptr = sqlite3_column_text(exactStmt, 0) else { continue }
            let word = String(cString: ptr)
            if seen.insert(word).inserted {
                exactWords.append(PinyinCandidate(
                    word: word,
                    py: "",
                    lp: 0.0,
                    consumed: lower.count,
                    isExact: true,
                    source: .wubi,
                    codeHint: ""
                ))
            }
        }

        let isUnique4 = (lower.count == 4 && exactWords.count == 1)
        var out = exactWords

        // 未满 4 码时补充前缀联想并附带剩余编码提示（如 `wq` -> `您 in`, `低 a`, `你的 rq`）
        if lower.count < 4, out.count < limit, let prefixStmt = wubiPrefixStmt,
           let lastScalar = lower.unicodeScalars.last,
           let nextScalar = UnicodeScalar(lastScalar.value + 1) {
            let upper = String(lower.dropLast()) + String(nextScalar)
            sqlite3_reset(prefixStmt)
            defer { sqlite3_reset(prefixStmt) }
            sqlite3_clear_bindings(prefixStmt)
            lower.withCString { sqlite3_bind_text(prefixStmt, 1, $0, -1, Self.sqliteTransient) }
            upper.withCString { sqlite3_bind_text(prefixStmt, 2, $0, -1, Self.sqliteTransient) }
            sqlite3_bind_int(prefixStmt, 3, Int32(limit * 2))
            while sqlite3_step(prefixStmt) == SQLITE_ROW {
                guard let wPtr = sqlite3_column_text(prefixStmt, 0),
                      let cPtr = sqlite3_column_text(prefixStmt, 1) else { continue }
                let word = String(cString: wPtr)
                let fullCode = String(cString: cPtr)
                if seen.insert(word).inserted {
                    let suffix = settings.wubiShowCodeHints ? String(fullCode.dropFirst(lower.count)) : ""
                    out.append(PinyinCandidate(
                        word: word,
                        py: "",
                        lp: -1.0,
                        consumed: lower.count,
                        isExact: false,
                        source: .wubi,
                        codeHint: suffix
                    ))
                    if out.count >= limit { break }
                }
            }
        }

        return WubiQueryResult(
            candidates: out,
            isEmptyCode: out.isEmpty,
            isUnique4: isUnique4,
            isTempPinyin: false,
            displayBuffer: out.isEmpty ? "\(lower) · 空码" : lower
        )
    }

    /// 反查汉字/词条的五笔 86 编码（如「工」-> `a/aaaa`，「你好」-> `wqvb`）。
    func wubiReverseHint(for word: String) -> String {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard !word.isEmpty, let stmt = wubiReverseStmt else { return "" }
        sqlite3_reset(stmt)
        defer { sqlite3_reset(stmt) }
        sqlite3_clear_bindings(stmt)
        word.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
        var codes: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 0) {
                let code = String(cString: ptr)
                if !codes.contains(code) { codes.append(code) }
            }
        }
        guard let first = codes.first else { return "" }
        if let last = codes.last, last != first {
            return "\(first)/\(last)"
        }
        return first
    }

    // MARK: - U 模式：部件拆字反查 (`radical_pinyin`) + 五笔画反查 (`stroke`)

    /// Rime / 仓输入法同款 `u` 拆字与五笔画反查（如 `ushuishuishui` -> `淼 miao`、`ufangfangtu` -> `堃 kun`、`uhspn` -> `木 mu`）。
    func queryUMode(
        raw: String,
        limit: Int = 36
    ) -> (candidates: [PinyinCandidate], displayBuffer: String) {
        engineLock.lock()
        defer { engineLock.unlock() }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], "") }
        let body = String(trimmed.dropFirst()).lowercased().replacingOccurrences(of: "'", with: "")
        if body.isEmpty {
            return ([], "u·拆字/笔画 (如 shui·淼 / hspn·木)")
        }
        guard body.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return ([], "u·\(body)")
        }

        var out: [PinyinCandidate] = []
        var seen = Set<String>()
        let consumedLen = trimmed.count

        func appendHit(word: String, py: String, lp: Double, exact: Bool) {
            guard seen.insert(word).inserted else { return }
            out.append(PinyinCandidate(
                word: word,
                py: py,
                lp: lp,
                consumed: consumedLen,
                isExact: exact,
                source: .dictionary,
                codeHint: py
            ))
        }

        // 1. 部件拆字精确匹配
        if let exactStmt = chaiziExactStmt {
            sqlite3_reset(exactStmt)
            sqlite3_clear_bindings(exactStmt)
            body.withCString { sqlite3_bind_text(exactStmt, 1, $0, -1, Self.sqliteTransient) }
            sqlite3_bind_int(exactStmt, 2, Int32(limit))
            while sqlite3_step(exactStmt) == SQLITE_ROW {
                guard let wPtr = sqlite3_column_text(exactStmt, 0),
                      let pPtr = sqlite3_column_text(exactStmt, 1) else { continue }
                appendHit(word: String(cString: wPtr), py: String(cString: pPtr), lp: 0.0, exact: true)
            }
        }

        // 2. 五笔画精确匹配（h横 s竖 p撇 n/d捺点 z折）
        let strokeQuery = body.replacingOccurrences(of: "d", with: "n")
        let isValidStrokeSeq = strokeQuery.allSatisfy { "hspnz".contains($0) }
        if isValidStrokeSeq, let sExact = strokeExactStmt {
            sqlite3_reset(sExact)
            sqlite3_clear_bindings(sExact)
            strokeQuery.withCString { sqlite3_bind_text(sExact, 1, $0, -1, Self.sqliteTransient) }
            sqlite3_bind_int(sExact, 2, Int32(limit))
            while sqlite3_step(sExact) == SQLITE_ROW {
                guard let wPtr = sqlite3_column_text(sExact, 0),
                      let pPtr = sqlite3_column_text(sExact, 1) else { continue }
                appendHit(word: String(cString: wPtr), py: String(cString: pPtr), lp: -0.2, exact: true)
            }
        }

        // 3. 部件拆字前缀联想
        if out.count < limit, let prefStmt = chaiziPrefixStmt,
           let lastScalar = body.unicodeScalars.last,
           let nextScalar = UnicodeScalar(lastScalar.value + 1) {
            let upper = String(body.dropLast()) + String(nextScalar)
            sqlite3_reset(prefStmt)
            defer { sqlite3_reset(prefStmt) }
            sqlite3_clear_bindings(prefStmt)
            body.withCString { sqlite3_bind_text(prefStmt, 1, $0, -1, Self.sqliteTransient) }
            upper.withCString { sqlite3_bind_text(prefStmt, 2, $0, -1, Self.sqliteTransient) }
            sqlite3_bind_int(prefStmt, 3, Int32(limit * 2))
            while sqlite3_step(prefStmt) == SQLITE_ROW {
                guard let wPtr = sqlite3_column_text(prefStmt, 0),
                      let pPtr = sqlite3_column_text(prefStmt, 1) else { continue }
                appendHit(word: String(cString: wPtr), py: String(cString: pPtr), lp: -1.0, exact: false)
                if out.count >= limit { break }
            }
        }

        // 4. 五笔画前缀联想
        if isValidStrokeSeq, out.count < limit, let sPref = strokePrefixStmt,
           let lastScalar = strokeQuery.unicodeScalars.last,
           let nextScalar = UnicodeScalar(lastScalar.value + 1) {
            let upper = String(strokeQuery.dropLast()) + String(nextScalar)
            sqlite3_reset(sPref)
            defer { sqlite3_reset(sPref) }
            sqlite3_clear_bindings(sPref)
            strokeQuery.withCString { sqlite3_bind_text(sPref, 1, $0, -1, Self.sqliteTransient) }
            upper.withCString { sqlite3_bind_text(sPref, 2, $0, -1, Self.sqliteTransient) }
            sqlite3_bind_int(sPref, 3, Int32(limit * 2))
            while sqlite3_step(sPref) == SQLITE_ROW {
                guard let wPtr = sqlite3_column_text(sPref, 0),
                      let pPtr = sqlite3_column_text(sPref, 1) else { continue }
                appendHit(word: String(cString: wPtr), py: String(cString: pPtr), lp: -1.5, exact: false)
                if out.count >= limit { break }
            }
        }

        let modeTag = isValidStrokeSeq ? "笔画/拆字" : "拆字"
        return (Array(out.prefix(limit)), "u·\(modeTag): \(body)")
    }
}
