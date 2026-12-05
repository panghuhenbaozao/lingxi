import XCTest

final class MigrationsTests: XCTestCase {
    func testMigratesLegacyV0AndV1SettingsWhilePreservingKeys() throws {
        let legacyJSON = Data(#"{"inputScheme":"xiaohe","candidateBarHeight":99,"candidateFontSize":8,"customLegacyFlag":"keep-me"}"#.utf8)
        let (migrated, status) = SchemaMigrationEngine.migrateSettingsJSON(legacyJSON)
        guard case .migrated(let fromV, let toV, let steps) = status else {
            return XCTFail("Expected .migrated status, got \(status)")
        }
        XCTAssertEqual(fromV, 0)
        XCTAssertEqual(toV, SchemaMigrationEngine.currentSettingsVersion)
        XCTAssertTrue(steps.contains("clamp_candidate_bar_height"))
        XCTAssertTrue(steps.contains("clamp_candidate_font_size"))

        let dict = try XCTUnwrap(try JSONSerialization.jsonObject(with: migrated) as? [String: Any])
        XCTAssertEqual((dict["schemaVersion"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual(dict["inputScheme"] as? String, "xiaohe")
        XCTAssertEqual(dict["customLegacyFlag"] as? String, "keep-me")
        XCTAssertEqual((dict["candidateBarHeight"] as? NSNumber)?.doubleValue ?? 0, 64, accuracy: 0.001)
        XCTAssertEqual((dict["candidateFontSize"] as? NSNumber)?.doubleValue ?? 0, 14, accuracy: 0.001)

        // Second pass must be idempotent (.upToDate).
        let (_, secondStatus) = SchemaMigrationEngine.migrateSettingsJSON(migrated)
        XCTAssertEqual(secondStatus, .upToDate(version: SchemaMigrationEngine.currentSettingsVersion))

        // LingxiSettings still decodes migrated JSON seamlessly.
        let decoded = try JSONDecoder().decode(LingxiSettings.self, from: migrated)
        XCTAssertEqual(decoded.inputScheme, .xiaohe)
        XCTAssertEqual(decoded.candidateBarHeight, 64, accuracy: 0.001)
        XCTAssertEqual(decoded.candidateFontSize, 14, accuracy: 0.001)
    }

    func testRefusesDowngradeOrCorruptPayloadViaSafeModeAndPreservesBackup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let corruptURL = dir.appendingPathComponent("corrupt.json")
        let corruptBytes = Data("not-valid-json{{{".utf8)
        try corruptBytes.write(to: corruptURL)
        let corruptStatus = SchemaMigrationEngine.migrateSettingsFileIfNeeded(at: corruptURL)
        if case .safeMode(_, let backupURL) = corruptStatus {
            XCTAssertNotNil(backupURL)
            XCTAssertEqual(try Data(contentsOf: corruptURL), corruptBytes, "Corrupt primary file must remain untouched")
        } else {
            XCTFail("Expected safeMode for corrupt JSON")
        }

        let futureBytes = Data(#"{"schemaVersion":999,"inputScheme":"wubi86"}"#.utf8)
        let (_, futureStatus) = SchemaMigrationEngine.migrateSettingsJSON(futureBytes)
        if case .safeMode(let reason, _) = futureStatus {
            XCTAssertTrue(reason.contains("999"))
        } else {
            XCTFail("Expected safeMode for future schemaVersion")
        }

        let legacyURL = dir.appendingPathComponent("lingxi_settings.json")
        let v1Bytes = Data(#"{"schemaVersion":1,"inputScheme":"ziranma"}"#.utf8)
        try v1Bytes.write(to: legacyURL)
        let upgradeStatus = SchemaMigrationEngine.migrateSettingsFileIfNeeded(at: legacyURL)
        if case .migrated(let fromV, let toV, _) = upgradeStatus {
            XCTAssertEqual(fromV, 1)
            XCTAssertEqual(toV, 2)
        } else {
            XCTFail("Expected .migrated status on disk")
        }
        let preBakURL = dir.appendingPathComponent("lingxi_settings.json.pre-migration.bak")
        XCTAssertEqual(try Data(contentsOf: preBakURL), v1Bytes)
    }
}
