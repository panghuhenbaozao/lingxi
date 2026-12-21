import Foundation

/// 键盘实时候选的数量预算：折叠态只算可见候选，展开态才扩展到完整浏览范围。
enum CandidateQueryPolicy {
    static let collapsedLimit = 40
    static let expandedLimit = 128

    static func limit(isExpanded: Bool) -> Int {
        isExpanded ? expandedLimit : collapsedLimit
    }

    static func shouldRecomputeAfterExpansionChange(
        fromExpanded: Bool,
        toExpanded: Bool,
        hasComposition: Bool,
        isEditingSyllable: Bool = false
    ) -> Bool {
        fromExpanded != toExpanded && hasComposition && !isEditingSyllable
    }

    static func shouldPublishAsyncResult(requestedExpanded: Bool, currentExpanded: Bool) -> Bool {
        requestedExpanded == currentExpanded
    }

    /// 26 键拼音：短串同步直出零延迟，长串（≥ 8）走 CandidateService 异步。
    static let pinyinAsyncMinimumLength = 8

    /// T9 九宫格：1 键起就交给后台 CandidateService，避免在主线程同步扫描 t9_abbr 大桶（'99' 桶 7,689 行）。
    static let t9AsyncMinimumDigits = 1

    static func shouldComputeT9Async(
        digitCount: Int,
        forceSynchronous: Bool,
        hasService: Bool,
        allowsAsyncComputation: Bool
    ) -> Bool {
        !forceSynchronous && hasService && allowsAsyncComputation && digitCount >= t9AsyncMinimumDigits
    }

    static func shouldComputePinyinAsync(
        length: Int,
        forceSynchronous: Bool,
        hasService: Bool,
        allowsAsyncComputation: Bool
    ) -> Bool {
        !forceSynchronous && hasService && allowsAsyncComputation && length >= pinyinAsyncMinimumLength
    }
}

/// Candidate ordering survives presentation-only requeries, but is generation-scoped
/// so real input changes cannot revive a prior correction or glide sequence.
struct CandidatePriorityState {
    private(set) var generation: UInt64?
    private(set) var candidates: [PinyinCandidate] = []

    mutating func replace(with candidates: [PinyinCandidate], generation: UInt64) {
        self.generation = generation
        self.candidates = CandidateOrdering.prioritize([], with: candidates)
    }

    mutating func prepend(_ candidate: PinyinCandidate, generation: UInt64) {
        guard self.generation == generation else {
            replace(with: [candidate], generation: generation)
            return
        }
        candidates = CandidateOrdering.prioritize([], with: [candidate] + candidates)
    }

    mutating func advance(from oldGeneration: UInt64, to newGeneration: UInt64, preserving: Bool) {
        guard preserving, generation == oldGeneration else {
            clear()
            return
        }
        generation = newGeneration
    }

    mutating func clear() {
        generation = nil
        candidates = []
    }

    func applying(to current: [PinyinCandidate], generation: UInt64) -> [PinyinCandidate] {
        guard self.generation == generation else { return current }
        return CandidateOrdering.prioritize(current, with: candidates)
    }
}
