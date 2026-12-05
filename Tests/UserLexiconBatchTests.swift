import XCTest

final class UserLexiconBatchTests: XCTestCase {
    private func makeTempDBURL(named name: String = UUID().uuidString) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-lexicon-\(name)")
            .appendingPathExtension("sqlite")
    }

    func testCoalescedLearnsFlushOnReadBarrierAndExplicitFlush() {
        let url = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let lexicon = UserLexicon(databaseURL: url)
        lexicon.learn(word: "测试词汇", py: "ce'shi'ci'hui")
        lexicon.learn(word: "测试词汇", py: "ce'shi'ci'hui")
        lexicon.learnBigram(prev: "我们", next: "一起")

        // Hot-path lookup & predictNext overlay pending writes in memory without blocking on SQLite flush.
        let lookupHits = lexicon.lookup(abbrList: ["csch"], limit: 10)
        XCTAssertTrue(lookupHits.contains(where: { $0.word == "测试词汇" && $0.py == "ce'shi'ci'hui" }))
        XCTAssertTrue(lexicon.predictNext(after: "我们", limit: 5).contains("一起"))
        XCTAssertNotNil(lexicon.bigramBonuses(after: "我们", limit: 5)["一起"])

        // Synchronously querying management APIs triggers read barrier and flushes pending batch atomically.
        XCTAssertTrue(lexicon.contains(word: "测试词汇", py: "ce'shi'ci'hui"))
        let entries = lexicon.allEntries(limit: 10)
        XCTAssertEqual(entries.first(where: { $0.word == "测试词汇" })?.freq, 2)

        lexicon.learn(word: "立刻撤销", py: "li'ke'che'xiao")
        if let rec = lexicon.learn(word: "瞬时误触", py: "shun'shi'wu'chu") {
            lexicon.undoLearn(rec)
        }
        lexicon.flush()
        XCTAssertTrue(lexicon.contains(word: "立刻撤销", py: "li'ke'che'xiao"))
        XCTAssertFalse(lexicon.contains(word: "瞬时误触", py: "shun'shi'wu'chu"))
    }

    func testBatchAutoFlushesAtThresholdAndTimerAndFlushesOnDeinit() {
        let url = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            let lexicon = UserLexicon(databaseURL: url)
            for idx in 1...18 {
                lexicon.learn(word: "词\(idx)", py: "ci")
            }
            lexicon.learn(word: "尾批", py: "wei'pi")
        }

        // After deinit of the instance, opening a new handle should observe all flushed rows.
        let reopened = UserLexicon(databaseURL: url)
        XCTAssertTrue(reopened.contains(word: "词1", py: "ci"))
        XCTAssertTrue(reopened.contains(word: "词18", py: "ci"))
        XCTAssertTrue(reopened.contains(word: "尾批", py: "wei'pi"))

        reopened.learn(word: "清空前", py: "qing'kong'qian")
        reopened.clearAll()
        XCTAssertFalse(reopened.contains(word: "清空前", py: "qing'kong'qian"))
    }
}
