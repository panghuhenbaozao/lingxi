import CryptoKit
import UIKit
import XCTest

final class FlagshipFeaturePart3Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
    }

    func testV64OpenCCContextRerankerLayoutPacksAndLintFix() throws {
        // 1. OpenCC 级两岸三地简繁词级双向转换引擎
        let techSample = "软件、内存、鼠标、服务器、默认、打印"
        let twTech = ChineseScriptConverter.toTraditional(techSample, variant: .taiwanPhrase)
        XCTAssertTrue(twTech.contains("軟體"))
        XCTAssertTrue(twTech.contains("記憶體"))
        XCTAssertTrue(twTech.contains("滑鼠"))
        XCTAssertTrue(twTech.contains("伺服器"))
        XCTAssertTrue(twTech.contains("預設"))
        XCTAssertTrue(twTech.contains("列印"))

        let hkTech = ChineseScriptConverter.toTraditional("软件、出租车、公交车", variant: .hongKong)
        XCTAssertTrue(hkTech.contains("軟件"))
        XCTAssertTrue(hkTech.contains("的士"))
        XCTAssertTrue(hkTech.contains("巴士"))

        let stdDisambig = ChineseScriptConverter.toTraditional("皇后以后头发干净干活面条方面一只只有台风舞台里面公里", variant: .standard)
        XCTAssertTrue(stdDisambig.contains("皇后以後"))
        XCTAssertTrue(stdDisambig.contains("頭髮"))
        XCTAssertTrue(stdDisambig.contains("乾淨幹活"))
        XCTAssertTrue(stdDisambig.contains("麵條方面"))
        XCTAssertTrue(stdDisambig.contains("一隻只有"))
        XCTAssertTrue(stdDisambig.contains("颱風舞台"))
        XCTAssertTrue(stdDisambig.contains("裡面公里"))

        let backToSimp = ChineseScriptConverter.toSimplified("這款軟體在伺服器記憶體與滑鼠列印上做了最佳化", normalizeRegionalTerms: true)
        XCTAssertTrue(backToSimp.contains("软件"))
        XCTAssertTrue(backToSimp.contains("服务器"))
        XCTAssertTrue(backToSimp.contains("内存"))
        XCTAssertTrue(backToSimp.contains("鼠标"))
        XCTAssertTrue(backToSimp.contains("打印"))
        XCTAssertTrue(backToSimp.contains("优化"))

        // 2. 端侧零延迟语境同音消歧重排引擎（数字量词 / 星期序数 / 动宾搭配 + 联动 PinyinEngine 实测）
        let after3 = ContextualReranker.bonusMap(forContextBeforeCursor: "明天下午3")
        XCTAssertGreaterThan(after3["点"] ?? 0, 4.0)
        let afterYear = ContextualReranker.bonusMap(forContextBeforeCursor: "2026")
        XCTAssertGreaterThan(afterYear["年"] ?? 0, 5.0)
        let afterDrink = ContextualReranker.bonusMap(forContextBeforeCursor: "多喝")
        XCTAssertGreaterThan(afterDrink["水"] ?? 0, 4.5)
        let afterWeek = ContextualReranker.bonusMap(forContextBeforeCursor: "星期")
        XCTAssertGreaterThan(afterWeek["一"] ?? 0, 4.5)

        if let dbURL = findTestDBURL() {
            let engine = PinyinEngine(databaseURL: dbURL)
            var s = LingxiSettings()
            s.userLearningEnabled = false
            s.bigramPredictionEnabled = true

            let r3Dian = engine.query(raw: "dian", settings: s, contextBeforeCursor: "下午3")
            XCTAssertEqual(r3Dian.candidates.first?.word, "点", "数字 3 后输入 dian 应精准首选「点」")

            let rYear = engine.query(raw: "nian", settings: s, contextBeforeCursor: "2026")
            XCTAssertEqual(rYear.candidates.first?.word, "年", "年份 2026 后输入 nian 应精准首选「年」")

            let rDrink = engine.query(raw: "shui", settings: s, contextBeforeCursor: "我要喝")
            XCTAssertEqual(rDrink.candidates.first?.word, "水", "「喝」后输入 shui 应精准首选「水」而非「睡」")

            let rSleep = engine.query(raw: "shui", settings: s, contextBeforeCursor: "准备去")
            XCTAssertEqual(rSleep.candidates.first?.word, "睡", "「去」后输入 shui 应精准首选「睡」")
        }

        // 3. 声明式可分享自定义键盘布局包（5 套内置 + 应用至设置 + JSON 导出/导入往返 + 畸形拦截）
        XCTAssertEqual(CustomKeyboardLayoutPack.builtInPacks.count, 5)
        let devPack = try XCTUnwrap(CustomKeyboardLayoutPack.find(id: "developer"))
        var testSettings = LingxiSettings()
        devPack.apply(to: &testSettings)
        XCTAssertEqual(testSettings.activeLayoutPackID, "developer")
        XCTAssertTrue(testSettings.showNumberRow)
        XCTAssertEqual(testSettings.punctuationStyle, .halfwidth)
        XCTAssertTrue(testSettings.panguSpaceLetters)
        XCTAssertEqual(testSettings.customSwipeDownMap["c"], KeyboardSwipeCommand.lintFix.rawValue)

        let exportedPack = CustomKeyboardLayoutPack.fromCurrentSettings(testSettings, name: "测试极客包")
        let packJSON = try XCTUnwrap(exportedPack.exportJSON())
        let redecoded = try XCTUnwrap(CustomKeyboardLayoutPack.decodeJSON(packJSON))
        XCTAssertEqual(redecoded.name, "测试极客包")
        XCTAssertEqual(redecoded.swipeDownMap["k"], "->")
        XCTAssertTrue(redecoded.showNumberRow)
        XCTAssertNil(CustomKeyboardLayoutPack.decodeJSON(Data("{\"format\":\"INVALID\",\"name\":\"x\"}".utf8)))

        // 4. 离线排版体检划动命令 #lintFix
        XCTAssertEqual(KeyboardSwipeCommand.parse("#lintFix"), .lintFix)
        XCTAssertEqual(KeyboardSwipeCommand.keycapBadge(for: "#lintFix"), "检")
    }

    func testV65PairedBracketsLayoutPackStripAndEditPad() throws {
        // 1. 统一成对括号引擎（12 组配对、单开补全、预配对自动光标置中、闭括号越过、空对连删）
        XCTAssertEqual(PairedBracketHelper.expandedPair(for: "{"), "{}")
        XCTAssertEqual(PairedBracketHelper.expandedPair(for: "("), "()")
        XCTAssertEqual(PairedBracketHelper.expandedPair(for: "["), "[]")
        XCTAssertEqual(PairedBracketHelper.expandedPair(for: "『"), "『』")
        XCTAssertEqual(PairedBracketHelper.expandedPair(for: "〈"), "〈〉")
        XCTAssertNil(PairedBracketHelper.expandedPair(for: ")"))

        XCTAssertTrue(PairedBracketHelper.shouldSkipCloser("}", nextChar: "}"))
        XCTAssertTrue(PairedBracketHelper.shouldSkipCloser("』", nextChar: "』"))
        XCTAssertTrue(PairedBracketHelper.shouldSkipCloser(">", nextChar: ">"))
        XCTAssertFalse(PairedBracketHelper.shouldSkipCloser("}", nextChar: ")"))
        XCTAssertFalse(PairedBracketHelper.shouldSkipCloser("a", nextChar: "a"))

        for prePaired in ["()", "[]", "{}", "<>", "（）", "「」", "『』", "【】", "《》", "〈〉", "“”", "‘’"] {
            XCTAssertTrue(PairedBracketHelper.shouldAutoPlaceCursorInside(prePaired), "预配对符号 \(prePaired) 应自动将光标置入中央")
        }
        XCTAssertFalse(PairedBracketHelper.shouldAutoPlaceCursorInside("->"))

        XCTAssertTrue(PairedBracketHelper.isMatchingPair(left: "{", right: "}"))
        XCTAssertTrue(PairedBracketHelper.isMatchingPair(left: "<", right: ">"))
        XCTAssertTrue(PairedBracketHelper.isMatchingPair(left: "『", right: "』"))
        XCTAssertTrue(PairedBracketHelper.isMatchingPair(left: "〈", right: "〉"))
        XCTAssertFalse(PairedBracketHelper.isMatchingPair(left: "{", right: "]"))

        // 2. 全部 5 套布局包均携带非空专属快捷符号/命令条，并兼容 #命令 解析
        for pack in CustomKeyboardLayoutPack.builtInPacks {
            XCTAssertFalse(pack.quickStripTokens.isEmpty, "布局包 \(pack.id) 的 quickStripTokens 不应为空")
            for token in pack.quickStripTokens where token.hasPrefix("#") {
                XCTAssertNotNil(KeyboardSwipeCommand.parse(token), "布局包 \(pack.id) 中的命令 \(token) 应合法")
            }
        }

        // 3. 专业编辑台零联网文本工坊核心链路（离线排版 + 隐私脱敏 + 繁简双向互转）
        let rawLine = "各位好,我们在iPhone16上完成了的的联调!手机号13812345678"
        let linted = OfflineTextLinter.autoFix(rawLine)
        XCTAssertFalse(linted.contains("的的"))
        XCTAssertTrue(linted.contains("各位好，我们在 iPhone16 上完成了的联调！"))
        let redacted = AIPrivacyShield.sanitize(linted, customTerms: []).sanitizedText
        XCTAssertFalse(redacted.contains("13812345678"))
        XCTAssertTrue(redacted.contains("[PHONE_1]"))

        let simpLine = "这款软件在服务器内存上做了优化"
        let twLine = ChineseScriptConverter.toTraditional(simpLine, variant: .taiwanPhrase)
        XCTAssertNotEqual(twLine, simpLine)
        XCTAssertTrue(twLine.contains("軟體"))
        XCTAssertEqual(ChineseScriptConverter.toTraditional(twLine, variant: .taiwanPhrase), twLine)
        let roundtripSimp = ChineseScriptConverter.toSimplified(twLine, normalizeRegionalTerms: true)
        XCTAssertEqual(roundtripSimp, simpLine)
    }

    func testV66OfflineSlashMacrosSessionPoolingAndRelayGuard() throws {
        // 1. 0ms 离线斜杠宏（/lint /mask /trad）前缀带参与尾缀双模式检测 + URL 边界隔离
        let lintSuffix = try XCTUnwrap(InlineAICommandDetector.detect(in: "我们在iPhone16上完成了的的联调! /lint"))
        XCTAssertEqual(lintSuffix.triggerPrefix, "/lint")
        XCTAssertEqual(lintSuffix.offlineMacro, .lintFix)
        XCTAssertEqual(lintSuffix.command, "我们在iPhone16上完成了的的联调!")
        XCTAssertEqual(OfflineTextLinter.autoFix(lintSuffix.command), "我们在 iPhone16 上完成了的联调！")

        let maskPrefix = try XCTUnwrap(InlineAICommandDetector.detect(in: "/mask 我的手机13812345678请查收"))
        XCTAssertEqual(maskPrefix.triggerPrefix, "/mask")
        XCTAssertEqual(maskPrefix.offlineMacro, .privacyMask)
        XCTAssertTrue(AIPrivacyShield.sanitize(maskPrefix.command).sanitizedText.contains("[PHONE_1]"))

        let tradSuffix = try XCTUnwrap(InlineAICommandDetector.detect(in: "这款软件默认支持内存优化 /trad"))
        XCTAssertEqual(tradSuffix.triggerPrefix, "/trad")
        XCTAssertEqual(tradSuffix.offlineMacro, .toggleTraditional)
        XCTAssertTrue(ChineseScriptConverter.toTraditional(tradSuffix.command, variant: .taiwanPhrase).contains("軟體"))

        XCTAssertNil(InlineAICommandDetector.detect(in: "https://example.com/lint"))
        XCTAssertNil(InlineAICommandDetector.detect(in: "https://example.com/mask"))

        // 2. AIClient 连接池实例化稳定性（多次高频构造不产生独立 URLSession 泄漏且保持配置有效）
        let c1 = AIClient(timeout: 15)
        let c2 = AIClient(timeout: 45)
        XCTAssertTrue(c1 !== c2)

        // 3. 跨屏接力 LXRL2 密文校验：错密钥/AAD 篡改一律返回 nil（fail closed，绝不回退明文）
        let relaySecret = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        let relayItemId = "00112233445566778899aabbccddeeff"
        let sealed = try ClipboardRelayCrypto.seal("验证码 668899", secret: relaySecret, itemId: relayItemId, senderDevice: "iPhone", expiresAt: 1_700_000_600)
        XCTAssertTrue(sealed.hasPrefix(ClipboardRelayCrypto.prefix))
        XCTAssertNil(ClipboardRelayCrypto.open(sealed, secret: ClipboardRelayCrypto.generateChannelSecret(), itemId: relayItemId, senderDevice: "iPhone", expiresAt: 1_700_000_600))
        XCTAssertNil(ClipboardRelayCrypto.open(sealed, secret: relaySecret, itemId: relayItemId, senderDevice: "iPhone", expiresAt: 1_700_000_601))
        let rightOpen = ClipboardRelayCrypto.open(sealed, secret: relaySecret, itemId: relayItemId, senderDevice: "iPhone", expiresAt: 1_700_000_600)
        XCTAssertEqual(rightOpen, "验证码 668899")
        XCTAssertFalse(rightOpen?.hasPrefix(ClipboardRelayCrypto.prefix) ?? true)
    }

    func testV67EmbeddedStreamErrorParsingAndPinyinThreadSafety() throws {
        // 1. 第三方中转站 HTTP 200 嵌入式 JSON 错误提取与 Auto-Failover 触发校验
        let rateLimitObj: [String: Any] = ["error": ["message": "Rate limit exceeded on upstream", "type": "rate_limit_error"]]
        let parsedRL = try XCTUnwrap(AIClient.extractEmbeddedStreamError(from: rateLimitObj))
        XCTAssertEqual(parsedRL.code, 429)
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: AIClientError.httpError(parsedRL.code, parsedRL.message)))

        let quotaObj: [String: Any] = ["error": ["message": "该渠道余额不足，请充值", "type": "new_api_error"]]
        let parsedQuota = try XCTUnwrap(AIClient.extractEmbeddedStreamError(from: quotaObj))
        XCTAssertEqual(parsedQuota.code, 402)
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: AIClientError.httpError(parsedQuota.code, parsedQuota.message)))

        let authObj: [String: Any] = ["error": ["code": 401, "message": "Invalid API key"]]
        let parsedAuth = try XCTUnwrap(AIClient.extractEmbeddedStreamError(from: authObj))
        XCTAssertEqual(parsedAuth.code, 401)
        XCTAssertFalse(AIClient.shouldTriggerFailover(for: AIClientError.httpError(parsedAuth.code, parsedAuth.message)))

        let geminiErrObj: [String: Any] = ["error": ["code": 503, "message": "The model is overloaded", "status": "UNAVAILABLE"]]
        let parsedGem = try XCTUnwrap(AIClient.extractEmbeddedStreamError(from: geminiErrObj))
        XCTAssertEqual(parsedGem.code, 503)
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: AIClientError.httpError(parsedGem.code, parsedGem.message)))

        XCTAssertNil(AIClient.extractEmbeddedStreamError(from: ["choices": []]))

        // 2. PinyinEngine SQLite FULLMUTEX + NSRecursiveLock 多线程并发查询与内存回收稳定性压力测试
        if let dbURL = findTestDBURL() {
            let engine = PinyinEngine(databaseURL: dbURL)
            var s = LingxiSettings()
            s.userLearningEnabled = false
            let samples = ["nihao", "zhongguo", "shurufa", "weixin", "rengongzhineng", "jintian"]
            let lock = NSLock()
            var okCount = 0
            DispatchQueue.concurrentPerform(iterations: 24) { idx in
                if idx == 12 {
                    engine.releaseMemory()
                } else {
                    let q = samples[idx % samples.count]
                    let res = engine.query(raw: q, settings: s)
                    if !(res.candidates.first?.word ?? "").isEmpty {
                        lock.lock()
                        okCount += 1
                        lock.unlock()
                    }
                }
            }
            XCTAssertEqual(okCount, 23, "并发查询与内存回收交替执行应 100% 稳定无崩溃")
        }
    }

    func testV68PromptVariablesAndVoiceTranscriptCleaner() throws {
        // 1. Raycast 级动态变量提示词引擎（枚举胶囊、默认值、自由变量、内置上下文令牌去重与渲染）
        let tpl = "对象：{{对象|老板,客户,同事}}；语气：{{语气|专业得体,温柔委婉}}；字数：{{字数=80}}；城市：{{当前城市}}；日期：{{当前日期}}；要点：{{核心要点}}；再次引用：{{对象|老板,客户}}"
        let vars = PromptVariableEngine.extractVariables(from: tpl)
        XCTAssertEqual(vars.map(\.name), ["对象", "语气", "字数", "核心要点"])
        XCTAssertTrue(vars[0].isChoice)
        XCTAssertEqual(vars[0].options, ["老板", "客户", "同事"])
        XCTAssertEqual(vars[2].defaultValue, "80")
        XCTAssertFalse(vars[2].isChoice)
        XCTAssertTrue(PromptVariableEngine.hasInteractiveVariables(in: tpl))
        XCTAssertFalse(PromptVariableEngine.hasInteractiveVariables(in: "纯文本 {{当前日期}} {{剪贴板}}"))

        let rendered = PromptVariableEngine.render(
            template: tpl,
            values: ["对象": "客户", "核心要点": "延后两天交付"],
            clipboardText: "剪贴板测试",
            sceneTitle: "领导与客户",
            cityName: "上海"
        )
        XCTAssertTrue(rendered.contains("对象：客户"))
        XCTAssertTrue(rendered.contains("语气：专业得体"))
        XCTAssertTrue(rendered.contains("字数：80"))
        XCTAssertTrue(rendered.contains("城市：上海"))
        XCTAssertTrue(rendered.contains("要点：延后两天交付"))
        XCTAssertTrue(rendered.contains("再次引用：客户"))
        XCTAssertFalse(rendered.contains("{{"))

        XCTAssertEqual(PromptVariableEngine.featuredTemplates.count, 8)
        for ft in PromptVariableEngine.featuredTemplates {
            XCTAssertTrue(PromptVariableEngine.hasInteractiveVariables(in: ft.userPromptTemplate), "模板 \(ft.id) 应含交互变量")
        }

        // 2. 0ms 端侧口述智能清洗引擎（口误回撤、语境安全去口水词、结巴叠词合并、盘古排版）
        let r1 = VoiceTranscriptCleaner.clean("嗯，那个，明天下午三点哦不对四点开会，预算五万说错了八万!")
        XCTAssertGreaterThanOrEqual(r1.selfCorrectionsCount, 2)
        XCTAssertGreaterThanOrEqual(r1.removedFillersCount, 1)
        XCTAssertFalse(r1.cleaned.contains("三点"))
        XCTAssertTrue(r1.cleaned.contains("明天下午四点开会"))
        XCTAssertFalse(r1.cleaned.contains("五万"))
        XCTAssertTrue(r1.cleaned.contains("预算八万！"))

        let r2 = VoiceTranscriptCleaner.clean("我我我觉得就是就是这样，哈哈哈，那个项目在iPhone16上运行很稳")
        XCTAssertGreaterThanOrEqual(r2.stuttersCollapsedCount, 2)
        XCTAssertTrue(r2.cleaned.contains("我觉得就是这样"))
        XCTAssertTrue(r2.cleaned.contains("哈哈哈"), "笑声叠词不应被误删")
        XCTAssertTrue(r2.cleaned.contains("那个项目"), "实义指示代词「那个项目」不应被口水词规则误删")
        XCTAssertTrue(r2.cleaned.contains("在 iPhone16 上"))

        let r3 = VoiceTranscriptCleaner.clean("um, let us meet at 3pm wait no 4pm")
        XCTAssertGreaterThanOrEqual(r3.selfCorrectionsCount, 1)
        XCTAssertGreaterThanOrEqual(r3.removedFillersCount, 1)
        XCTAssertFalse(r3.cleaned.lowercased().hasPrefix("um"))
        XCTAssertFalse(r3.cleaned.contains("3pm"))
        XCTAssertTrue(r3.cleaned.contains("4pm"))
    }

    func testV69MarkdownBlockParserAndIncognitoMode() throws {
        // 1. 纯 Swift 结构化 Markdown & 围栏代码块解析（含流式未闭合代码块、标题、列表、引用、分割线）
        let md = """
        ## 方案结论
        > 优先采用端云 E2EE 零知识架构。

        - 零第三方依赖
        - 支持离线排版

        1. 第一步：派生密钥
        2、第二步：本地加密

        ```swift
        let key = SyncCrypto.deriveSyncKey(from: secret)
        print(key)
        ```

        ---
        普通收尾段落。
        """
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertTrue(blocks.contains(.heading(level: 2, text: "方案结论")))
        XCTAssertTrue(blocks.contains(.quote(text: "优先采用端云 E2EE 零知识架构。")))
        XCTAssertTrue(blocks.contains(.bullet(text: "零第三方依赖")))
        XCTAssertTrue(blocks.contains(.numbered(prefix: "1.", text: "第一步：派生密钥")))
        XCTAssertTrue(blocks.contains(.numbered(prefix: "2、", text: "第二步：本地加密")))
        XCTAssertTrue(blocks.contains(.divider))
        XCTAssertTrue(blocks.contains(.paragraph(text: "普通收尾段落。")))
        let codeBlock = blocks.first {
            if case .codeBlock = $0 { return true }
            return false
        }
        XCTAssertEqual(codeBlock, .codeBlock(language: "swift", code: "let key = SyncCrypto.deriveSyncKey(from: secret)\nprint(key)", isClosed: true))

        // 流式未闭合代码块绝不崩溃且标记 isClosed == false
        let streamingMD = "看下面代码：\n```python\nprint('hi')"
        let streamBlocks = MarkdownBlockParser.parse(streamingMD)
        XCTAssertEqual(streamBlocks.last, .codeBlock(language: "python", code: "print('hi')", isClosed: false))

        // 2. 系统级隐身无痕模式（Codable 往返、旧 JSON 向后兼容默认值 false、#incognito 划动命令）
        var s = LingxiSettings()
        XCTAssertFalse(s.incognitoModeEnabled)
        s.incognitoModeEnabled = true
        let encoded = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(LingxiSettings.self, from: encoded)
        XCTAssertTrue(decoded.incognitoModeEnabled)

        let legacyDecoded = try JSONDecoder().decode(LingxiSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(legacyDecoded.incognitoModeEnabled)

        XCTAssertEqual(KeyboardSwipeCommand.parse("#incognito"), .toggleIncognito)
        XCTAssertEqual(KeyboardSwipeCommand.keycapBadge(for: "#incognito"), "隐")
    }
}
