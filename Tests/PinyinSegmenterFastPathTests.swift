import XCTest

final class PinyinSegmenterFastPathTests: XCTestCase {
    func testLongInputTakesLinearSinglePathAndPreservesOptimalSyllables() {
        let seg = PinyinSegmenter()
        let long20 = "jintiantianqizhenhao"
        XCTAssertGreaterThan(long20.count, PinyinSegmenter.longInputFastPathThreshold)
        let seg20 = seg.segmentations(raw: long20, scheme: .quanpin)
        XCTAssertEqual(seg20.count, 1, "Inputs > 16 chars should use single-best linear Viterbi path")
        XCTAssertEqual(seg20.first?.map(\.text), ["jin", "tian", "tian", "qi", "zhen", "hao"])

        let long60 = String(repeating: "women", count: 12)
        let seg60 = seg.segmentations(raw: long60, scheme: .quanpin)
        XCTAssertEqual(seg60.count, 1)
        XCTAssertEqual(seg60.first?.count, 24)
    }

    func testShortAmbiguousInputsRetainMultipleSegmentations() {
        let seg = PinyinSegmenter()
        let xian = seg.segmentations(raw: "xian", scheme: .quanpin)
        let variants = Set(xian.map { $0.map(\.text) })
        XCTAssertTrue(variants.contains(["xian"]))
        XCTAssertTrue(variants.contains(["xi", "an"]))
    }

    func testT9SegmentationsCacheAndValidNextLettersFastPath() {
        let seg = PinyinSegmenter()
        let first = seg.t9Segmentations(digits: "64426")
        let second = seg.t9Segmentations(digits: "64426")
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(first, second)
        seg.clearCache()
        XCTAssertEqual(seg.t9Segmentations(digits: "64426"), first)

        let afterZH = seg.validNextLetters(for: "zh", scheme: .quanpin)
        XCTAssertTrue(afterZH.contains("a"))
        XCTAssertTrue(afterZH.contains("e"))
        XCTAssertTrue(afterZH.contains("o"))
        XCTAssertTrue(afterZH.contains("u"))

        let afterNI = seg.validNextLetters(for: "ni", scheme: .quanpin)
        XCTAssertTrue(afterNI.contains("h"))
        XCTAssertTrue(afterNI.contains("n"))
    }
}
