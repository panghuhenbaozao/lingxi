import Foundation
import XCTest

/// P0-5（位置/地理隐私默认值）回归：
/// - 新安装 `aiGeoContextEnabled` 默认关闭；
/// - 旧配置（无迁移标记）即使曾为 true，升级后首次解码也强制关闭并写入迁移标记；
/// - 迁移标记存在且为 true 后，用户显式开启的 true 可以正常持久化与回读；
/// - 迁移不改变其他无关默认值。
final class GeoPrivacyDefaultsP0Tests: XCTestCase {
    private let enabledKey = "aiGeoContextEnabled"
    private let migratedKey = "aiGeoContextDefaultOffMigrated"

    private func decode(_ json: String) throws -> LingxiSettings {
        try JSONDecoder().decode(LingxiSettings.self, from: Data(json.utf8))
    }

    private func encodeObject(_ settings: LingxiSettings) throws -> [String: Any] {
        let data = try JSONEncoder().encode(settings)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - 1. 新安装默认值

    func testNewInstallDefaultsAIGeoContextOffAndIsAlreadyMigrated() {
        let settings = LingxiSettings()
        XCTAssertFalse(settings.aiGeoContextEnabled)
        XCTAssertTrue(settings.aiGeoContextDefaultOffMigrated)
    }

    func testDecodingEmptyLegacyJSONDefaultsOffAndMarksMigrated() throws {
        let decoded = try decode("{}")
        XCTAssertFalse(decoded.aiGeoContextEnabled)
        XCTAssertTrue(decoded.aiGeoContextDefaultOffMigrated)
    }

    // MARK: - 2. 旧配置一次性迁移

    func testLegacyJSONWithEnabledTrueAndNoMarkerIsForcedOff() throws {
        let decoded = try decode(#"{"aiGeoContextEnabled":true}"#)
        XCTAssertFalse(decoded.aiGeoContextEnabled, "旧版默认开启的配置升级后必须强制关闭")
        XCTAssertTrue(decoded.aiGeoContextDefaultOffMigrated)
    }

    func testLegacyJSONWithEnabledFalseAndNoMarkerStaysOffAndMarksMigrated() throws {
        let decoded = try decode(#"{"aiGeoContextEnabled":false}"#)
        XCTAssertFalse(decoded.aiGeoContextEnabled)
        XCTAssertTrue(decoded.aiGeoContextDefaultOffMigrated)
    }

    func testMarkerPresentButFalseIsTreatedAsUnmigrated() throws {
        let decoded = try decode(#"{"aiGeoContextEnabled":true,"aiGeoContextDefaultOffMigrated":false}"#)
        XCTAssertFalse(decoded.aiGeoContextEnabled)
        XCTAssertTrue(decoded.aiGeoContextDefaultOffMigrated)
    }

    func testLegacyMigrationPreservesUnrelatedSavedValues() throws {
        let decoded = try decode(#"{"aiGeoContextEnabled":true,"inputScheme":"xiaohe","candidateBarHeight":58,"geoLocationBoostEnabled":false,"incognitoModeEnabled":true}"#)
        XCTAssertFalse(decoded.aiGeoContextEnabled)
        XCTAssertEqual(decoded.inputScheme, .xiaohe)
        XCTAssertEqual(decoded.candidateBarHeight, 58, accuracy: 0.001)
        XCTAssertFalse(decoded.geoLocationBoostEnabled)
        XCTAssertTrue(decoded.incognitoModeEnabled)
    }

    // MARK: - 3. 迁移后用户显式选择正常生效

    func testMigratedJSONWithEnabledTruePreservesOptIn() throws {
        let decoded = try decode(#"{"aiGeoContextEnabled":true,"aiGeoContextDefaultOffMigrated":true}"#)
        XCTAssertTrue(decoded.aiGeoContextEnabled)
        XCTAssertTrue(decoded.aiGeoContextDefaultOffMigrated)
    }

    func testMigratedJSONWithEnabledFalseStaysOff() throws {
        let decoded = try decode(#"{"aiGeoContextEnabled":false,"aiGeoContextDefaultOffMigrated":true}"#)
        XCTAssertFalse(decoded.aiGeoContextEnabled)
        XCTAssertTrue(decoded.aiGeoContextDefaultOffMigrated)
    }

    func testMigratedJSONWithoutEnabledKeyDefaultsOff() throws {
        let decoded = try decode(#"{"aiGeoContextDefaultOffMigrated":true}"#)
        XCTAssertFalse(decoded.aiGeoContextEnabled)
        XCTAssertTrue(decoded.aiGeoContextDefaultOffMigrated)
    }

    // MARK: - 4. 编码/解码往返

    func testRoundTripPersistsMarkerAndExplicitOptInTrue() throws {
        var settings = LingxiSettings()
        settings.aiGeoContextEnabled = true
        let object = try encodeObject(settings)
        XCTAssertEqual(object[enabledKey] as? Bool, true)
        XCTAssertEqual(object[migratedKey] as? Bool, true, "迁移标记必须真正写入持久化 JSON")

        let decoded = try JSONDecoder().decode(LingxiSettings.self, from: try JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.aiGeoContextEnabled)
        XCTAssertTrue(decoded.aiGeoContextDefaultOffMigrated)
    }

    func testRoundTripAfterMigrationKeepsForcedOffStable() throws {
        // 模拟升级路径：旧 JSON -> 解码强制关闭 -> 重新编码 -> 再次解码仍关闭且不会重新开启
        let migrated = try decode(#"{"aiGeoContextEnabled":true}"#)
        let encoded = try JSONEncoder().encode(migrated)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object[enabledKey] as? Bool, false)
        XCTAssertEqual(object[migratedKey] as? Bool, true)
        let reloaded = try JSONDecoder().decode(LingxiSettings.self, from: encoded)
        XCTAssertFalse(reloaded.aiGeoContextEnabled)
        XCTAssertTrue(reloaded.aiGeoContextDefaultOffMigrated)
    }

    // MARK: - 5. 无关默认值保持不变

    func testUnrelatedDefaultsAreUnchanged() throws {
        let settings = LingxiSettings()
        XCTAssertTrue(settings.geoLocationBoostEnabled)
        XCTAssertTrue(settings.typingStatsEnabled)
        XCTAssertTrue(settings.typingStatsDefaultMigratedV52)
        XCTAssertTrue(settings.keySoundEnabled)
        XCTAssertTrue(settings.userLearningEnabled)
        XCTAssertFalse(settings.incognitoModeEnabled)
        XCTAssertEqual(settings.inputScheme, .quanpin)
        XCTAssertEqual(settings.layoutMode, .qwerty26)
        XCTAssertEqual(settings.candidateBarHeight, 50, accuracy: 0.001)
        XCTAssertEqual(settings.candidateFontSize, 16.5, accuracy: 0.001)

        // 旧 JSON 缺少迁移字段之外的字段时，回退默认值也不应被本次改动影响
        let legacy = try decode(#"{"aiGeoContextEnabled":true}"#)
        XCTAssertTrue(legacy.geoLocationBoostEnabled)
        XCTAssertTrue(legacy.typingStatsEnabled)
        XCTAssertEqual(legacy.layoutMode, .qwerty26)
        XCTAssertEqual(legacy.candidateBarHeight, 50, accuracy: 0.001)
    }
}
