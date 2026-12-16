import Foundation
import SQLite3
import XCTest

final class UserLexiconExportTests: XCTestCase {
    func testBigramBonusesKeepStrongDatabaseEntriesAheadOfPendingEntries() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserLexiconBigrams-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("lexicon")
        let lexicon = UserLexicon(databaseURL: url)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { if let handle { sqlite3_close(handle) } }
        let now = Date().timeIntervalSince1970
        for index in 0..<24 {
            let sql = "INSERT INTO bigrams(prev_word, next_word, freq, last_used) VALUES('前词', '强项\(index)', \(100 - index), \(now))"
            XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        }
        for index in 0..<9 {
            lexicon.learnBigram(prev: "前词", next: "新项\(index)")
        }

        let bonuses = lexicon.bigramBonuses(after: "前词", limit: 24)
        XCTAssertEqual(bonuses.count, 24)
        XCTAssertTrue((0..<24).allSatisfy { bonuses["强项\($0)"] != nil })
        XCTAssertTrue((0..<9).allSatisfy { bonuses["新项\($0)"] == nil })
    }

    func testFailedBigramTransactionKeepsPendingLearningForRetry() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserLexiconRetry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("lexicon")
        let lexicon = UserLexicon(databaseURL: url)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { if let handle { sqlite3_close(handle) } }
        XCTAssertEqual(sqlite3_exec(handle, "CREATE TRIGGER reject_bigrams BEFORE INSERT ON bigrams BEGIN SELECT RAISE(ABORT, 'blocked'); END;", nil, nil, nil), SQLITE_OK)

        lexicon.learnBigram(prev: "前词", next: "待重试")
        lexicon.flush()
        XCTAssertEqual(lexicon.predictNext(after: "前词"), ["待重试"])

        XCTAssertEqual(sqlite3_exec(handle, "DROP TRIGGER reject_bigrams;", nil, nil, nil), SQLITE_OK)
        lexicon.flush()
        XCTAssertEqual(lexicon.predictNext(after: "前词"), ["待重试"])
    }

    func testExportRoundTripsMoreThanFiveThousandEntriesWithoutTruncation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserLexiconExport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            let source = UserLexicon(databaseURL: directory.appendingPathComponent("source.sqlite"))
            let destination = UserLexicon(databaseURL: directory.appendingPathComponent("destination.sqlite"))
            let count = 5_001
            let input = (0..<count).map { index in
                "ci tiao\t词条\(index)\t\(index + 2)\t\(index.isMultiple(of: 2) ? 1 : 0)"
            }.joined(separator: "\n")
            XCTAssertEqual(source.importTSV(input), count)

            let exported = source.exportTSV()
            let rows = exported.split(separator: "\n").filter { !$0.hasPrefix("#") }
            XCTAssertEqual(rows.count, count)
            XCTAssertEqual(destination.importTSV(exported), count)
            XCTAssertEqual(destination.allEntries(limit: count + 1).count, count)
            // 每条词频不同，导出顺序稳定；完整文本同时核对词条、拼音、频次和置顶位。
            XCTAssertEqual(destination.exportTSV(), exported)
        }
    }
}
