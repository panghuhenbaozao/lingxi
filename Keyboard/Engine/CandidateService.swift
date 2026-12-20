import Foundation

/// 异步候选查询请求快照（值类型，可安全跨并发域传递给 `CandidateService`）。
struct CandidateRequest: Equatable {
    let raw: String
    let scheme: InputScheme
    let isT9: Bool
    let lockedT9Syllables: [String]
    let contextBeforeCursor: String?
    let settings: LingxiSettings
    let limit: Int
    let geoContext: GeoLocationContext

    init(
        raw: String,
        scheme: InputScheme,
        isT9: Bool,
        lockedT9Syllables: [String] = [],
        contextBeforeCursor: String? = nil,
        settings: LingxiSettings,
        limit: Int = 40,
        geoContext: GeoLocationContext? = nil
    ) {
        self.raw = raw
        self.scheme = scheme
        self.isT9 = isT9
        self.lockedT9Syllables = lockedT9Syllables
        self.contextBeforeCursor = contextBeforeCursor
        self.settings = settings
        self.limit = limit
        self.geoContext = settings.geoLocationBoostEnabled ? (geoContext ?? GeoLocationContext.load()) : GeoLocationContext()
    }

    var cacheKey: String {
        let locked = lockedT9Syllables.joined(separator: ",")
        let ctx = String((contextBeforeCursor ?? "").suffix(16))
        let f = settings.fuzzy
        let flags = [
            isT9 ? "1" : "0",
            settings.userLearningEnabled ? "1" : "0",
            settings.bigramPredictionEnabled ? "1" : "0",
            settings.traditionalChineseEnabled ? "1" : "0",
            settings.typoCorrectionEnabled ? "1" : "0",
            settings.smartEnglishCandidate ? "1" : "0",
            settings.geoLocationBoostEnabled ? "1" : "0",
            settings.fuzzyFallbackEnabled ? "1" : "0",
            String(settings.autoLearnThreshold),
            "\(f.zhZ)\(f.chC)\(f.shS)\(f.nl)\(f.rl)\(f.fh)\(f.huangWang)\(f.anAng)\(f.enEng)\(f.inIng)\(f.ianIang)\(f.uanUang)\(f.unOng)\(f.anAi)\(f.unIong)\(f.engOng)"
        ].joined()
        return "\(scheme.rawValue)|\(flags)|\(limit)|\(locked)|\(ctx)|\(geoContext.candidateCacheSignature)|\(raw)"
    }
}

struct CandidateSelection {
    static func resolve(_ tapped: PinyinCandidate, in candidates: [PinyinCandidate]) -> PinyinCandidate? {
        candidates.first {
            $0.word == tapped.word && $0.py == tapped.py && $0.source == tapped.source &&
                $0.consumed == tapped.consumed && $0.codeHint == tapped.codeHint
        }
    }
}

struct CandidateOrdering {
    static func prioritize(_ candidates: [PinyinCandidate], with preferred: [PinyinCandidate]) -> [PinyinCandidate] {
        var seen = Set<String>()
        let prioritized = preferred.filter { seen.insert($0.word).inserted }
        return prioritized + candidates.filter { seen.insert($0.word).inserted }
    }
}

/// 异步候选计算结果（携带代际编号与缓存命中标志，防止慢结果覆盖新按键）。
struct CandidateResponse: Equatable {
    let generation: UInt64
    let tokens: [PinyinToken]
    let candidates: [PinyinCandidate]
    let correctedHint: String?
    let leftSyllables: [String]
    let fromCache: Bool
}

/// 带代际丢弃与有界 LRU 缓存的异步候选管线执行器（Phase 2 异步输入管线基础设施）。
actor CandidateService {
    private struct CacheEntry {
        let tokens: [PinyinToken]
        let candidates: [PinyinCandidate]
        let correctedHint: String?
        let leftSyllables: [String]
    }

    private static let maxCacheEntries = 32

    private let engine: PinyinEngine
    private var latestGeneration: UInt64 = 0
    private var cache: [String: CacheEntry] = [:]
    private var cacheOrder: [String] = []

    init(engine: PinyinEngine) {
        self.engine = engine
    }

    func nextGeneration() -> UInt64 {
        latestGeneration &+= 1
        return latestGeneration
    }

    func currentGeneration() -> UInt64 {
        latestGeneration
    }

    /// 零等待缓存命中路径：用于按键后瞬间展示缓存候选，避免空候选闪烁。
    func cachedResponse(for request: CandidateRequest, generation: UInt64) -> CandidateResponse? {
        guard generation >= latestGeneration, let entry = cache[cacheKey(for: request)] else {
            return nil
        }
        return CandidateResponse(
            generation: generation,
            tokens: entry.tokens,
            candidates: entry.candidates,
            correctedHint: entry.correctedHint,
            leftSyllables: entry.leftSyllables,
            fromCache: true
        )
    }

    /// 执行带代际保护的候选查询；若任务被取消或已有更新按键代际，立即丢弃结果并返回 nil。
    func compute(_ request: CandidateRequest, generation: UInt64? = nil) -> CandidateResponse? {
        let gen: UInt64
        if let generation {
            guard generation >= latestGeneration else { return nil }
            latestGeneration = max(latestGeneration, generation)
            gen = generation
        } else {
            latestGeneration &+= 1
            gen = latestGeneration
        }

        guard !Task.isCancelled, !request.raw.isEmpty else {
            return nil
        }

        let key = cacheKey(for: request)
        if let cached = cache[key] {
            touchOrder(key)
            return CandidateResponse(
                generation: gen,
                tokens: cached.tokens,
                candidates: cached.candidates,
                correctedHint: cached.correctedHint,
                leftSyllables: cached.leftSyllables,
                fromCache: true
            )
        }

        let token = Perf.begin("candidate.async")
        defer { Perf.end(token) }

        let cancellationCheck = { Task.isCancelled }
        let entry: CacheEntry
        if request.isT9 {
            let res = engine.queryT9(
                digits: request.raw,
                lockedSyllables: request.lockedT9Syllables,
                settings: request.settings,
                contextBeforeCursor: request.contextBeforeCursor,
                limit: request.limit,
                cancellationCheck: cancellationCheck,
                geoContext: request.geoContext
            )
            guard !cancellationCheck() else { return nil }
            entry = CacheEntry(
                tokens: res.tokens,
                candidates: res.candidates,
                correctedHint: nil,
                leftSyllables: res.leftSyllables
            )
        } else {
            let res = engine.query(
                raw: request.raw,
                settings: request.settings,
                contextBeforeCursor: request.contextBeforeCursor,
                limit: request.limit,
                cancellationCheck: cancellationCheck,
                geoContext: request.geoContext
            )
            guard !cancellationCheck() else { return nil }
            entry = CacheEntry(
                tokens: res.tokens,
                candidates: res.candidates,
                correctedHint: res.correctedHint,
                leftSyllables: []
            )
        }

        guard !Task.isCancelled, gen >= latestGeneration else {
            return nil
        }

        storeCache(key: key, entry: entry)
        return CandidateResponse(
            generation: gen,
            tokens: entry.tokens,
            candidates: entry.candidates,
            correctedHint: entry.correctedHint,
            leftSyllables: entry.leftSyllables,
            fromCache: false
        )
    }

    /// 清空候选查询缓存但保留底层引擎 SQLite 页缓存（供词库学习/设置变更后调用）。
    func invalidateCache() {
        cache.removeAll(keepingCapacity: true)
        cacheOrder.removeAll(keepingCapacity: true)
    }

    func clearCache() {
        cache.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
        engine.releaseMemory()
    }

    private func cacheKey(for request: CandidateRequest) -> String {
        // 词库修订号参与缓存键：学习/删除/置顶后立即失效，跨进程学习也不会读到旧 boost/penalty。
        "\(request.cacheKey)|r\(engine.userLexicon.cacheRevision)"
    }

    private func touchOrder(_ key: String) {
        if let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
        }
        cacheOrder.append(key)
    }

    private func storeCache(key: String, entry: CacheEntry) {
        cache[key] = entry
        touchOrder(key)
        while cacheOrder.count > Self.maxCacheEntries, let evicted = cacheOrder.first {
            cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }
}
