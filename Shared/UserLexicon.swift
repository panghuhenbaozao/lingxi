import Foundation
import SQLite3

/// 用户个人词条（自造词、调频与置顶）。
struct UserWordEntry: Identifiable, Equatable {
    var id: String { "\(word)|\(py)" }
    let word: String
    let py: String
    let abbr: String
    let freq: Int
    let lastUsed: TimeInterval
    let isPinned: Bool
}

struct ConfirmedPronunciation: Codable, Equatable {
    let word: String
    let pinyin: String
}

/// 单次学习凭证，供「选错立即退格（⌫）」精准撤销误学词条与误学二元搭配（对齐 WowType undoLearn）。
struct UserLearnRecord: Equatable {
    let word: String
    let py: String
    let prevWord: String?
}

/// 基于 App Group 共享 SQLite 的用户词库与二元上下文联想存储。
final class UserLexicon {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let dbFileName = "user_dict.sqlite"
    private static let batchFlushInterval: TimeInterval = 0.20
    private static let maxPendingBatchSize = 16
    static let backupRequiredColumns: [String: Set<String>] = [
        "user_words": ["word", "py", "abbr", "len", "freq", "last_used", "pinned"],
        "bigrams": ["prev_word", "next_word", "freq", "last_used"]
    ]

    private struct PendingWordKey: Hashable {
        let word: String
        let py: String
    }

    private struct PendingWordDelta {
        let word: String
        let py: String
        let abbr: String
        let t9Abbr: String
        let len: Int32
        var count: Int32
        var lastUsed: TimeInterval
    }

    private struct PendingBigramKey: Hashable {
        let prev: String
        let next: String
    }

    private struct PendingBigramDelta {
        let prev: String
        let next: String
        var count: Int32
        var lastUsed: TimeInterval
    }

    private var db: OpaquePointer?
    private let databaseURL: URL
    private var singleAbbrStmt: OpaquePointer?
    private var singleT9Stmt: OpaquePointer?
    private var predictNextStmt: OpaquePointer?
    private var bigramBonusesStmt: OpaquePointer?
    private var pendingWords: [PendingWordKey: PendingWordDelta] = [:]
    private var pendingBigrams: [PendingBigramKey: PendingBigramDelta] = [:]
    private var pendingFlushWork: DispatchWorkItem?
    private let penaltyLock = NSLock()
    private var negativePenalties: [PendingWordKey: (count: Int, lastRejected: TimeInterval)] = [:]
    private let queue = DispatchQueue(label: "com.lingxi.userlexicon", qos: .userInitiated)
    private let revisionLock = NSLock()
    private var revisionValue: UInt64 = 0

    /// 单调递增的词库修订号：每次学习/删除/置顶/导入/清空/恢复后递增，供候选缓存键做竞态无关的失效判断。
    var cacheRevision: UInt64 {
        revisionLock.lock()
        defer { revisionLock.unlock() }
        return revisionValue
    }

    private func bumpCacheRevision() {
        revisionLock.lock()
        revisionValue &+= 1
        revisionLock.unlock()
    }

    init(databaseURL: URL = AppGroup.fileURL(UserLexicon.dbFileName)) {
        self.databaseURL = databaseURL
        openDatabase()
    }

    /// 响应内存警告，先落盘待合并学习事务再执行非阻塞 WAL 检查点并释放 SQLite 缓存页。
    func releaseMemory() {
        queue.async { [weak self] in
            guard let self, let db = self.db else { return }
            self.flushPendingLocked(db: db)
            sqlite3_exec(db, "PRAGMA wal_checkpoint(PASSIVE);", nil, nil, nil)
            sqlite3_db_release_memory(db)
        }
    }

    /// 同步将 200ms 批处理缓冲区中的学习词条与二元搭配落盘。
    func flush() {
        queue.sync {
            guard let db else { return }
            flushPendingLocked(db: db)
        }
    }

    deinit {
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        if let db {
            flushPendingLocked(db: db)
        }
        if let singleAbbrStmt { sqlite3_finalize(singleAbbrStmt) }
        if let singleT9Stmt { sqlite3_finalize(singleT9Stmt) }
        if let predictNextStmt { sqlite3_finalize(predictNextStmt) }
        if let bigramBonusesStmt { sqlite3_finalize(bigramBonusesStmt) }
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func scheduleBatchFlushLocked() {
        guard pendingFlushWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingFlushWork = nil
            guard let db = self.db else { return }
            self.flushPendingLocked(db: db)
        }
        pendingFlushWork = work
        queue.asyncAfter(deadline: .now() + Self.batchFlushInterval, execute: work)
    }

    private func scheduleImmediateAsyncFlushLocked() {
        pendingFlushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingFlushWork = nil
            guard let db = self.db else { return }
            self.flushPendingLocked(db: db)
        }
        pendingFlushWork = work
        queue.async(execute: work)
    }

    private func clearPendingLocked() {
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        pendingWords.removeAll(keepingCapacity: false)
        pendingBigrams.removeAll(keepingCapacity: false)
    }

    private func flushPendingLocked(db: OpaquePointer) {
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        guard !pendingWords.isEmpty || !pendingBigrams.isEmpty else { return }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            scheduleBatchFlushLocked()
            return
        }

        let wordsBatch = Array(pendingWords.values)
        let bigramsBatch = Array(pendingBigrams.values)

        var ok = true
        if !wordsBatch.isEmpty {
            let sql = """
            INSERT INTO user_words (word, py, abbr, t9_abbr, len, freq, last_used, pinned)
            VALUES (?, ?, ?, ?, ?, ?, ?, 0)
            ON CONFLICT(word, py) DO UPDATE SET
                freq = user_words.freq + excluded.freq,
                t9_abbr = excluded.t9_abbr,
                last_used = MAX(user_words.last_used, excluded.last_used)
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                for item in wordsBatch {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    sqlite3_bind_text(stmt, 1, item.word, -1, Self.sqliteTransient)
                    sqlite3_bind_text(stmt, 2, item.py, -1, Self.sqliteTransient)
                    sqlite3_bind_text(stmt, 3, item.abbr, -1, Self.sqliteTransient)
                    sqlite3_bind_text(stmt, 4, item.t9Abbr, -1, Self.sqliteTransient)
                    sqlite3_bind_int(stmt, 5, item.len)
                    sqlite3_bind_int(stmt, 6, item.count)
                    sqlite3_bind_double(stmt, 7, item.lastUsed)
                    if sqlite3_step(stmt) != SQLITE_DONE {
                        ok = false
                        break
                    }
                }
            } else {
                ok = false
            }
        }

        if ok && !bigramsBatch.isEmpty {
            let sql = """
            INSERT INTO bigrams (prev_word, next_word, freq, last_used)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(prev_word, next_word) DO UPDATE SET
                freq = bigrams.freq + excluded.freq,
                last_used = MAX(bigrams.last_used, excluded.last_used)
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                for item in bigramsBatch {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    sqlite3_bind_text(stmt, 1, item.prev, -1, Self.sqliteTransient)
                    sqlite3_bind_text(stmt, 2, item.next, -1, Self.sqliteTransient)
                    sqlite3_bind_int(stmt, 3, item.count)
                    sqlite3_bind_double(stmt, 4, item.lastUsed)
                    if sqlite3_step(stmt) != SQLITE_DONE {
                        ok = false
                        break
                    }
                }
            } else {
                ok = false
            }
        }

        if ok && sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK {
            pendingWords.removeAll(keepingCapacity: true)
            pendingBigrams.removeAll(keepingCapacity: true)
        } else {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            scheduleBatchFlushLocked()
        }
    }

    private func openDatabase() {
        let url = databaseURL
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        sqlite3_busy_timeout(handle, 150)
        self.db = handle
        do {
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
        } catch {
            Redactor.diagnose("设置 user_dict.sqlite 文件保护属性失败：\(error.localizedDescription)")
        }

        let schema = """
        PRAGMA mmap_size = 0;
        PRAGMA cache_size = -512;
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS user_words (
            word      TEXT    NOT NULL,
            py        TEXT    NOT NULL,
            abbr      TEXT    NOT NULL,
            t9_abbr   TEXT    NOT NULL DEFAULT '',
            len       INTEGER NOT NULL,
            freq      INTEGER NOT NULL DEFAULT 1,
            last_used REAL    NOT NULL,
            pinned    INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (word, py)
        );
        CREATE INDEX IF NOT EXISTS idx_uw_abbr ON user_words (abbr, pinned DESC, freq DESC);
        CREATE INDEX IF NOT EXISTS idx_uw_t9   ON user_words (t9_abbr, pinned DESC, freq DESC);
        CREATE INDEX IF NOT EXISTS idx_uw_py   ON user_words (py, pinned DESC, freq DESC);
        CREATE TABLE IF NOT EXISTS bigrams (
            prev_word TEXT    NOT NULL,
            next_word TEXT    NOT NULL,
            freq      INTEGER NOT NULL DEFAULT 1,
            last_used REAL    NOT NULL,
            PRIMARY KEY (prev_word, next_word)
        );
        CREATE INDEX IF NOT EXISTS idx_bg_prev ON bigrams (prev_word, freq DESC, last_used DESC);
        CREATE TABLE IF NOT EXISTS negative_corrections (
            word          TEXT    NOT NULL,
            py            TEXT    NOT NULL,
            penalty_count INTEGER NOT NULL DEFAULT 1,
            last_rejected REAL    NOT NULL,
            PRIMARY KEY (word, py)
        );
        """
        sqlite3_exec(handle, schema, nil, nil, nil)
        // 兼容旧库迁移
        sqlite3_exec(handle, "ALTER TABLE user_words ADD COLUMN t9_abbr TEXT NOT NULL DEFAULT '';", nil, nil, nil)
        sqlite3_exec(handle, "CREATE INDEX IF NOT EXISTS idx_uw_t9 ON user_words (t9_abbr, pinned DESC, freq DESC);", nil, nil, nil)
        loadNegativePenaltiesLocked(db: handle)

        prepareHotStatementsLocked(db: handle)
    }

    private func prepareHotStatementsLocked(db handle: OpaquePointer) {
        if let singleAbbrStmt { sqlite3_finalize(singleAbbrStmt); self.singleAbbrStmt = nil }
        if let singleT9Stmt { sqlite3_finalize(singleT9Stmt); self.singleT9Stmt = nil }
        if let predictNextStmt { sqlite3_finalize(predictNextStmt); self.predictNextStmt = nil }
        if let bigramBonusesStmt { sqlite3_finalize(bigramBonusesStmt); self.bigramBonusesStmt = nil }

        // 预编译高频热路径 SQL 语句，避免每次按键都触发 SQLite 解析与查询规划
        sqlite3_prepare_v2(
            handle,
            "SELECT word, py, freq, last_used, pinned FROM user_words WHERE abbr = ? AND (pinned = 1 OR freq >= ?) ORDER BY pinned DESC, last_used DESC, freq DESC LIMIT ?",
            -1,
            &singleAbbrStmt,
            nil
        )
        sqlite3_prepare_v2(
            handle,
            "SELECT word, py, freq, last_used, pinned FROM user_words WHERE t9_abbr = ? AND (pinned = 1 OR freq >= ?) ORDER BY pinned DESC, last_used DESC, freq DESC LIMIT ?",
            -1,
            &singleT9Stmt,
            nil
        )
        sqlite3_prepare_v2(
            handle,
            "SELECT next_word FROM bigrams WHERE prev_word = ? ORDER BY freq DESC, last_used DESC LIMIT ?",
            -1,
            &predictNextStmt,
            nil
        )
        sqlite3_prepare_v2(
            handle,
            "SELECT next_word, freq, last_used FROM bigrams WHERE prev_word = ? ORDER BY freq DESC, last_used DESC LIMIT ?",
            -1,
            &bigramBonusesStmt,
            nil
        )
    }

    private static func toT9Digits(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s.lowercased() {
            switch ch {
            case "a", "b", "c": out.append("2")
            case "d", "e", "f": out.append("3")
            case "g", "h", "i": out.append("4")
            case "j", "k", "l": out.append("5")
            case "m", "n", "o": out.append("6")
            case "p", "q", "r", "s": out.append("7")
            case "t", "u", "v": out.append("8")
            case "w", "x", "y", "z": out.append("9")
            default: break
            }
        }
        return out
    }

    /// 30 天半衰期时间衰减：长期不用的词权重自然回落，贴合近期表达习惯。
    static func decayedFrequency(_ freq: Int, lastUsed: TimeInterval, now: TimeInterval) -> Double {
        let ageDays = max(0.0, (now - lastUsed) / 86400.0)
        return max(0.15, Double(max(1, freq)) * exp(-ageDays * log(2.0) / 30.0))
    }

    /// 灵犀 8.0 · 负权重误学免疫系统：O(1) 内存读取，空表零开销。
    var hasNegativePenalties: Bool {
        penaltyLock.lock()
        let nonEmpty = !negativePenalties.isEmpty
        penaltyLock.unlock()
        return nonEmpty
    }

    /// 计算该词条因近期「选错立刻退格」产生的降权值（14 天半衰期衰减，区间 0...4.8，主动重选后会自然衰减消除）。
    func rejectionPenalty(word: String, py: String, now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        penaltyLock.lock()
        let entry = negativePenalties[PendingWordKey(word: word, py: py)]
        penaltyLock.unlock()
        guard let entry, entry.count > 0 else { return 0.0 }
        let ageDays = max(0.0, (now - entry.lastRejected) / 86400.0)
        guard ageDays < 30.0 else { return 0.0 }
        let decay = exp(-ageDays * log(2.0) / 14.0)
        let base = min(4.8, 1.8 + Double(entry.count - 1) * 1.1)
        let penalty = base * decay
        return penalty >= 0.25 ? penalty : 0.0
    }

    private func loadNegativePenaltiesLocked(db: OpaquePointer) {
        var loaded: [PendingWordKey: (count: Int, lastRejected: TimeInterval)] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT word, py, penalty_count, last_rejected FROM negative_corrections ORDER BY last_rejected DESC LIMIT 200", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let wPtr = sqlite3_column_text(stmt, 0),
                      let pPtr = sqlite3_column_text(stmt, 1) else { continue }
                let count = Int(sqlite3_column_int(stmt, 2))
                let ts = sqlite3_column_double(stmt, 3)
                if count > 0 {
                    loaded[PendingWordKey(word: String(cString: wPtr), py: String(cString: pPtr))] = (count, ts)
                }
            }
        }
        penaltyLock.lock()
        negativePenalties = loaded
        penaltyLock.unlock()
    }

    /// 按首字母缩写查询用户词库（热路径纯读 + 内存待写批次叠加，绝不阻塞在 SQLite 写锁上）。
    func lookup(abbrList: [String], isT9: Bool = false, minFrequency: Int = 1, limit: Int = 200) -> [(word: String, py: String, boost: Double)] {
        guard !abbrList.isEmpty else { return [] }
        let now = Date().timeIntervalSince1970
        let threshold = max(1, minFrequency)
        let abbrSet = Set(abbrList)
        return queue.sync {
            guard let db else { return [] }
            let matchingPending = pendingWords.values.filter {
                abbrSet.contains(isT9 ? $0.t9Abbr : $0.abbr)
            }
            let dbThreshold = matchingPending.isEmpty ? threshold : 1
            var merged: [PendingWordKey: (word: String, py: String, freq: Int, lastUsed: TimeInterval, pinned: Bool)] = [:]

            if abbrList.count == 1, let cachedStmt = (isT9 ? singleT9Stmt : singleAbbrStmt) {
                sqlite3_reset(cachedStmt)
                sqlite3_clear_bindings(cachedStmt)
                sqlite3_bind_text(cachedStmt, 1, abbrList[0], -1, Self.sqliteTransient)
                sqlite3_bind_int(cachedStmt, 2, Int32(dbThreshold))
                sqlite3_bind_int(cachedStmt, 3, Int32(limit))

                while sqlite3_step(cachedStmt) == SQLITE_ROW {
                    guard let wPtr = sqlite3_column_text(cachedStmt, 0),
                          let pPtr = sqlite3_column_text(cachedStmt, 1) else { continue }
                    let word = String(cString: wPtr)
                    let py = String(cString: pPtr)
                    let freq = Int(sqlite3_column_int(cachedStmt, 2))
                    let lastUsed = sqlite3_column_double(cachedStmt, 3)
                    let pinned = sqlite3_column_int(cachedStmt, 4) != 0
                    merged[PendingWordKey(word: word, py: py)] = (word, py, freq, lastUsed, pinned)
                }
                sqlite3_reset(cachedStmt)
            } else {
                let col = isT9 ? "t9_abbr" : "abbr"
                let placeholders = Array(repeating: "?", count: abbrList.count).joined(separator: ",")
                let sql = """
                SELECT word, py, freq, last_used, pinned
                FROM user_words
                WHERE \(col) IN (\(placeholders)) AND (pinned = 1 OR freq >= ?)
                ORDER BY pinned DESC, last_used DESC, freq DESC
                LIMIT ?
                """
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    for (idx, abbr) in abbrList.enumerated() {
                        sqlite3_bind_text(stmt, Int32(idx + 1), abbr, -1, Self.sqliteTransient)
                    }
                    sqlite3_bind_int(stmt, Int32(abbrList.count + 1), Int32(dbThreshold))
                    sqlite3_bind_int(stmt, Int32(abbrList.count + 2), Int32(limit))

                    while sqlite3_step(stmt) == SQLITE_ROW {
                        guard let wPtr = sqlite3_column_text(stmt, 0),
                              let pPtr = sqlite3_column_text(stmt, 1) else { continue }
                        let word = String(cString: wPtr)
                        let py = String(cString: pPtr)
                        let freq = Int(sqlite3_column_int(stmt, 2))
                        let lastUsed = sqlite3_column_double(stmt, 3)
                        let pinned = sqlite3_column_int(stmt, 4) != 0
                        merged[PendingWordKey(word: word, py: py)] = (word, py, freq, lastUsed, pinned)
                    }
                }
            }

            for delta in matchingPending {
                let key = PendingWordKey(word: delta.word, py: delta.py)
                if var existing = merged[key] {
                    existing.freq += Int(delta.count)
                    existing.lastUsed = max(existing.lastUsed, delta.lastUsed)
                    merged[key] = existing
                } else {
                    merged[key] = (delta.word, delta.py, Int(delta.count), delta.lastUsed, false)
                }
            }

            let sorted = merged.values
                .filter { $0.pinned || $0.freq >= threshold }
                .sorted { lhs, rhs in
                    if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
                    if lhs.lastUsed != rhs.lastUsed { return lhs.lastUsed > rhs.lastUsed }
                    return lhs.freq > rhs.freq
                }
                .prefix(limit)

            return sorted.map { item in
                let eff = Self.decayedFrequency(item.freq, lastUsed: item.lastUsed, now: now)
                let boost = (item.pinned ? 24.0 : 0.0) + min(7.0, 1.8 + log(max(1.0, eff)) * 1.15)
                return (item.word, item.py, boost)
            }
        }
    }

    /// 学习一次上屏选择（包含自造词合并），返回可供退格重选撤回的凭证。
    func contains(word: String, py: String) -> Bool {
        queue.sync {
            guard let db else { return false }
            flushPendingLocked(db: db)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT 1 FROM user_words WHERE word = ? AND py = ? LIMIT 1", -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, word, -1, Self.sqliteTransient)
            sqlite3_bind_text(stmt, 2, py, -1, Self.sqliteTransient)
            return sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    func savePersonalPronunciation(word: String, py: String, isSecureField: Bool = false) -> Bool {
        guard LexiconTSVParser.normalizedPersonalPinyin(word: word, pinyin: py) == py else { return false }
        guard PrivacyGate.enforce(
            .learnWord,
            in: PrivacyContext(isFullAccess: true, isIncognito: LingxiSettings.load().incognitoModeEnabled, isSecureField: isSecureField)
        ) else { return false }
        return queue.sync {
            guard let db else { return false }
            flushPendingLocked(db: db)
            let sql = """
            INSERT INTO user_words (word, py, abbr, t9_abbr, len, freq, last_used, pinned)
            VALUES (?, ?, ?, ?, ?, 1, ?, 1)
            ON CONFLICT(word, py) DO UPDATE SET pinned = 1, last_used = excluded.last_used
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            let syllables = py.split(separator: "'")
            let abbr = syllables.compactMap(\.first).map(String.init).joined()
            sqlite3_bind_text(stmt, 1, word, -1, Self.sqliteTransient)
            sqlite3_bind_text(stmt, 2, py, -1, Self.sqliteTransient)
            sqlite3_bind_text(stmt, 3, abbr, -1, Self.sqliteTransient)
            sqlite3_bind_text(stmt, 4, Self.toT9Digits(abbr), -1, Self.sqliteTransient)
            sqlite3_bind_int(stmt, 5, Int32(syllables.count))
            sqlite3_bind_double(stmt, 6, Date().timeIntervalSince1970)
            let ok = sqlite3_step(stmt) == SQLITE_DONE
            if ok { bumpCacheRevision() }
            return ok
        }
    }

    @discardableResult
    func learn(word: String, py: String, prevWord: String? = nil, isSecureField: Bool = false) -> UserLearnRecord? {
        guard PrivacyGate.enforce(
            .learnWord,
            in: PrivacyContext(isFullAccess: true, isIncognito: LingxiSettings.load().incognitoModeEnabled, isSecureField: isSecureField)
        ) else { return nil }
        let syllables = py.split(separator: "'").map(String.init)
        guard !word.isEmpty, !syllables.isEmpty, syllables.count <= 8 else { return nil }
        let abbr = syllables.compactMap { $0.first }.map(String.init).joined()
        guard abbr.count == syllables.count else { return nil }
        let t9Abbr = Self.toT9Digits(abbr)
        let now = Date().timeIntervalSince1970

        queue.sync {
            guard self.db != nil else { return }
            let key = PendingWordKey(word: word, py: py)
            if var existing = self.pendingWords[key] {
                existing.count += 1
                existing.lastUsed = max(existing.lastUsed, now)
                self.pendingWords[key] = existing
            } else {
                self.pendingWords[key] = PendingWordDelta(
                    word: word,
                    py: py,
                    abbr: abbr,
                    t9Abbr: t9Abbr,
                    len: Int32(syllables.count),
                    count: 1,
                    lastUsed: now
                )
            }
            self.bumpCacheRevision()
            if (self.pendingWords.count + self.pendingBigrams.count) >= Self.maxPendingBatchSize {
                self.scheduleImmediateAsyncFlushLocked()
            } else {
                self.scheduleBatchFlushLocked()
            }
            // 用户主动再次选中该词：平滑削减历史误学免疫惩罚，防止永久误杀
            self.penaltyLock.lock()
            let hadPenalty = self.negativePenalties[key] != nil
            if var existingPenalty = self.negativePenalties[key] {
                existingPenalty.count -= 1
                if existingPenalty.count <= 0 {
                    self.negativePenalties.removeValue(forKey: key)
                } else {
                    self.negativePenalties[key] = existingPenalty
                }
            }
            self.penaltyLock.unlock()
            if hadPenalty, let db = self.db {
                var healStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "UPDATE negative_corrections SET penalty_count = penalty_count - 1 WHERE word = ? AND py = ?", -1, &healStmt, nil) == SQLITE_OK, let healStmt {
                    sqlite3_bind_text(healStmt, 1, word, -1, Self.sqliteTransient)
                    sqlite3_bind_text(healStmt, 2, py, -1, Self.sqliteTransient)
                    sqlite3_step(healStmt)
                    sqlite3_finalize(healStmt)
                }
                sqlite3_exec(db, "DELETE FROM negative_corrections WHERE penalty_count <= 0;", nil, nil, nil)
            }
        }
        return UserLearnRecord(word: word, py: py, prevWord: prevWord)
    }

    /// 撤销刚刚触发的一次选词学习（含关联二元搭配），并写入负权重误学免疫记录，防止下次继续推错词。
    func undoLearn(_ record: UserLearnRecord) {
        let now = Date().timeIntervalSince1970
        queue.sync {
            guard let db else { return }
            flushPendingLocked(db: db)
            // 1. 词频减 1，若减至 0 且未置顶则删除
            var decStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE user_words SET freq = freq - 1 WHERE word = ? AND py = ?", -1, &decStmt, nil) == SQLITE_OK, let decStmt {
                sqlite3_bind_text(decStmt, 1, record.word, -1, Self.sqliteTransient)
                sqlite3_bind_text(decStmt, 2, record.py, -1, Self.sqliteTransient)
                sqlite3_step(decStmt)
                sqlite3_finalize(decStmt)
            }
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM user_words WHERE word = ? AND py = ? AND freq <= 0 AND pinned = 0", -1, &delStmt, nil) == SQLITE_OK, let delStmt {
                sqlite3_bind_text(delStmt, 1, record.word, -1, Self.sqliteTransient)
                sqlite3_bind_text(delStmt, 2, record.py, -1, Self.sqliteTransient)
                sqlite3_step(delStmt)
                sqlite3_finalize(delStmt)
            }
            // 1.5 写入负权重误学免疫对（14 天半衰期，下次打同拼音时自动将该错词降权让位）
            let pKey = PendingWordKey(word: record.word, py: record.py)
            self.penaltyLock.lock()
            let nextCount = (self.negativePenalties[pKey]?.count ?? 0) + 1
            self.negativePenalties[pKey] = (nextCount, now)
            self.penaltyLock.unlock()
            var penStmt: OpaquePointer?
            let penSQL = """
            INSERT INTO negative_corrections (word, py, penalty_count, last_rejected)
            VALUES (?, ?, 1, ?)
            ON CONFLICT(word, py) DO UPDATE SET
                penalty_count = negative_corrections.penalty_count + 1,
                last_rejected = excluded.last_rejected
            """
            if sqlite3_prepare_v2(db, penSQL, -1, &penStmt, nil) == SQLITE_OK, let penStmt {
                sqlite3_bind_text(penStmt, 1, record.word, -1, Self.sqliteTransient)
                sqlite3_bind_text(penStmt, 2, record.py, -1, Self.sqliteTransient)
                sqlite3_bind_double(penStmt, 3, now)
                sqlite3_step(penStmt)
                sqlite3_finalize(penStmt)
            }
            // 2. 若有关联二元搭配，同样回退计数
            if let prev = record.prevWord, !prev.isEmpty {
                var bgDec: OpaquePointer?
                if sqlite3_prepare_v2(db, "UPDATE bigrams SET freq = freq - 1 WHERE prev_word = ? AND next_word = ?", -1, &bgDec, nil) == SQLITE_OK, let bgDec {
                    sqlite3_bind_text(bgDec, 1, prev, -1, Self.sqliteTransient)
                    sqlite3_bind_text(bgDec, 2, record.word, -1, Self.sqliteTransient)
                    sqlite3_step(bgDec)
                    sqlite3_finalize(bgDec)
                }
                var bgDel: OpaquePointer?
                if sqlite3_prepare_v2(db, "DELETE FROM bigrams WHERE prev_word = ? AND next_word = ? AND freq <= 0", -1, &bgDel, nil) == SQLITE_OK, let bgDel {
                    sqlite3_bind_text(bgDel, 1, prev, -1, Self.sqliteTransient)
                    sqlite3_bind_text(bgDel, 2, record.word, -1, Self.sqliteTransient)
                    sqlite3_step(bgDel)
                    sqlite3_finalize(bgDel)
                }
            }
            self.bumpCacheRevision()
        }
    }

    /// 记录二元上下文词对（按 200ms 窗口合并为单事务批量 upsert）。
    func learnBigram(prev: String, next: String, isSecureField: Bool = false) {
        guard PrivacyGate.enforce(
            .learnWord,
            in: PrivacyContext(isFullAccess: true, isIncognito: LingxiSettings.load().incognitoModeEnabled, isSecureField: isSecureField)
        ) else { return }
        guard !prev.isEmpty, !next.isEmpty, prev.count <= 8, next.count <= 8 else { return }
        let now = Date().timeIntervalSince1970
        queue.sync {
            guard self.db != nil else { return }
            let key = PendingBigramKey(prev: prev, next: next)
            if var existing = self.pendingBigrams[key] {
                existing.count += 1
                existing.lastUsed = max(existing.lastUsed, now)
                self.pendingBigrams[key] = existing
            } else {
                self.pendingBigrams[key] = PendingBigramDelta(
                    prev: prev,
                    next: next,
                    count: 1,
                    lastUsed: now
                )
            }
            self.bumpCacheRevision()
            if (self.pendingWords.count + self.pendingBigrams.count) >= Self.maxPendingBatchSize {
                self.scheduleImmediateAsyncFlushLocked()
            } else {
                self.scheduleBatchFlushLocked()
            }
        }
    }

    /// 查询二元上下文下一词联想（热路径纯读 + 内存待写批次叠加，绝不阻塞在 SQLite 写锁上）。
    func predictNext(after prevWord: String, limit: Int = 10) -> [String] {
        guard !prevWord.isEmpty else { return [] }
        return queue.sync {
            guard let stmt = predictNextStmt else { return [] }
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, prevWord, -1, Self.sqliteTransient)
            sqlite3_bind_int(stmt, 2, Int32(limit))

            var out: [String] = []
            var seen = Set<String>()
            // 优先前置刚刚习得但尚未落盘的新二元搭配，保证下一字即可联想
            let recentPending = pendingBigrams.values
                .filter { $0.prev == prevWord }
                .sorted { lhs, rhs in
                    if lhs.count != rhs.count { return lhs.count > rhs.count }
                    return lhs.lastUsed > rhs.lastUsed
                }
            for item in recentPending where seen.insert(item.next).inserted {
                out.append(item.next)
                if out.count >= limit { break }
            }
            while out.count < limit && sqlite3_step(stmt) == SQLITE_ROW {
                if let ptr = sqlite3_column_text(stmt, 0) {
                    let nextWord = String(cString: ptr)
                    if seen.insert(nextWord).inserted {
                        out.append(nextWord)
                    }
                }
            }
            sqlite3_reset(stmt)
            return out
        }
    }

    /// 返回用户历史记录的二元搭配加权（含 30 天时间衰减与内存待写批次叠加），供 Beam-Search Viterbi 解码器使用。
    func bigramBonuses(after prevWord: String, limit: Int = 24) -> [String: Double] {
        guard !prevWord.isEmpty else { return [:] }
        let now = Date().timeIntervalSince1970
        return queue.sync {
            guard let db else { return [:] }
            var merged: [String: (freq: Int, lastUsed: TimeInterval)] = [:]
            if let stmt = bigramBonusesStmt {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_text(stmt, 1, prevWord, -1, Self.sqliteTransient)
                sqlite3_bind_int(stmt, 2, Int32(limit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let ptr = sqlite3_column_text(stmt, 0) else { continue }
                    let nextWord = String(cString: ptr)
                    let freq = Int(sqlite3_column_int(stmt, 1))
                    let lastUsed = sqlite3_column_double(stmt, 2)
                    merged[nextWord] = (freq, lastUsed)
                }
            }
            for delta in pendingBigrams.values where delta.prev == prevWord {
                if var existing = merged[delta.next] {
                    existing.freq += Int(delta.count)
                    existing.lastUsed = max(existing.lastUsed, delta.lastUsed)
                    merged[delta.next] = existing
                } else {
                    merged[delta.next] = (Int(delta.count), delta.lastUsed)
                }
            }
            let ranked = merged.map { nextWord, stats in
                (nextWord: nextWord, stats: stats, effectiveFrequency: Self.decayedFrequency(stats.freq, lastUsed: stats.lastUsed, now: now))
            }.sorted { lhs, rhs in
                if lhs.effectiveFrequency != rhs.effectiveFrequency {
                    return lhs.effectiveFrequency > rhs.effectiveFrequency
                }
                if lhs.stats.lastUsed != rhs.stats.lastUsed {
                    return lhs.stats.lastUsed > rhs.stats.lastUsed
                }
                return lhs.nextWord < rhs.nextWord
            }
            var map: [String: Double] = [:]
            for item in ranked.prefix(limit) {
                map[item.nextWord] = min(3.5, 0.8 + log(max(1.0, item.effectiveFrequency)) * 0.9)
            }
            return map
        }
    }

    func isPinned(word: String, py: String) -> Bool {
        queue.sync {
            guard let db else { return false }
            let sql = "SELECT pinned FROM user_words WHERE word = ? AND py = ? LIMIT 1"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, word, -1, Self.sqliteTransient)
            sqlite3_bind_text(stmt, 2, py, -1, Self.sqliteTransient)
            return sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0) != 0
        }
    }

    func togglePin(word: String, py: String? = nil) {
        queue.sync {
            guard let db else { return }
            flushPendingLocked(db: db)
            let sql = py == nil
                ? "UPDATE user_words SET pinned = CASE WHEN pinned = 1 THEN 0 ELSE 1 END WHERE word = ?"
                : "UPDATE user_words SET pinned = CASE WHEN pinned = 1 THEN 0 ELSE 1 END WHERE word = ? AND py = ?"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, word, -1, Self.sqliteTransient)
            if let py {
                sqlite3_bind_text(stmt, 2, py, -1, Self.sqliteTransient)
            }
            if sqlite3_step(stmt) == SQLITE_DONE {
                self.bumpCacheRevision()
            }
        }
    }

    func forget(word: String, py: String? = nil) {
        queue.sync {
            guard let db else { return }
            flushPendingLocked(db: db)
            let sql = py == nil
                ? "DELETE FROM user_words WHERE word = ?"
                : "DELETE FROM user_words WHERE word = ? AND py = ?"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, word, -1, Self.sqliteTransient)
            if let py {
                sqlite3_bind_text(stmt, 2, py, -1, Self.sqliteTransient)
            }
            sqlite3_step(stmt)
            // 同时清理相关二元联想中的孤立项（无论该词是 prev 还是 next）
            var bgStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM bigrams WHERE next_word = ? OR prev_word = ?", -1, &bgStmt, nil) == SQLITE_OK, let bgStmt {
                sqlite3_bind_text(bgStmt, 1, word, -1, Self.sqliteTransient)
                sqlite3_bind_text(bgStmt, 2, word, -1, Self.sqliteTransient)
                sqlite3_step(bgStmt)
                sqlite3_finalize(bgStmt)
            }
            self.bumpCacheRevision()
        }
    }

    func allEntries(limit: Int = 300) -> [UserWordEntry] {
        queue.sync {
            guard let db else { return [] }
            flushPendingLocked(db: db)
            let sql = """
            SELECT word, py, abbr, freq, last_used, pinned
            FROM user_words
            ORDER BY pinned DESC, freq DESC, last_used DESC
            LIMIT ?
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return []
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))

            var list: [UserWordEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let wPtr = sqlite3_column_text(stmt, 0),
                      let pPtr = sqlite3_column_text(stmt, 1),
                      let aPtr = sqlite3_column_text(stmt, 2) else { continue }
                list.append(UserWordEntry(
                    word: String(cString: wPtr),
                    py: String(cString: pPtr),
                    abbr: String(cString: aPtr),
                    freq: Int(sqlite3_column_int(stmt, 3)),
                    lastUsed: sqlite3_column_double(stmt, 4),
                    isPinned: sqlite3_column_int(stmt, 5) != 0
                ))
            }
            return list
        }
    }

    /// 导出用户词库为纯文本 TSV（格式：`拼音<TAB>词条<TAB>频次<TAB>置顶`，对齐 WowType user.tsv）。
    func exportTSV() -> String {
        // SQLite LIMIT -1 表示不限制条数；完整导出不能沿用列表展示的数量上限。
        let entries = allEntries(limit: -1)
        var lines = ["# 灵犀输入法用户词库 (拼音<TAB>词条<TAB>频次<TAB>置顶)"]
        for e in entries {
            let pySpaced = e.py.replacingOccurrences(of: "'", with: " ")
            lines.append("\(pySpaced)\t\(e.word)\t\(e.freq)\t\(e.isPinned ? 1 : 0)")
        }
        return lines.joined(separator: "\n")
    }

    /// 导入 TSV 用户词库（兼容空格或撇号分隔的拼音）。
    @discardableResult
    func importTSV(_ text: String) -> Int {
        var count = 0
        let now = Date().timeIntervalSince1970
        queue.sync {
            guard let db else { return }
            flushPendingLocked(db: db)
            let sql = """
            INSERT INTO user_words (word, py, abbr, t9_abbr, len, freq, last_used, pinned)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(word, py) DO UPDATE SET
                freq = MAX(user_words.freq, excluded.freq),
                pinned = MAX(user_words.pinned, excluded.pinned),
                last_used = excluded.last_used
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }
            let beganTx = (sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK)

            for rawLine in text.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty || line.hasPrefix("#") { continue }
                let cols = line.split(separator: "\t").map { String($0).trimmingCharacters(in: .whitespaces) }
                guard cols.count >= 2 else { continue }
                let pyNorm = cols[0].lowercased()
                    .replacingOccurrences(of: "ü", with: "v")
                    .split(whereSeparator: { $0 == " " || $0 == "'" })
                    .map(String.init)
                let word = cols[1]
                guard !word.isEmpty, !pyNorm.isEmpty, pyNorm.count <= 8 else { continue }
                let pyJoined = pyNorm.joined(separator: "'")
                let abbr = pyNorm.compactMap { $0.first }.map(String.init).joined()
                guard abbr.count == pyNorm.count else { continue }
                let t9 = Self.toT9Digits(abbr)
                let freq = (cols.count >= 3 ? Int(cols[2]) : nil) ?? 3
                let pinned = (cols.count >= 4 ? Int(cols[3]) : nil) ?? 0

                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_text(stmt, 1, word, -1, Self.sqliteTransient)
                sqlite3_bind_text(stmt, 2, pyJoined, -1, Self.sqliteTransient)
                sqlite3_bind_text(stmt, 3, abbr, -1, Self.sqliteTransient)
                sqlite3_bind_text(stmt, 4, t9, -1, Self.sqliteTransient)
                sqlite3_bind_int(stmt, 5, Int32(pyNorm.count))
                sqlite3_bind_int(stmt, 6, Int32(max(1, freq)))
                sqlite3_bind_double(stmt, 7, now)
                sqlite3_bind_int(stmt, 8, Int32(pinned != 0 ? 1 : 0))
                if sqlite3_step(stmt) == SQLITE_DONE {
                    count += 1
                }
            }
            if beganTx {
                if sqlite3_exec(db, "COMMIT;", nil, nil, nil) != SQLITE_OK {
                    sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                    count = 0
                }
            }
            if count > 0 {
                self.bumpCacheRevision()
            }
        }
        return count
    }

    func clearAll() {
        queue.sync {
            clearPendingLocked()
            penaltyLock.lock()
            negativePenalties.removeAll(keepingCapacity: false)
            penaltyLock.unlock()
            self.bumpCacheRevision()
            guard let db else { return }
            sqlite3_exec(db, "DELETE FROM user_words; DELETE FROM bigrams; DELETE FROM negative_corrections;", nil, nil, nil)
        }
    }

    /// 定期清理过期低频孤立记录并限制表容量上限（对齐 WowType `learn.rs`: 150 天单次淘汰 + 2万词/4万搭配封顶）。
    func pruneStaleEntries(now: TimeInterval = Date().timeIntervalSince1970) {
        let cutoff = now - 150.0 * 86400.0
        queue.async { [weak self] in
            guard let self, let db = self.db else { return }
            self.flushPendingLocked(db: db)
            var stmt1: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM user_words WHERE pinned = 0 AND freq <= 1 AND last_used < ?", -1, &stmt1, nil) == SQLITE_OK, let stmt1 {
                sqlite3_bind_double(stmt1, 1, cutoff)
                sqlite3_step(stmt1)
                sqlite3_finalize(stmt1)
            }
            var stmt2: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM bigrams WHERE freq <= 1 AND last_used < ?", -1, &stmt2, nil) == SQLITE_OK, let stmt2 {
                sqlite3_bind_double(stmt2, 1, cutoff)
                sqlite3_step(stmt2)
                sqlite3_finalize(stmt2)
            }
            // 超出容量上限时仅淘汰最冷的非置顶记录
            sqlite3_exec(
                db,
                """
                DELETE FROM user_words WHERE pinned = 0 AND rowid IN (
                    SELECT rowid FROM user_words WHERE pinned = 0 ORDER BY last_used DESC, freq DESC LIMIT -1 OFFSET 20000
                );
                DELETE FROM bigrams WHERE rowid IN (
                    SELECT rowid FROM bigrams ORDER BY last_used DESC, freq DESC LIMIT -1 OFFSET 40000
                );
                """,
                nil, nil, nil
            )
            var stmt3: OpaquePointer?
            let negCutoff = now - 30.0 * 86400.0
            if sqlite3_prepare_v2(db, "DELETE FROM negative_corrections WHERE last_rejected < ?", -1, &stmt3, nil) == SQLITE_OK, let stmt3 {
                sqlite3_bind_double(stmt3, 1, negCutoff)
                sqlite3_step(stmt3)
                sqlite3_finalize(stmt3)
            }
            self.penaltyLock.lock()
            self.negativePenalties = self.negativePenalties.filter { $0.value.lastRejected >= negCutoff }
            self.penaltyLock.unlock()
            self.bumpCacheRevision()
        }
    }

    // MARK: - 备份与恢复（M1.5）

    /// 备份前将 WAL 日志合并进主库文件，确保随后读取 user_dict.sqlite 拿到完整最新状态。
    func checkpointForBackup() {
        queue.sync {
            guard let db else { return }
            flushPendingLocked(db: db)
            sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        }
    }

    func backupData() throws -> Data {
        try queue.sync {
            guard let db else { throw SQLiteSnapshot.SnapshotError.unavailable }
            flushPendingLocked(db: db)
            return try SQLiteSnapshot.capture(db)
        }
    }

    /// SQLite backup API preserves live connections and includes uncheckpointed WAL data.
    func restore(data: Data) throws {
        try queue.sync {
            guard let db else { throw SQLiteSnapshot.SnapshotError.unavailable }
            // 先落盘本地待合并学习，确保快照校验失败抛出时绝不丢失已有用户词条
            flushPendingLocked(db: db)
            try SQLiteSnapshot.restore(data, to: db, requiredTables: ["user_words", "bigrams"], requiredColumns: Self.backupRequiredColumns)
            clearPendingLocked()
            sqlite3_exec(db, "ALTER TABLE user_words ADD COLUMN t9_abbr TEXT NOT NULL DEFAULT '';", nil, nil, nil)
            sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_uw_t9 ON user_words (t9_abbr, pinned DESC, freq DESC);", nil, nil, nil)
            sqlite3_exec(
                db,
                """
                CREATE TABLE IF NOT EXISTS negative_corrections (
                    word          TEXT    NOT NULL,
                    py            TEXT    NOT NULL,
                    penalty_count INTEGER NOT NULL DEFAULT 1,
                    last_rejected REAL    NOT NULL,
                    PRIMARY KEY (word, py)
                );
                """,
                nil, nil, nil
            )
            loadNegativePenaltiesLocked(db: db)
            prepareHotStatementsLocked(db: db)
            bumpCacheRevision()
        }
    }
}
