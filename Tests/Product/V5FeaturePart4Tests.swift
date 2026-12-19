import CryptoKit
import UIKit
import XCTest

final class V5FeaturePart4Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
    }

    func testV580FullUnicodeCoverageZeroTruncAndNaturalTypingFeel() throws {
        guard let dbURL = findTestDBURL() else {
            throw XCTSkip("未找到测试词库 pinyin.sqlite")
        }
        let engine = PinyinEngine(databaseURL: dbURL)
        var settings = LingxiSettings()
        settings.userLearningEnabled = false
        settings.geoLocationBoostEnabled = false

        // 1. 全字库无截断检索：高频拥挤音节（yi/xuan/kun/rong/miao/zhe）与 Unicode 扩展生僻字（幵/龘/並/亂）100% 可打
        let yiWords = Set(engine.query(raw: "yi", settings: settings).candidates.map(\.word))
        for expectedYi in ["一", "衣", "祎", "翊", "熠", "懿", "肄", "劓", "壹", "薏"] {
            XCTAssertTrue(yiWords.contains(expectedYi), "单音节 yi 应完整包含汉字 \(expectedYi)，不得被候选上限截断")
        }
        XCTAssertGreaterThanOrEqual(yiWords.filter { $0.count == 1 }.count, 140, "yi 应返回全部规范字与扩展生僻字")

        let rareChecks: [(String, String)] = [
            ("xuan", "煊"),
            ("kun", "堃"),
            ("rong", "镕"),
            ("miao", "淼"),
            ("zhe", "喆"),
            ("jian", "幵"),
            ("da", "龘"),
            ("bing", "並"),
        ]
        for (py, ch) in rareChecks {
            let words = Set(engine.query(raw: py, settings: settings).candidates.map(\.word))
            XCTAssertTrue(words.contains(ch), "全拼 \(py) 必须能打出汉字 \(ch)")
        }

        // 2. 九宫格 T9 无截断校验：此前因 LIMIT 1200 丢失的 W/X/Y/Z 单字（煊/瑄/壹/薏/栀/祉）与扩展字全部恢复
        let t9XuanWords = Set(engine.queryT9(digits: "9826", lockedSyllables: [], settings: settings).candidates.map(\.word))
        XCTAssertTrue(t9XuanWords.contains("煊"), "T9 九宫格 9826(xuan) 必须包含 煊")
        XCTAssertTrue(t9XuanWords.contains("瑄"), "T9 九宫格 9826(xuan) 必须包含 瑄")

        let t9YiWords = Set(engine.queryT9(digits: "94", lockedSyllables: [], settings: settings).candidates.map(\.word))
        for ch in ["壹", "薏", "祎", "翊"] {
            XCTAssertTrue(t9YiWords.contains(ch), "T9 九宫格 94(yi) 必须包含 \(ch)，不得被简拼双字词淹没")
        }
        let t9ZhiWords = Set(engine.queryT9(digits: "944", lockedSyllables: [], settings: settings).candidates.map(\.word))
        for ch in ["栀", "祉", "痔", "栉"] {
            XCTAssertTrue(t9ZhiWords.contains(ch), "T9 九宫格 944(zhi) 必须包含 \(ch)，不得被简拼三字词淹没")
        }
        let t9DaWords = Set(engine.queryT9(digits: "32", lockedSyllables: [], settings: settings).candidates.map(\.word))
        XCTAssertTrue(t9DaWords.contains("龘"), "T9 九宫格 32(da) 必须能打出 龘")

        // 3. 现代口语热词补充词包（全拼、简拼、九宫格同步生效）
        XCTAssertEqual(engine.query(raw: "aduiduidui", settings: settings).candidates.first?.word, "啊对对对")
        XCTAssertTrue(engine.query(raw: "addd", settings: settings).candidates.prefix(3).contains(where: { $0.word == "啊对对对" }))
        XCTAssertEqual(engine.query(raw: "yiduluanhui", settings: settings).candidates.first?.word, "已读乱回")
        XCTAssertEqual(engine.query(raw: "jushenzhineng", settings: settings).candidates.first?.word, "具身智能")

        // 4. 自然打字手感：正常多词短语绝不被邻键纠错劫持，而真实错拼依然精准纠正
        let naturalPhrases: [(String, String)] = [
            ("tashuo", "他说"),
            ("quna", "去哪"),
            ("woxiangquchifan", "我想去吃饭"),
        ]
        for (raw, expected) in naturalPhrases {
            let res = engine.query(raw: raw, settings: settings)
            XCTAssertNil(res.correctedHint, "正常合法短语 \(raw) 不得被误判为错拼")
            XCTAssertEqual(res.candidates.first?.word, expected, "\(raw) 首选应保持 \(expected)")
        }

        XCTAssertEqual(engine.query(raw: "meiyuo", settings: settings).candidates.first?.word, "没有")
        XCTAssertEqual(engine.query(raw: "shengme", settings: settings).candidates.first?.word, "什么")
        XCTAssertEqual(engine.query(raw: "mihao", settings: settings).candidates.first?.word, "你好")
        XCTAssertEqual(engine.query(raw: "zidao", settings: settings).candidates.first?.word, "知道")

        // 5. 简拼动态热区集合：首字母后必须包含全部合法声母，杜绝 nh/wm/zd 简拼漂移到元音键
        let seg = PinyinSegmenter()
        XCTAssertTrue(seg.validNextLetters(for: "n", scheme: .quanpin).contains("h"))
        XCTAssertTrue(seg.validNextLetters(for: "w", scheme: .quanpin).contains("m"))
        XCTAssertTrue(seg.validNextLetters(for: "z", scheme: .quanpin).contains("d"))

        // 6. 顶栏保留表情符号入口及旧版配置向后兼容（v7.1 极简默认隐藏，已有用户配置保留）
        XCTAssertTrue(ToolbarButtonID.allCases.contains(.symbols))
        let legacyDecoded = try JSONDecoder().decode(LingxiSettings.self, from: Data("{\"toolbarLayout\":[{\"buttonID\":\"ai\",\"isVisible\":true,\"order\":0}]}".utf8))
        XCTAssertTrue(legacyDecoded.toolbarLayout.contains(where: { $0.buttonID == .symbols }))

        // 7. v5.8.1 关键修复：多音长读音前缀绝不遮蔽短读音精确字（「这」zhe vs zhei、「嗯」en vs eng、「称」chen vs cheng）
        XCTAssertEqual(engine.query(raw: "zhe", settings: settings).candidates.first?.word, "这", "zhe 首选必须是 这，不得被 zhei 前缀遮蔽沉底")
        XCTAssertEqual(engine.queryT9(digits: "943", lockedSyllables: [], settings: settings).candidates.first?.word, "这", "九宫格 943(zhe) 首选必须是 这")
        XCTAssertEqual(engine.query(raw: "en", settings: settings).candidates.first?.word, "嗯", "en 首选必须是 嗯，不得被 eng 遮蔽")
        let chenTop16 = engine.query(raw: "chen", settings: settings).candidates.prefix(16).map(\.word)
        XCTAssertTrue(chenTop16.contains("称"), "chen 前排精确候选必须包含多音字 称（不得被 cheng 挤到生僻字之后）")

        // 8. 单音节平翘舌温和兜底：未开模糊音打 ze 时前 6 位也应给出「这」，打 si 给出「是」
        let zeTop6 = engine.query(raw: "ze", settings: settings).candidates.prefix(6).map(\.word)
        XCTAssertEqual(zeTop6.first, "则")
        XCTAssertTrue(zeTop6.contains("这"), "单音节 ze 应温和兜底提供 这")
        let siTop6 = engine.query(raw: "si", settings: settings).candidates.prefix(6).map(\.word)
        XCTAssertTrue(siTop6.contains("是"), "单音节 si 应温和兜底提供 是")

        // 9. 长句/多字输入下的首屏单字直出与大池单字保底（打很多字也能立刻在前 8 位点到首音节单字，且展开单字池 >= 30 字）
        for (longRaw, expectedFirstSingle) in [
            ("zheli", "这"),
            ("zhelidedongxi", "这"),
            ("woxiangquchifanzuijintianqizhenhao", "我"),
            ("yiqiqukankanba", "一"),
        ] {
            let longRes = engine.query(raw: longRaw, settings: settings)
            let firstScreenSingles = longRes.candidates.prefix(8).filter { $0.word.count == 1 }.map(\.word)
            XCTAssertTrue(firstScreenSingles.contains(expectedFirstSingle), "长输入 \(longRaw) 首屏前 8 项必须直接包含单字 \(expectedFirstSingle)")
        }
        let yiLongSingles = engine.query(raw: "yiqiqukankanba", settings: settings).candidates.filter { $0.word.count == 1 }
        XCTAssertGreaterThanOrEqual(yiLongSingles.count, 80, "长句输入下首音节展开单字池应完整保留 80+ 单字")
    }
}
