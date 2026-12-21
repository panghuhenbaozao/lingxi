import Foundation
import XCTest

/// 回归测试：VMode 数值安全边界、折扣/房贷文案与计算边界、模板密码框隐私门控、
/// 以及 LinkPrivacyCleaner 保留百分号编码与通用 `?s=` 搜索参数。
final class InputSafetyAndPrivacyP0Tests: PrivacyIsolatedTestCase {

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

    func testClipboardStoreZeroDiskWriteInIncognitoAndSecureField() throws {
        let storageURL = AppGroup.fileURL("lingxi_clipboard.json")
        try setIncognito(true)
        XCTAssertNil(ClipboardStore.record("无痕剪贴板测试", changeCount: 77))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storageURL.path), "无痕模式不得生成剪贴板持久化文件")
        XCTAssertEqual(ClipboardStore.lastHandledChangeCount(), -1)

        try setIncognito(false)
        PrivacyGate.clearAudit()
        XCTAssertNil(ClipboardStore.record("密码框测试文本", changeCount: 88, isSecureField: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storageURL.path), "密码框不得写入剪贴板持久化文件")
        XCTAssertEqual(PrivacyGate.recentDenials().first?.reason, .secureField)
    }

    func testCognitiveDBBlocksDecisionMetaAndVaultWritesInIncognito() throws {
        try setIncognito(true)
        let db = AICognitiveMemoryDB.shared

        let rec = AutopilotDecisionRecord(
            settingKey: "typoCorrectionEnabled",
            settingTitle: "错拼纠错",
            oldValue: "关",
            newValue: "开",
            reason: "测试",
            evidence: "测试",
            confidence: 0.9,
            source: "local_auto"
        )
        db.insertDecision(rec)
        XCTAssertTrue(db.fetchDecisions().isEmpty, "无痕模式下不得写入托管决策记录")

        db.setMeta("persona_digest", value: "无痕期间不应写入画像")
        XCTAssertNil(db.getMeta("persona_digest"), "无痕模式下不得写入学习画像元数据")

        let wroteNote = db.upsertVaultNote(ObsidianVaultNote(
            title: "无痕禁止落盘笔记",
            summary: "摘要",
            bodyMarkdown: "正文"
        ))
        XCTAssertFalse(wroteNote, "无痕模式下 upsertVaultNote 应返回 false")
    }

    func testGeoLocationContextPOIIndexCacheUpdatesOnMutation() {
        var ctx = GeoLocationContext()
        ctx.pois = [
            GeoPOIEntry(word: "国贸", pinyin: "guo'mao", abbr: "gm", t9Abbr: "46", category: "商圈", boostScore: 3.0),
            GeoPOIEntry(word: "三里屯", pinyin: "san'li'tun", abbr: "slt", t9Abbr: "758", category: "商圈", boostScore: 2.5),
            GeoPOIEntry(word: "望京", pinyin: "wang'jing", abbr: "wj", t9Abbr: "95", category: "商圈", boostScore: 2.0)
        ]
        XCTAssertEqual(ctx.matchCandidates(rawInput: "sanlitun", isT9: false).first?.word, "三里屯")

        // 修改中间 POI（首尾及总数不变），缓存必须精确失效并命中新词
        ctx.pois[1] = GeoPOIEntry(word: "中关村", pinyin: "zhong'guan'cun", abbr: "zgc", t9Abbr: "942", category: "商圈", boostScore: 2.8)
        XCTAssertTrue(ctx.matchCandidates(rawInput: "sanlitun", isT9: false).isEmpty)
        XCTAssertEqual(ctx.matchCandidates(rawInput: "zhongguancun", isT9: false).first?.word, "中关村")
    }
}
