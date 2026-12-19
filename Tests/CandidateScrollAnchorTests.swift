import CoreGraphics
import XCTest

final class CandidateScrollAnchorTests: XCTestCase {
    private func candidate(_ word: String, source: PinyinCandidate.Source = .dictionary) -> PinyinCandidate {
        PinyinCandidate(
            word: word,
            py: "",
            lp: 0,
            consumed: word.count,
            isExact: true,
            source: source
        )
    }

    func testRestoresOffsetAroundSameCandidateAfterWidthsChange() throws {
        let old = [candidate("甲"), candidate("乙"), candidate("丙")]
        let oldFrames = [
            CGRect(x: 6, y: 0, width: 50, height: 40),
            CGRect(x: 62, y: 0, width: 60, height: 40),
            CGRect(x: 128, y: 0, width: 70, height: 40)
        ]
        let anchor = CandidateScrollAnchorPolicy.capture(
            candidates: old,
            itemFrames: oldFrames,
            contentOffsetX: 70
        )

        let updated = [candidate("甲"), candidate("乙"), candidate("丙")]
        let updatedFrames = [
            CGRect(x: 6, y: 0, width: 80, height: 40),
            CGRect(x: 92, y: 0, width: 45, height: 40),
            CGRect(x: 143, y: 0, width: 90, height: 40)
        ]
        let restored = CandidateScrollAnchorPolicy.restoredOffset(
            candidates: updated,
            itemFrames: updatedFrames,
            anchor: try XCTUnwrap(anchor),
            viewportWidth: 100,
            contentWidth: 250
        )

        XCTAssertEqual(restored, 100, accuracy: 0.001)
    }

    func testUsesNearestIndexWhenAnchorCandidateDisappears() throws {
        let old = [candidate("甲"), candidate("乙"), candidate("丙")]
        let frames = [
            CGRect(x: 6, y: 0, width: 40, height: 40),
            CGRect(x: 52, y: 0, width: 40, height: 40),
            CGRect(x: 98, y: 0, width: 40, height: 40)
        ]
        let anchor = CandidateScrollAnchorPolicy.capture(
            candidates: old,
            itemFrames: frames,
            contentOffsetX: 100
        )

        let updated = [candidate("甲"), candidate("乙")]
        let updatedFrames = [
            CGRect(x: 6, y: 0, width: 40, height: 40),
            CGRect(x: 52, y: 0, width: 40, height: 40)
        ]
        let restored = CandidateScrollAnchorPolicy.restoredOffset(
            candidates: updated,
            itemFrames: updatedFrames,
            anchor: try XCTUnwrap(anchor),
            viewportWidth: 80,
            contentWidth: 160
        )

        XCTAssertEqual(restored, 54, accuracy: 0.001)
    }

    func testReturnsZeroForEmptyCandidatesAndFrames() throws {
        let anchor = CandidateScrollAnchorPolicy.capture(
            candidates: [],
            itemFrames: [],
            contentOffsetX: 40
        )
        XCTAssertNil(anchor)

        let restored = CandidateScrollAnchorPolicy.restoredOffset(
            candidates: [],
            itemFrames: [],
            anchor: CandidateScrollAnchor(
                candidate: candidate("甲"),
                index: 0,
                offsetWithinCandidate: 10
            ),
            viewportWidth: 100,
            contentWidth: 200
        )
        XCTAssertEqual(restored, 0, accuracy: 0.001)
    }

    func testFollowsCandidateIdentityAfterReordering() throws {
        let old = [candidate("甲"), candidate("乙"), candidate("丙")]
        let oldFrames = [
            CGRect(x: 6, y: 0, width: 40, height: 40),
            CGRect(x: 52, y: 0, width: 40, height: 40),
            CGRect(x: 98, y: 0, width: 40, height: 40)
        ]
        let anchor = CandidateScrollAnchorPolicy.capture(
            candidates: old,
            itemFrames: oldFrames,
            contentOffsetX: 70
        )

        let reordered = [candidate("丙"), candidate("甲"), candidate("乙")]
        let reorderedFrames = [
            CGRect(x: 6, y: 0, width: 40, height: 40),
            CGRect(x: 52, y: 0, width: 40, height: 40),
            CGRect(x: 98, y: 0, width: 40, height: 40)
        ]
        let restored = CandidateScrollAnchorPolicy.restoredOffset(
            candidates: reordered,
            itemFrames: reorderedFrames,
            anchor: try XCTUnwrap(anchor),
            viewportWidth: 100,
            contentWidth: 240
        )

        XCTAssertEqual(restored, 116, accuracy: 0.001)
    }

    func testClampsRestoredOffsetToMaximumScrollPosition() throws {
        let old = [candidate("甲"), candidate("乙")]
        let oldFrames = [
            CGRect(x: 6, y: 0, width: 40, height: 40),
            CGRect(x: 52, y: 0, width: 40, height: 40)
        ]
        let anchor = CandidateScrollAnchorPolicy.capture(
            candidates: old,
            itemFrames: oldFrames,
            contentOffsetX: 60
        )
        let updatedFrames = [
            CGRect(x: 6, y: 0, width: 40, height: 40),
            CGRect(x: 152, y: 0, width: 40, height: 40)
        ]
        let restored = CandidateScrollAnchorPolicy.restoredOffset(
            candidates: old,
            itemFrames: updatedFrames,
            anchor: try XCTUnwrap(anchor),
            viewportWidth: 100,
            contentWidth: 200
        )

        XCTAssertEqual(restored, 100, accuracy: 0.001)
    }

    func testReturnsZeroForNewGenerationWithoutAnAnchor() {
        let updated = [candidate("新候选")]
        let frames = [CGRect(x: 6, y: 0, width: 80, height: 40)]

        let restored = CandidateScrollAnchorPolicy.restoredOffset(
            candidates: updated,
            itemFrames: frames,
            anchor: nil,
            viewportWidth: 100,
            contentWidth: 100
        )

        XCTAssertEqual(restored, 0, accuracy: 0.001)
    }
}
