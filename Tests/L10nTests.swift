import XCTest

final class L10nTests: XCTestCase {
    func testFallsBackToProvidedCopyWhenKeyIsMissing() {
        let resolved = L10n.tr("missing.localization.key", fallback: "无痕模式已开启")
        XCTAssertEqual(resolved, "无痕模式已开启")

        let emptyKey = L10n.tr("", fallback: "默认文案")
        XCTAssertEqual(emptyKey, "默认文案")
    }
}
