import XCTest

final class SettingsReliabilityTests: XCTestCase {
    private var primaryFile: String!
    private var backupFile: String!

    override func setUp() {
        super.setUp()
        let token = UUID().uuidString
        primaryFile = "test_lingxi_settings_\(token).json"
        backupFile = "test_lingxi_settings_\(token).json.bak"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: AppGroup.fileURL(primaryFile))
        try? FileManager.default.removeItem(at: AppGroup.fileURL(backupFile))
        super.tearDown()
    }

    func testRecoversFromBackupWhenPrimarySettingsJSONIsCorrupted() throws {
        var first = LingxiSettings()
        first.inputScheme = .xiaohe
        first.incognitoModeEnabled = true
        XCTAssertTrue(first.save(to: primaryFile, backupFileName: backupFile))

        var second = first
        second.inputScheme = .wubi86
        XCTAssertTrue(second.save(to: primaryFile, backupFileName: backupFile))

        // Corrupt primary JSON on disk
        try Data("{corrupted-json".utf8).write(to: AppGroup.fileURL(primaryFile), options: [.atomic])

        let recovered = LingxiSettings.load(from: primaryFile, backupFileName: backupFile)
        XCTAssertEqual(recovered.inputScheme, .xiaohe)
        XCTAssertTrue(recovered.incognitoModeEnabled)
    }
}
