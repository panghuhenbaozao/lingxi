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
