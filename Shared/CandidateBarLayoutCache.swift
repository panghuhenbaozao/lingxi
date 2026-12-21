import CoreGraphics
import Foundation

struct CandidateBarLayoutCache {
    private struct Key: Equatable {
        let size: CGSize
        let contentSignature: String
        let fontSize: CGFloat
    }

    private var lastKey: Key?

    mutating func shouldLayout(size: CGSize, contentSignature: String, fontSize: CGFloat) -> Bool {
        let key = Key(size: size, contentSignature: contentSignature, fontSize: fontSize)
        guard key != lastKey else { return false }
        lastKey = key
        return true
    }

    mutating func invalidate() {
        lastKey = nil
    }
}
