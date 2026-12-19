import Foundation
import XCTest

/// P0-5：外部 lingxi:// 深链的参数校验与应用内确认策略回归。
final class DeepLinkPolicyP0Tests: XCTestCase {

    private func url(_ string: String, file: StaticString = #filePath, line: UInt = #line) -> URL {
        guard let url = URL(string: string) else {
            XCTFail("测试 URL 无法解析: \(string)", file: file, line: line)
            return URL(fileURLWithPath: "/")
        }
        return url
    }

    // MARK: - voice-translate 解析

    func testVoiceTranslateValidAutostartAndMode() {
        let action = DeepLinkPolicy.parse(url("lingxi://voice-translate?autostart=1&mode=zhToEn"))
        XCTAssertEqual(action, .voiceTranslate(mode: .zhToEn, autoStartRequested: true))
    }

    func testVoiceTranslateAllModesRoundTrip() {
        for mode in VoiceTranslateMode.allCases {
            let action = DeepLinkPolicy.parse(url("lingxi://voice-translate?mode=\(mode.rawValue)&autostart=0"))
            XCTAssertEqual(action, .voiceTranslate(mode: mode, autoStartRequested: false), "模式 \(mode.rawValue) 应被接受")
        }
    }

    func testVoiceTranslateNoQueryOpensWithoutAutoStart() {
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://voice-translate")),
                       .voiceTranslate(mode: nil, autoStartRequested: false))
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://voice-translate?mode=enToZh")),
                       .voiceTranslate(mode: .enToZh, autoStartRequested: false))
    }

    func testVoiceTranslateRejectsInvalidMode() {
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?mode=frToZh")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?mode=")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?mode")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?mode=zhToEn&mode=enToZh")))
    }

    func testVoiceTranslateRejectsInvalidAutostartValues() {
        for raw in ["true", "2", "yes", "01", ""] {
            let link = "lingxi://voice-translate?autostart=\(raw)"
            XCTAssertNil(DeepLinkPolicy.parse(url(link)), "autostart=\(raw) 应被拒绝")
        }
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?autostart")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?autostart=1&autostart=0")))
    }

    func testVoiceTranslateRejectsUnknownQueryKeys() {
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?autostart=1&extra=1")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?AutoStart=1")))
    }

    // MARK: - screenshot-ai 解析

    func testScreenshotAIValidAutoFlag() {
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?auto=1")),
                       .screenshotAI(autoAnalyzeRequested: true, deleteAssetID: nil))
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?auto=0")),
                       .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: nil))
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://screenshot-ai")),
                       .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: nil))
    }

    func testScreenshotAIValidDeleteAssetID() {
        let id = "B84E8479-475C-4727-A4A4-B77AA9980897/L0/001"
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?deleteId=\(id)")),
                       .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: id))
        // 合法的百分号编码在解码后仍应通过
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?deleteId=abc%2Fdef")),
                       .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: "abc/def"))
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?auto=0&deleteId=asset_1-2")),
                       .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: "asset_1-2"))
    }

    func testScreenshotAIRejectsBothAutoAndDeleteID() {
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?auto=1&deleteId=asset_1")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?deleteId=asset_1&auto=1")))
    }

    func testScreenshotAIRejectsInvalidAutoAndDuplicateKeys() {
        for raw in ["true", "2", ""] {
            XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?auto=\(raw)")))
        }
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?auto")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?auto=1&auto=1")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?auto=1&unknown=1")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?deleteId=a&deleteId=b")))
    }

    func testScreenshotAIRejectsInvalidDeleteIDs() {
        let invalidIDs = [
            "",
            "..",
            "../secret",
            "abc..def",
            "a%20b",
            "a%09b",
            "a%0Ab",
            "a%00b",
            "abc%3Bdrop",
            "%E4%B8%AD%E6%96%87",
            "a+b",
            String(repeating: "a", count: 161),
        ]
        for raw in invalidIDs {
            let link = "lingxi://screenshot-ai?deleteId=\(raw)"
            XCTAssertNil(DeepLinkPolicy.parse(url(link)), "deleteId=\(raw) 应被拒绝")
        }
        // 恰好 160 个字符仍合法
        let maxID = String(repeating: "a", count: 160)
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://screenshot-ai?deleteId=\(maxID)")),
                       .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: maxID))
    }

    // MARK: - voice-warmup 解析

    func testVoiceWarmupRequiresNoQuery() {
        XCTAssertEqual(DeepLinkPolicy.parse(url("lingxi://voice-warmup")), .voiceWarmup)
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-warmup?x=1")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-warmup?autostart=1")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-warmup?&")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-warmup?foo")))
    }

    // MARK: - scheme / host / 结构校验

    func testRejectsWrongSchemeHostOrStructure() {
        XCTAssertNil(DeepLinkPolicy.parse(url("https://voice-translate?autostart=1")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://unknown-host")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate/extra?autostart=1")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://voice-translate?autostart=1#frag")))
        XCTAssertNil(DeepLinkPolicy.parse(url("lingxi://user@voice-translate?autostart=1")))
        XCTAssertTrue(DeepLinkPolicy.isSupportedHost("voice-translate"))
        XCTAssertTrue(DeepLinkPolicy.isSupportedHost("screenshot-ai"))
        XCTAssertTrue(DeepLinkPolicy.isSupportedHost("voice-warmup"))
        XCTAssertFalse(DeepLinkPolicy.isSupportedHost("keyboard-receipt"))
        XCTAssertFalse(DeepLinkPolicy.isSupportedHost(nil))
    }

    // MARK: - isValidScreenshotAssetID

    func testScreenshotAssetIDValidator() {
        XCTAssertTrue(DeepLinkPolicy.isValidScreenshotAssetID("B84E8479-475C-4727-A4A4-B77AA9980897/L0/001"))
        XCTAssertTrue(DeepLinkPolicy.isValidScreenshotAssetID("asset_1-2/3"))
        XCTAssertTrue(DeepLinkPolicy.isValidScreenshotAssetID(String(repeating: "z", count: 160)))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID(""))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID(String(repeating: "z", count: 161)))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("../x"))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("a..b"))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("a b"))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("a\tb"))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("a\nb"))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("a\u{0000}b"))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("a.b"))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("a:b"))
        XCTAssertFalse(DeepLinkPolicy.isValidScreenshotAssetID("截图"))
    }

    // MARK: - 确认策略

    func testSafeActionsRequireNoConfirmation() {
        let provider = "测试服务（OpenAI · api.example.com）"
        XCTAssertNil(DeepLinkPolicy.confirmation(
            for: .voiceTranslate(mode: .zhToEn, autoStartRequested: false), providerLabel: provider))
        XCTAssertNil(DeepLinkPolicy.confirmation(
            for: .voiceTranslate(mode: nil, autoStartRequested: false), providerLabel: provider))
        XCTAssertNil(DeepLinkPolicy.confirmation(
            for: .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: nil), providerLabel: provider))
    }

    func testRiskyActionsRequireConfirmation() {
        let provider = "测试服务（OpenAI · api.example.com）"
        XCTAssertNotNil(DeepLinkPolicy.confirmation(
            for: .voiceTranslate(mode: .zhToEn, autoStartRequested: true), providerLabel: provider))
        XCTAssertNotNil(DeepLinkPolicy.confirmation(
            for: .screenshotAI(autoAnalyzeRequested: true, deleteAssetID: nil), providerLabel: provider))
        XCTAssertNotNil(DeepLinkPolicy.confirmation(
            for: .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: "asset_1"), providerLabel: provider))
        XCTAssertNotNil(DeepLinkPolicy.confirmation(for: .voiceWarmup, providerLabel: provider))
    }

    func testConfirmationCopyNamesProviderAndTriggerForAI() {
        let provider = "测试服务（OpenAI · api.example.com）"
        let voice = DeepLinkPolicy.confirmation(
            for: .voiceTranslate(mode: .zhToEn, autoStartRequested: true), providerLabel: provider)
        XCTAssertNotNil(voice)
        XCTAssertFalse(voice?.title.isEmpty ?? true)
        XCTAssertFalse(voice?.confirmButtonTitle.isEmpty ?? true)
        XCTAssertTrue(voice?.message.contains(provider) ?? false, "语音转换确认必须点名 AI 服务商")
        XCTAssertTrue(voice?.message.contains("voice-translate") ?? false, "确认文案必须说明触发来源")
        XCTAssertTrue(voice?.message.contains("发送") ?? false, "确认文案必须说明内容会发送给服务商")

        let vision = DeepLinkPolicy.confirmation(
            for: .screenshotAI(autoAnalyzeRequested: true, deleteAssetID: nil), providerLabel: provider)
        XCTAssertTrue(vision?.message.contains(provider) ?? false, "识图确认必须点名 AI 服务商")
        XCTAssertTrue(vision?.message.contains("screenshot-ai") ?? false)
        XCTAssertTrue(vision?.message.contains("发送") ?? false)
    }

    func testDeleteConfirmationMentionsScreenshotAndSystemPrompt() {
        let delete = DeepLinkPolicy.confirmation(
            for: .screenshotAI(autoAnalyzeRequested: false, deleteAssetID: "asset_1"), providerLabel: "任意服务")
        XCTAssertNotNil(delete)
        XCTAssertTrue(delete?.message.contains("删除") ?? false)
        XCTAssertTrue(delete?.message.contains("截屏") ?? false)
        XCTAssertTrue(delete?.message.contains("系统") ?? false, "删除确认必须说明系统确认弹窗随后出现")
        XCTAssertTrue(delete?.message.contains("screenshot-ai") ?? false)
    }

    func testWarmupConfirmationMentionsMicrophoneAndEngine() {
        let warmup = DeepLinkPolicy.confirmation(for: .voiceWarmup, providerLabel: "任意服务")
        XCTAssertNotNil(warmup)
        XCTAssertTrue(warmup?.message.contains("麦克风") ?? false)
        XCTAssertTrue(warmup?.message.contains("语音引擎") ?? false)
        XCTAssertTrue(warmup?.message.contains("voice-warmup") ?? false)
        XCTAssertFalse(warmup?.confirmButtonTitle.isEmpty ?? true)
    }

    func testConfirmationFallsBackWhenProviderLabelIsEmpty() {
        let vision = DeepLinkPolicy.confirmation(
            for: .screenshotAI(autoAnalyzeRequested: true, deleteAssetID: nil), providerLabel: "   ")
        XCTAssertNotNil(vision)
        XCTAssertTrue(vision?.message.contains("AI 服务") ?? false)
    }
}
