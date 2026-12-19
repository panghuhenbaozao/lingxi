import XCTest

final class CandidatePriorityStateTests: XCTestCase {
    private func candidate(_ word: String, py: String, score: Double = 1) -> PinyinCandidate {
        PinyinCandidate(word: word, py: py, lp: score, consumed: 8, isExact: true, source: .dictionary)
    }

    func testPresentationRequeryKeepsAlternativesWithDifferentPinyin() {
        var priority = CandidatePriorityState()
        priority.replace(with: [candidate("西安", py: "xi'an"), candidate("先", py: "xian")], generation: 10)
        priority.advance(from: 10, to: 11, preserving: true)

        let result = priority.applying(to: [candidate("鲜", py: "xian")], generation: 11)

        XCTAssertEqual(result.map(\.word), ["西安", "先", "鲜"])
        XCTAssertEqual(result.map(\.py), ["xi'an", "xian", "xian"])
        XCTAssertEqual(priority.applying(to: [], generation: 10), [])
    }

    func testNewInputDoesNotInheritOldCorrection() {
        var priority = CandidatePriorityState()
        priority.replace(with: [candidate("已改的句子", py: "yi'gai'de'ju'zi")], generation: 20)
        priority.advance(from: 20, to: 21, preserving: false)

        XCTAssertEqual(priority.applying(to: [candidate("新输入", py: "xin'shu'ru")], generation: 21).map(\.word), ["新输入"])
    }

    func testStalePriorityCannotBeRevivedByLifecycleRecovery() {
        var priority = CandidatePriorityState()
        priority.replace(with: [candidate("旧候选", py: "jiu'hou'xuan")], generation: 30)
        priority.advance(from: 31, to: 32, preserving: true)

        XCTAssertEqual(priority.applying(to: [], generation: 32), [])
    }

    func testCorrectionTakesPriorityWithoutDroppingGlideAlternativesOrDuplicatingWords() {
        var priority = CandidatePriorityState()
        let glide = candidate("原句", py: "yuan'ju")
        let alternate = candidate("滑行备选", py: "hua'xing'bei'xuan")
        let correction = candidate("改后句", py: "yuan'ju", score: 20)
        priority.replace(with: [glide, alternate], generation: 40)
        priority.prepend(correction, generation: 40)
        priority.advance(from: 40, to: 41, preserving: true)

        let result = priority.applying(to: [candidate("改后句", py: "yuan'ju", score: 0), glide], generation: 41)

        XCTAssertEqual(result.map(\.word), ["改后句", "原句", "滑行备选"])
        XCTAssertEqual(result.first?.lp, 20)
    }
}
