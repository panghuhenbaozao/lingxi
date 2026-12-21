import Foundation
import XCTest

/// 回归测试：VMode 数值安全边界、折扣/房贷文案与计算边界、模板密码框隐私门控、
/// 以及 LinkPrivacyCleaner 保留百分号编码与通用 `?s=` 搜索参数。
final class InputSafetyAndPrivacyP0Tests: XCTestCase {

    func testVModeExtremeNumericAndEdgeInputsDoNotCrashOrEmitNaN() {
        // 极端大数不得在 Int(totalInches / 12.0) 触发浮点转整型溢出崩溃
        let extremeCm = VModeToolEngine.candidates(forBody: "999999999999999999999cm")
        XCTAssertTrue(extremeCm.isEmpty, "超出合理上界的单位换算应安全拒绝")

        // 合法单位换算仍正常工作
        let normalCm = VModeToolEngine.candidates(forBody: "180cm")
        XCTAssertFalse(normalCm.isEmpty)
        XCTAssertTrue(normalCm.contains(where: { $0.contains("1.8 米") }))

        // 折扣文案不得出现“85折折后”重复“折”字
        let disc = VModeToolEngine.candidates(forBody: "299z85")
        XCTAssertFalse(disc.isEmpty)
        XCTAssertFalse(disc[0].contains("折折"), "折扣文案不应重复“折”字：\(disc[0])")
        XCTAssertTrue(disc[0].contains("85折后"))

        // 极小正利率不得因 (1+r)^n == 1 触发除零产出 nan
        let tinyLoan = VModeToolEngine.candidates(forBody: "dk100/30/0.0000000000000001")
        XCTAssertFalse(tinyLoan.isEmpty)
        XCTAssertFalse(tinyLoan[0].lowercased().contains("nan"))
        XCTAssertFalse(tinyLoan[0].lowercased().contains("inf"))
    }

    func testDynamicTemplateBlocksClipboardAndGeoInSecureField() {
        let rendered = DynamicTemplateEngine.render(
            "口令={{剪贴板}}|地={{当前城市}}|市={{当前位置}}",
            allowClipboard: true,
            allowGeo: true,
            isSecureField: true
        )
        XCTAssertEqual(rendered, "口令=|地=|市=", "密码框中动态模板不得展开剪贴板与定位信息")
    }

    func testLinkPrivacyCleanerPreservesEncodedTokensAndGenericSearchParam() {
        // 保留带 + / = 百分号编码的签名 token 不被 URLComponents.queryItems 二次重编码破坏
        let raw = "https://www.xiaohongshu.com/discovery/item/66abc123?xsec_token=AB%2B12%2F34%3D%3D&appuid=leak999&utm_source=share"
        let cleaned = LinkPrivacyCleaner.clean(raw)
        XCTAssertEqual(
            cleaned.extractedCleanURL,
            "https://www.xiaohongshu.com/discovery/item/66abc123?xsec_token=AB%2B12%2F34%3D%3D"
        )

        // 通用站点 `?s=keyword` 搜索参数不得被误删
        let wp = LinkPrivacyCleaner.clean("https://blog.example.com/?s=swift&utm_medium=social")
        XCTAssertEqual(wp.extractedCleanURL, "https://blog.example.com/?s=swift")

        // X / Twitter 的分享参数 `s` 仍被精准剥离
        let tweet = LinkPrivacyCleaner.clean("https://x.com/user/status/123456?s=20&t=abc")
        XCTAssertEqual(tweet.extractedCleanURL, "https://x.com/user/status/123456")
    }
}
