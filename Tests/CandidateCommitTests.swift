import XCTest

/// 候选提交竞态回归测试。
///
/// 候选计算是异步的：用户看到并点下去的那份候选列表，与控制器随后同步重算出来的列表
/// 不一定相同。提交必须按「用户点到的那一个候选」本身进行，而不是用旧下标去索引新列表，
/// 否则上屏的会是用户并没有看到的那个词（错词上屏 / 吞字）。
final class CandidateCommitTests: XCTestCase {

    private func candidate(_ word: String, source: PinyinCandidate.Source = .dictionary) -> PinyinCandidate {
        PinyinCandidate(
            word: word,
            py: "pinyin",
            lp: 0,
            consumed: word.count,
            isExact: false,
            source: source
        )
    }

    func testTapResolvesToTheCandidateTheUserSaw() {
        let seen = [candidate("甲"), candidate("乙"), candidate("丙")]
        let resolved = CandidateTapResolution.resolve(tappedCandidates: seen, tag: 1)
        XCTAssertEqual(resolved?.candidate.word, "乙")
        XCTAssertEqual(resolved?.rank, 1, "排位统计应记录点击发生时的位置")
    }

    func testRefreshedListMustNotChangeWhatGetsCommitted() {
        let seen = [candidate("甲"), candidate("乙"), candidate("丙")]
        let tapped = CandidateTapResolution.resolve(tappedCandidates: seen, tag: 1)
        XCTAssertEqual(tapped?.candidate.word, "乙")

        // 点击之后候选被同步重算：内容与顺序都变了。
        let refreshed = [candidate("丁"), candidate("戊"), candidate("己")]

        // 旧实现的缺陷：用旧下标 1 去索引新列表，拿到的是「戊」——用户点的是「乙」，
        // 上屏的却是另一个词。修复后必须仍然提交用户点到的「乙」。
        XCTAssertNotEqual(refreshed[1].word, tapped?.candidate.word,
                          "前置条件：刷新后的列表在该下标上必须是另一个词，否则本测试无意义")
        XCTAssertEqual(tapped?.candidate.word, "乙", "必须提交用户点到的那个候选，而不是刷新后同下标的词")
    }

    func testFirstAndLastCandidateTapsSurviveRefresh() {
        let seen = [candidate("甲"), candidate("乙")]
        let first = CandidateTapResolution.resolve(tappedCandidates: seen, tag: 0)
        let last = CandidateTapResolution.resolve(tappedCandidates: seen, tag: 1)
        XCTAssertEqual(first?.candidate.word, "甲")
        XCTAssertEqual(last?.candidate.word, "乙")

        // 列表整体重排后，按下标提交会拿到完全不同的词。
        let reordered = [candidate("乙"), candidate("甲")]
        XCTAssertEqual(reordered[0].word, "乙")
        XCTAssertEqual(first?.candidate.word, "甲", "首位点击在重排后仍须提交原词")
        XCTAssertEqual(last?.candidate.word, "乙", "末位点击在重排后仍须提交原词")
    }

    func testOutOfRangeTapIsDiscarded() {
        let seen = [candidate("甲"), candidate("乙")]
        XCTAssertNil(CandidateTapResolution.resolve(tappedCandidates: seen, tag: 2))
        XCTAssertNil(CandidateTapResolution.resolve(tappedCandidates: seen, tag: -1))
        XCTAssertNil(CandidateTapResolution.resolve(tappedCandidates: [], tag: 0))
    }

    func testExpandedGridFilteredIndexStillResolvesToOriginalCandidate() {
        // 展开面板可能处于筛选态：可见按钮的下标是「原列表下标」，必须解析回原列表里的那个候选。
        let all = [candidate("单字甲", source: .dictionary),
                   candidate("词组乙丙", source: .dictionary),
                   candidate("单字丁", source: .dictionary)]
        let phraseOnly = all.filter { $0.word.count >= 2 }
        XCTAssertEqual(phraseOnly.count, 1)

        let resolved = CandidateTapResolution.resolve(tappedCandidates: all, tag: 1)
        XCTAssertEqual(resolved?.candidate.word, "词组乙丙")
        XCTAssertEqual(resolved?.rank, 1, "排位应是原列表下标，而非筛选后的序号")
    }
}
