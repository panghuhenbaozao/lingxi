import CoreGraphics
import Foundation
import XCTest

final class CandidateBarLayoutCacheTests: XCTestCase {
    func testLayoutOnlyInvalidatesWhenGeometryCandidatesOrFontChange() {
        var cache = CandidateBarLayoutCache()

        XCTAssertTrue(cache.shouldLayout(size: CGSize(width: 390, height: 48), contentSignature: "nihao|collapsed", fontSize: 16.5))
        XCTAssertFalse(cache.shouldLayout(size: CGSize(width: 390, height: 48), contentSignature: "nihao|collapsed", fontSize: 16.5))
        XCTAssertTrue(cache.shouldLayout(size: CGSize(width: 390, height: 48), contentSignature: "nihao|expanded", fontSize: 16.5))
        XCTAssertTrue(cache.shouldLayout(size: CGSize(width: 390, height: 48), contentSignature: "nihao|expanded", fontSize: 18))
        XCTAssertTrue(cache.shouldLayout(size: CGSize(width: 375, height: 48), contentSignature: "nihao|expanded", fontSize: 18))
        XCTAssertFalse(cache.shouldLayout(size: CGSize(width: 375, height: 48), contentSignature: "nihao|expanded", fontSize: 18))
        cache.invalidate()
        XCTAssertTrue(cache.shouldLayout(size: CGSize(width: 375, height: 48), contentSignature: "nihao|expanded", fontSize: 18))
    }
}
