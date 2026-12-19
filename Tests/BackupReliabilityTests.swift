import Foundation
import SQLite3
import XCTest

final class BackupReliabilityTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi_restore_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testFailedRestoreRollsBackEveryAppliedFile() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("old-a".utf8).write(to: directory.appendingPathComponent("a.json"))
        try Data("old-b".utf8).write(to: directory.appendingPathComponent("b.json"))
        let files = ["a.json": Data("new-a".utf8), "b.json": Data("new-b".utf8)]
        enum InjectedFailure: Error { case write }
        XCTAssertThrowsError(try LocalRestoreTransaction.perform(files: files, directory: directory, write: { name, data in
            if name == "b.json" && data == Data("new-b".utf8) { throw InjectedFailure.write }
            try LocalRestoreTransaction.writeFile(name, data: data, directory: directory)
        }))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("a.json")), Data("old-a".utf8))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("b.json")), Data("old-b".utf8))
        XCTAssertFalse(try LocalRestoreTransaction.recover(directory: directory))
    }

    func testInterruptedRollbackIsRecoveredOnNextAttempt() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("old-a".utf8).write(to: directory.appendingPathComponent("a.json"))
        enum InjectedFailure: Error { case write }
        XCTAssertThrowsError(try LocalRestoreTransaction.perform(
            files: ["a.json": Data("new-a".utf8), "b.json": Data("new-b".utf8)], directory: directory,
            write: { name, data in
                if name == "b.json" || data == Data("old-a".utf8) { throw InjectedFailure.write }
                try LocalRestoreTransaction.writeFile(name, data: data, directory: directory)
            }
        ))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("a.json")), Data("new-a".utf8))
        XCTAssertTrue(try LocalRestoreTransaction.recover(directory: directory))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("a.json")), Data("old-a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("b.json").path))
        XCTAssertFalse(try LocalRestoreTransaction.recover(directory: directory))
    }

    func testRestoreJournalRejectsTraversalAndCreatesNewFilesOnlyAfterValidation() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertThrowsError(try LocalRestoreTransaction.perform(
            files: ["../outside.json": Data("bad".utf8)], directory: directory
        ))
        XCTAssertEqual(try LocalRestoreTransaction.perform(
            files: ["new.json": Data("[]".utf8)], directory: directory
        ), 1)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("new.json")), Data("[]".utf8))
        XCTAssertFalse(try LocalRestoreTransaction.recover(directory: directory))
    }

    func testSQLiteSnapshotsContainWALDataAndRestoreThroughLiveConnections() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("user.sqlite")
        let first = UserLexicon(databaseURL: url)
        let second = UserLexicon(databaseURL: url)
        first.learn(word: "恢复前词条", py: "hui'fu'qian'ci'tiao")
        let snapshot = try first.backupData()
        first.learn(word: "恢复后新增", py: "hui'fu'hou'xin'zeng")
        XCTAssertTrue(first.contains(word: "恢复后新增", py: "hui'fu'hou'xin'zeng"))
        XCTAssertTrue(second.allEntries(limit: 20).contains { $0.word == "恢复后新增" })
        try first.restore(data: snapshot)
        XCTAssertTrue(first.allEntries(limit: 20).contains { $0.word == "恢复前词条" })
        XCTAssertFalse(second.allEntries(limit: 20).contains { $0.word == "恢复后新增" })
        XCTAssertThrowsError(try first.restore(data: Data("not a database".utf8)))
        XCTAssertTrue(second.allEntries(limit: 20).contains { $0.word == "恢复前词条" })
    }

    func testSnapshotWithMatchingTableNamesButMissingColumnsCannotReplaceLexicon() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lexicon = UserLexicon(databaseURL: directory.appendingPathComponent("user.sqlite"))
        lexicon.learn(word: "保留", py: "bao'liu")
        let fixture = try sqliteFixture("CREATE TABLE user_words(word TEXT); CREATE TABLE bigrams(prev_word TEXT);", directory: directory)
        XCTAssertThrowsError(try lexicon.restore(data: fixture))
        XCTAssertTrue(lexicon.allEntries(limit: 20).contains { $0.word == "保留" })
    }

    func testLegacyLexiconSnapshotRestoresAndAddsNineKeyColumn() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = """
        CREATE TABLE user_words(word TEXT NOT NULL, py TEXT NOT NULL, abbr TEXT NOT NULL,
            len INTEGER NOT NULL, freq INTEGER NOT NULL DEFAULT 1, last_used REAL NOT NULL,
            pinned INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(word, py));
        CREATE TABLE bigrams(prev_word TEXT NOT NULL, next_word TEXT NOT NULL,
            freq INTEGER NOT NULL DEFAULT 1, last_used REAL NOT NULL, PRIMARY KEY(prev_word, next_word));
        INSERT INTO user_words VALUES('旧词', 'jiu''ci', 'jc', 2, 1, 0, 0);
        """
        let fixture = try sqliteFixture(schema, directory: directory)
        let lexicon = UserLexicon(databaseURL: directory.appendingPathComponent("user.sqlite"))
        try lexicon.restore(data: fixture)
        XCTAssertTrue(lexicon.allEntries(limit: 20).contains { $0.word == "旧词" })
        XCTAssertTrue(lexicon.savePersonalPronunciation(word: "龘", py: "da"))
        XCTAssertTrue(lexicon.contains(word: "龘", py: "da"))
    }

    private func sqliteFixture(_ schema: String, directory: URL) throws -> Data {
        let url = directory.appendingPathComponent("fixture-\(UUID().uuidString).sqlite")
        var database: OpaquePointer?
        let result = sqlite3_open(url.path, &database)
        let opened = try XCTUnwrap(database)
        defer { sqlite3_close_v2(opened) }
        XCTAssertEqual(result, SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(opened, schema, nil, nil, nil), SQLITE_OK)
        return try Data(contentsOf: url)
    }

    func testCognitiveMemorySnapshotRoundtripPreservesNotesAndClearsCachedContext() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        let note = ObsidianVaultNote(title: "恢复测试笔记", folder: .wiki, summary: "保留的摘要", bodyMarkdown: "保留的正文", source: "user_manual")
        db.upsertVaultNote(note)
        let data = try db.backupData()
        db.deleteVaultNote(slug: note.slug)
        XCTAssertNil(db.fetchVaultNote(slug: note.slug))
        try db.restore(data: data)
        XCTAssertEqual(db.fetchVaultNote(slug: note.slug)?.bodyMarkdown, "保留的正文")
        XCTAssertThrowsError(try db.restore(data: Data("broken".utf8)))
        XCTAssertNotNil(db.fetchVaultNote(slug: note.slug))
    }

    func testCognitiveMemoryRestoreBroadcastsCrossProcessCacheInvalidation() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        db.upsertVaultNote(ObsidianVaultNote(
            title: "缓存恢复通知测试",
            folder: .wiki,
            summary: "恢复后应重新读取",
            bodyMarkdown: "笔记正文",
            source: "user_manual"
        ))
        let snapshot = try db.backupData()
        let notification = expectation(description: "keyboard process receives cognitive restore invalidation")
        let observer = AppGroupNotifications.Observer(name: AppGroupNotifications.cognitiveMemoryChanged) {
            notification.fulfill()
        }
        defer { withExtendedLifetime(observer) {} }

        try db.restore(data: snapshot)

        wait(for: [notification], timeout: 1.0)
    }

    func testDryRunRestoreValidatesPayloadWithoutMutatingLiveFiles() throws {
        let validPayload = LingxiBackup.Payload(
            schemaVersion: LingxiBackup.currentSchemaVersion,
            createdAt: Date(timeIntervalSince1970: 1_760_000_123),
            files: [
                "lingxi_settings.json": Data(#"{"candidateBarHeight":52}"#.utf8)
            ]
        )
        let encrypted = try LingxiBackup.encrypt(password: "strong-pass-123", payload: validPayload, appVersion: "7.1.0")
        let dryAndPayload = try LingxiBackup.dryRunAndDecrypt(data: encrypted, password: "strong-pass-123")
        XCTAssertEqual(dryAndPayload.payload.files.count, 1)
        let report = dryAndPayload.report
        XCTAssertEqual(report.schemaVersion, LingxiBackup.currentSchemaVersion)
        XCTAssertEqual(report.appVersion, "7.1.0")
        XCTAssertEqual(report.fileCount, 1)
        XCTAssertEqual(report.fileNames, ["lingxi_settings.json"])
        XCTAssertFalse(report.includesLexicon)
        XCTAssertEqual(try LingxiBackup.dryRunRestore(data: encrypted, password: "strong-pass-123"), report)

        let badJSONPayload = LingxiBackup.Payload(
            schemaVersion: LingxiBackup.currentSchemaVersion,
            createdAt: Date(),
            files: ["lingxi_settings.json": Data("{corrupt-json".utf8)]
        )
        let badJSONEncrypted = try LingxiBackup.encrypt(password: "strong-pass-123", payload: badJSONPayload, appVersion: "7.1.0")
        XCTAssertThrowsError(try LingxiBackup.dryRunRestore(data: badJSONEncrypted, password: "strong-pass-123"))

        let badSQLitePayload = LingxiBackup.Payload(
            schemaVersion: LingxiBackup.currentSchemaVersion,
            createdAt: Date(),
            files: [LingxiBackup.sqliteFileName: Data("not-sqlite-header".utf8)]
        )
        let badSQLEncrypted = try LingxiBackup.encrypt(password: "strong-pass-123", payload: badSQLitePayload, appVersion: "7.1.0")
        XCTAssertThrowsError(try LingxiBackup.dryRunRestore(data: badSQLEncrypted, password: "strong-pass-123"))
    }
}
