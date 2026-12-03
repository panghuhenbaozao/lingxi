import Foundation
import XCTest

final class AppRedesignTests: XCTestCase {
    func testSignedOutAccountHasVisibleLoginEntry() {
        let text = AccountSummaryText.make(isCloudSignedIn: false, isLocalAccount: false,
            username: "", email: "", lastSyncedAt: nil)
        XCTAssertEqual(text.title, "登录灵犀")
        XCTAssertTrue(text.subtitle.contains("不登录"))
    }

    func testLocalAccountShowsItIsNotCloudSignedIn() {
        let text = AccountSummaryText.make(isCloudSignedIn: false, isLocalAccount: true,
            username: "小林", email: "", lastSyncedAt: nil)
        XCTAssertEqual(text.title, "小林")
        XCTAssertEqual(text.subtitle, "本机档案 · 未开启云同步")
    }

    func testCloudAccountShowsSyncStateAndEmail() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let text = AccountSummaryText.make(isCloudSignedIn: true, isLocalAccount: false,
            username: "", email: "me@example.com", lastSyncedAt: now.addingTimeInterval(-180), now: now)
        XCTAssertEqual(text.title, "灵犀用户")
        XCTAssertTrue(text.subtitle.hasPrefix("me@example.com · 上次同步"))
        let neverSynced = AccountSummaryText.make(isCloudSignedIn: true, isLocalAccount: false,
            username: "A", email: "", lastSyncedAt: nil)
        XCTAssertEqual(neverSynced.subtitle, "云端已连接 · 还没有同步过")
    }

    func testAIServiceEntryIsSearchableWithCommonKeyAndProviderTerms() {
        for query in ["密钥", "Key", "API", "DeepSeek", "模型"] {
            XCTAssertTrue(KeyboardSettingsPage.aiServices.matches(query), query)
        }
    }
}
