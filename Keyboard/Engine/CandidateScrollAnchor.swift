import CoreGraphics

/// 候选横向滚动的稳定锚点。身份字段不包含词频，允许同一候选重排后继续定位。
struct CandidateScrollAnchor: Equatable {
    let candidate: PinyinCandidate
    let index: Int
    let offsetWithinCandidate: CGFloat

    var identity: CandidateScrollIdentity {
        CandidateScrollIdentity(candidate)
    }
}

struct CandidateScrollIdentity: Hashable {
    let word: String
    let py: String
    let consumed: Int
    let source: PinyinCandidate.Source
    let codeHint: String

    init(_ candidate: PinyinCandidate) {
        word = candidate.word
        py = candidate.py
        consumed = candidate.consumed
        source = candidate.source
        codeHint = candidate.codeHint
    }
}

enum CandidateScrollAnchorPolicy {
    static func capture(
        candidates: [PinyinCandidate],
        itemFrames: [CGRect],
        contentOffsetX: CGFloat
    ) -> CandidateScrollAnchor? {
        guard !candidates.isEmpty, candidates.count == itemFrames.count else { return nil }
        guard let index = itemFrames.firstIndex(where: { $0.maxX > contentOffsetX }),
              index < candidates.count else { return nil }
        return CandidateScrollAnchor(
            candidate: candidates[index],
            index: index,
            offsetWithinCandidate: contentOffsetX - itemFrames[index].minX
        )
    }

    static func restoredOffset(
        candidates: [PinyinCandidate],
        itemFrames: [CGRect],
        anchor: CandidateScrollAnchor?,
        viewportWidth: CGFloat,
        contentWidth: CGFloat
    ) -> CGFloat {
        guard !candidates.isEmpty, candidates.count == itemFrames.count, let anchor else { return 0 }
        let targetIndex = candidates.firstIndex { CandidateScrollIdentity($0) == anchor.identity }
            ?? min(max(anchor.index, 0), candidates.count - 1)
        let proposed = itemFrames[targetIndex].minX + anchor.offsetWithinCandidate
        let maximum = max(0, contentWidth - max(0, viewportWidth))
        return min(max(0, proposed), maximum)
    }
}
