import CryptoKit
import UIKit
import XCTest

final class FlagshipFeaturePart2Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
    }

    func testV61AnthropicProtocolFailoverRAGAndBrainBundle() throws {
        // 1. Anthropic Claude 原生协议：模型解析、Messages 连续同角色合并、Extended Thinking 与温度互斥、Token 解析、视觉支持
        let anthropicModelsJSON = Data("""
        {
          "data": [
            {"id": "claude-sonnet-4-20250514", "display_name": "Claude Sonnet 4"},
            {"id": "claude-3-5-haiku-20241022", "display_name": "Claude 3.5 Haiku"}
          ]
        }
        """.utf8)
        let parsedClaudeModels = AIClient.parseAnthropicModelsPayload(anthropicModelsJSON)
        XCTAssertEqual(parsedClaudeModels.count, 2)
        XCTAssertEqual(parsedClaudeModels.first?.provider, .anthropic)
        XCTAssertEqual(parsedClaudeModels.first?.id, "claude-sonnet-4-20250514")
        XCTAssertTrue(ScreenshotOCRService.modelLikelySupportsVision(modelID: "claude-sonnet-4-20250514", provider: .anthropic))

        var claudeCfg = AIConfig()
        claudeCfg.provider = .anthropic
        claudeCfg.anthropicAPIKey = "sk-ant-secret-key-9999"
        claudeCfg.setActiveModel("claude-sonnet-4-20250514")
        claudeCfg.maxOutputTokens = 1024
        claudeCfg.temperature = 0.7

        let thinkingPayload = AIClient.buildAnthropicMessagesPayload(
            prompt: "",
            turns: [
                AIChatTurn(role: "user", content: "第一句背景"),
                AIChatTurn(role: "user", content: "补充细节"),
                AIChatTurn(role: "assistant", content: "收到"),
                AIChatTurn(role: "user", content: "请润色"),
            ],
            systemInstruction: "系统规则",
            model: "claude-sonnet-4-20250514",
            thinkingMode: .medium,
            includeThinking: true,
            config: claudeCfg
        )
        let mergedMsgs = try XCTUnwrap(thinkingPayload["messages"] as? [[String: Any]])
        XCTAssertEqual(mergedMsgs.count, 3, "连续同角色 user 消息必须自动合并，遵守 Anthropic 交替角色协议")
        XCTAssertTrue((mergedMsgs.first?["content"] as? String)?.contains("第一句背景\n\n补充细节") == true)
        let thinkingObj = try XCTUnwrap(thinkingPayload["thinking"] as? [String: Any])
        XCTAssertEqual(thinkingObj["type"] as? String, "enabled")
        XCTAssertEqual(thinkingObj["budget_tokens"] as? Int, 4096)
        XCTAssertGreaterThan((thinkingPayload["max_tokens"] as? Int) ?? 0, 4096, "启用 Extended Thinking 时 max_tokens 必须大于 budget_tokens")
        XCTAssertNil(thinkingPayload["temperature"], "Anthropic Extended Thinking 与自定义 temperature 互斥")

        let plainClaudePayload = AIClient.buildAnthropicMessagesPayload(
            prompt: "你好",
            systemInstruction: "系统规则",
            model: "claude-sonnet-4-20250514",
            thinkingMode: .off,
            includeThinking: false,
            config: claudeCfg
        )
        XCTAssertNil(plainClaudePayload["thinking"])
        XCTAssertNotNil(plainClaudePayload["temperature"])

        let startUsage = AIClient.parseAnthropicUsage(from: ["message": ["usage": ["input_tokens": 320, "output_tokens": 12]]])
        XCTAssertEqual(startUsage, AITokenUsage(promptTokens: 320, completionTokens: 12, reasoningTokens: nil))
        let deltaUsage = AIClient.parseAnthropicUsage(from: ["usage": ["output_tokens": 180]])
        XCTAssertEqual(deltaUsage, AITokenUsage(promptTokens: nil, completionTokens: 180, reasoningTokens: nil))

        // 2. 自动容灾切换判定与备用渠道解析
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: AIClientError.httpError(429, "rate limit")))
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: AIClientError.httpError(503, "overloaded")))
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: AIClientError.httpError(402, "insufficient balance")))
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: URLError(.timedOut)))
        XCTAssertFalse(AIClient.shouldTriggerFailover(for: AIClientError.httpError(400, "bad request")))
        XCTAssertFalse(AIClient.shouldTriggerFailover(for: AIClientError.httpError(401, "unauthorized")))
        XCTAssertFalse(AIClient.shouldTriggerFailover(for: CancellationError()))

        claudeCfg.saveCurrentAsProfile(name: "Claude 主力", createNew: true)
        var backupCfg = claudeCfg
        backupCfg.provider = .gemini
        backupCfg.geminiAPIKey = "AIza-backup-key-8888"
        backupCfg.geminiModel = "gemini-2.5-flash"
        backupCfg.saveCurrentAsProfile(name: "Gemini 备用", createNew: true)
        let geminiProfileID = try XCTUnwrap(backupCfg.profiles.first(where: { $0.name == "Gemini 备用" })?.id)
        let claudeProfile = try XCTUnwrap(backupCfg.profiles.first(where: { $0.name == "Claude 主力" }))
        backupCfg.activateProfile(claudeProfile)
        backupCfg.failoverProfileID = geminiProfileID
        let resolvedBackup = try XCTUnwrap(backupCfg.resolvedFailoverConfig())
        XCTAssertEqual(resolvedBackup.profileName, "Gemini 备用")
        XCTAssertEqual(resolvedBackup.config.provider, .gemini)
        XCTAssertEqual(resolvedBackup.config.activeAPIKey, "AIza-backup-key-8888")

        // 3. 端侧 RAG-Lite Top-K 知识检索 + Markdown 智能切片导入
        let cards: [PersonalContextCard] = [
            PersonalContextCard(title: "美食推荐", content: "喜欢粤菜和火锅", sceneTag: "生活", boundScene: nil, isEnabled: true),
            PersonalContextCard(title: "发版验收清单", content: "Swift iOS 打包前检查 XcodeGen 与签名证书", sceneTag: "研发", boundScene: nil, isEnabled: true),
            PersonalContextCard(title: "老板汇报模板", content: "先给结论再拆风险与排期", sceneTag: "职场", boundScene: .bossClient, isEnabled: true),
            PersonalContextCard(title: "旅游攻略", content: "京都岚山秋日红叶路线", sceneTag: "旅行", boundScene: nil, isEnabled: true),
            PersonalContextCard(title: "健身计划", content: "每周三次核心力量训练", sceneTag: "运动", boundScene: nil, isEnabled: true),
        ]
        let ranked = PersonalContextCard.selectRelevantCards(
            from: cards,
            query: "帮我检查 Swift 打包和 XcodeGen 签名",
            scene: .bossClient,
            limit: 2
        )
        XCTAssertEqual(ranked.count, 2)
        let rankedTitles = Set(ranked.map(\.card.title))
        XCTAssertTrue(rankedTitles.contains("老板汇报模板"), "精确匹配当前场景的知识卡应优先召回")
        XCTAssertTrue(rankedTitles.contains("发版验收清单"), "关键词高度命中的研发知识卡应进入 Top-2")
        XCTAssertFalse(rankedTitles.contains("旅游攻略"))

        let ragSystem = AIClient.mergeSystem(base: "助手", userPrompt: "帮我检查 Swift XcodeGen 签名", config: {
            var c = claudeCfg
            c.activeScenePersona = .bossClient
            c.contextCards = cards
            return c
        }())
        XCTAssertTrue(ragSystem.contains("[发版验收清单]"))
        XCTAssertTrue(ragSystem.contains("[老板汇报模板]"))

        let sampleMarkdown = """
        # 产品定位
        灵犀输入法是一款原生 iOS 高效输入法与 AI 写作助手。

        # 安全原则
        所有 API Key 均仅保存在用户设备本机，导出配置包绝不包含任何密钥。
        """
        let chunks = PersonalContextCard.chunkDocument(title: "灵犀手册", text: sampleMarkdown, sceneTag: "产品文档")
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].title, "产品定位")
        XCTAssertEqual(chunks[1].title, "安全原则")

        // 4. 无密钥 AI 智脑配置包导出与增量合入（严防 API Key 泄漏）
        backupCfg.customPersonaPrompt = "保持克制简洁"
        backupCfg.styleDNA.personalCatchphrases = ["收到啦～"]
        backupCfg.privacyCustomTerms = ["机密代号X"]
        backupCfg.contextCards = chunks
        backupCfg.customPrompts = [CustomAIPromptTemplate(title: "周报提炼", instruction: "提炼核心成果", isPinned: true)]

        let bundleData = try XCTUnwrap(backupCfg.exportBrainBundleJSON())
        let bundleText = String(data: bundleData, encoding: .utf8) ?? ""
        XCTAssertFalse(bundleText.contains("sk-ant-secret-key-9999"), "无密钥智脑包绝不可泄露 Claude API Key")
        XCTAssertFalse(bundleText.contains("AIza-backup-key-8888"), "无密钥智脑包绝不可泄露 Gemini API Key")
        XCTAssertTrue(bundleText.contains("LINGXI-AI-BRAIN-BUNDLE"))

        var targetCfg = AIConfig()
        targetCfg.geminiAPIKey = "LOCAL-OWN-KEY-DO-NOT-TOUCH"
        targetCfg.customPrompts = []
        targetCfg.contextCards = []
        targetCfg.aiPipelines = []
        let importStats = try XCTUnwrap(targetCfg.importBrainBundleJSON(bundleData))
        XCTAssertEqual(importStats.prompts, 1)
        XCTAssertEqual(importStats.cards, 2)
        XCTAssertEqual(targetCfg.geminiAPIKey, "LOCAL-OWN-KEY-DO-NOT-TOUCH", "导入智脑包绝不可覆盖本地已有 API Key")
        XCTAssertTrue(targetCfg.privacyCustomTerms.contains("机密代号X"))
        XCTAssertEqual(targetCfg.customPersonaPrompt, "保持克制简洁")
    }

    func testV62PerformanceFailoverBackupBudgetAndVModeTools() throws {
        // 1. 侧载桥接口令必须保留已绑定的容灾备用渠道（且清空其 fetchedModels 保持口令精简）
        let prevAI = AIConfig.load()
        defer { _ = prevAI.save() }

        var src = AIConfig()
        src.provider = .anthropic
        src.anthropicAPIKey = "sk-ant-main-111"
        src.anthropicModel = "claude-sonnet-4-20250514"
        src.saveCurrentAsProfile(name: "主 Claude", createNew: true)

        let backupProf = AIProviderProfile(
            name: "备用 Gemini",
            provider: .gemini,
            baseURL: AIConfig.defaultGeminiBaseURL,
            apiKey: "AIza-failover-222",
            model: "gemini-2.5-flash",
            fetchedModels: [AIModelInfo(id: "gemini-2.5-flash", displayName: "Flash", supportsThinking: true, contextLength: 1_000_000, provider: .gemini)]
        )
        src.profiles.append(backupProf)
        src.failoverProfileID = backupProf.id
        _ = src.save()

        let token = try XCTUnwrap(SideloadConfigBridge.exportLocalConfigHandoffTokenFromMainApp())
        // 清空本地档案再导入，模拟隔离沙盒键盘端首次接收口令
        var wiped = AIConfig()
        wiped.profiles = []
        wiped.failoverProfileID = nil
        _ = wiped.save()

        XCTAssertTrue(SideloadConfigBridge.importPairingToken(token))
        let imported = AIConfig.load()
        let failover = try XCTUnwrap(imported.resolvedFailoverConfig(), "侧载桥接导入后必须完整保留容灾备用渠道")
        XCTAssertEqual(failover.profileName, "备用 Gemini")
        XCTAssertEqual(failover.config.provider, .gemini)
        XCTAssertEqual(failover.config.activeAPIKey, "AIza-failover-222")
        XCTAssertTrue(imported.profiles.first(where: { $0.id == backupProf.id })?.fetchedModels.isEmpty == true, "桥接口令内的备用档案应剔除冗余模型缓存")

        // 2. 加密备份白名单包含全部 v5/v6 核心 AI 资产文件 + 排除本地保险箱
        let backupSet = Set(LingxiBackup.jsonFileNames)
        XCTAssertTrue(backupSet.contains("lingxi_style_dna.json"))
        XCTAssertTrue(backupSet.contains("lingxi_ai_workbench_threads.json"))
        XCTAssertTrue(backupSet.contains("lingxi_ai_recent_history.json"))
        XCTAssertTrue(backupSet.contains("lingxi_ai_usage_ledger.json"))
        XCTAssertTrue(backupSet.contains("lingxi_touch_calibration.json"))
        XCTAssertFalse(backupSet.contains("lingxi_local_secure_vault.json"), "设备级 Keychain 加密保险箱不应裸字节跨设备拷贝")

        // 3. AI 成本精准分层（Claude Haiku vs Sonnet vs Opus）与自然月预算统计
        let haikuRate = AICostEstimator.pricing(forModel: "claude-3-5-haiku-20241022", provider: "anthropic")
        let sonnetRate = AICostEstimator.pricing(forModel: "claude-sonnet-4-20250514", provider: "anthropic")
        let opusRate = AICostEstimator.pricing(forModel: "claude-opus-4-20250514", provider: "anthropic")
        XCTAssertLessThan(haikuRate.inputPerMillionUSD, sonnetRate.inputPerMillionUSD)
        XCTAssertLessThan(sonnetRate.inputPerMillionUSD, opusRate.inputPerMillionUSD)

        let fixedNow = Date(timeIntervalSince1970: 1_795_700_000) // 2026-11-26
        let lastMonth = Date(timeIntervalSince1970: 1_795_700_000 - 40 * 86400)
        let eThisMonth = AIUsageLedgerEntry(
            timestamp: Int(fixedNow.timeIntervalSince1970),
            provider: "anthropic", model: "claude-sonnet-4-20250514", feature: "kb_three_variants",
            thinkingMode: "off", ttftMs: 400, totalMs: 1200, inputChars: 100, outputChars: 100, thoughtChars: 0,
            promptTokens: 1_000_000, completionTokens: 0
        )
        let eLastMonth = AIUsageLedgerEntry(
            timestamp: Int(lastMonth.timeIntervalSince1970),
            provider: "anthropic", model: "claude-opus-4-20250514", feature: "workbench_chat",
            thinkingMode: "off", ttftMs: 400, totalMs: 1200, inputChars: 100, outputChars: 100, thoughtChars: 0,
            promptTokens: 1_000_000, completionTokens: 0
        )
        XCTAssertEqual(AICostEstimator.currentMonthEstimatedUSD(for: [eThisMonth, eLastMonth], now: fixedNow), 3.0, accuracy: 0.01)

        // 4. 零延迟离线 v 模式工具 v2：相对日期 / 单位换算 / 时间戳与 UUID
        let refCal = Calendar(identifier: .gregorian)
        let refDate = try XCTUnwrap(refCal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 9, minute: 30)))
        let plus3 = VModeToolEngine.candidates(forBody: "+3d", now: refDate)
        XCTAssertTrue(plus3.contains("2026-11-30"), "v+3d 应准确推算 3 天后的日期")
        XCTAssertTrue(plus3.first?.contains("2026年11月30日") == true)

        let minus7 = VModeToolEngine.candidates(forBody: "-7d", now: refDate)
        XCTAssertTrue(minus7.contains("2026-11-20"))

        let tomorrow = VModeToolEngine.candidates(forBody: "mingtian", now: refDate)
        XCTAssertTrue(tomorrow.contains("2026-11-28"))

        let cmConv = VModeToolEngine.candidates(forBody: "180cm", now: refDate)
        XCTAssertTrue(cmConv.contains("1.8 米"))
        XCTAssertTrue(cmConv.contains("5'11\""))

        let kgConv = VModeToolEngine.candidates(forBody: "65kg", now: refDate)
        XCTAssertTrue(kgConv.contains("130 斤"))

        let tempC = VModeToolEngine.candidates(forBody: "38c", now: refDate)
        XCTAssertTrue(tempC.contains("100.4 °F"))
        let tempNeg = VModeToolEngine.candidates(forBody: "-40c", now: refDate)
        XCTAssertTrue(tempNeg.contains("-40 °F"))

        let gbConv = VModeToolEngine.candidates(forBody: "1.5gb", now: refDate)
        XCTAssertTrue(gbConv.contains("1536 MB"))

        let tsOut = VModeToolEngine.candidates(forBody: "ts", now: refDate)
        XCTAssertEqual(tsOut.first, "\(Int(refDate.timeIntervalSince1970))")
        let uuidOut = VModeToolEngine.candidates(forBody: "uuid", now: refDate)
        XCTAssertEqual(uuidOut.count, 2)
        XCTAssertNotNil(UUID(uuidString: uuidOut[0]))

        XCTAssertTrue(SmartCandidateHelper.isVToolQuery("v+3d", scheme: .quanpin))
        XCTAssertTrue(SmartCandidateHelper.isVToolQuery("v180cm", scheme: .quanpin))
        XCTAssertTrue(SmartCandidateHelper.isVToolQuery("V180cm", scheme: .xiaohe))
        XCTAssertFalse(SmartCandidateHelper.isVToolQuery("v180cm", scheme: .xiaohe), "双拼下小写 v 为声母，严禁抢占为工具模式")

        // 5. InlineAICommandDetector 纯内存检测：无磁盘 I/O，显式支持自定义前缀
        XCTAssertNil(InlineAICommandDetector.detect(in: "你好", customPrefix: "@ai"))
        let customHit = try XCTUnwrap(InlineAICommandDetector.detect(in: "测试前缀 #ai 帮我润色这句话", customPrefix: "#ai"))
        XCTAssertEqual(customHit.command, "帮我润色这句话")
        XCTAssertEqual(customHit.triggerPrefix, "#ai")
    }

    func testV63SwipeCommandsSlashMacrosOfflineLinter() throws {
        // 1. 仓输入法级按键划动命令引擎：解析、大小写容错、普通符号直通、键帽微型角标与预设
        XCTAssertEqual(KeyboardSwipeCommand.parse("#firstChar"), .firstChar)
        XCTAssertEqual(KeyboardSwipeCommand.parse("#LASTCHAR"), .lastChar)
        XCTAssertEqual(KeyboardSwipeCommand.parse("#ai3v"), .aiThreeVariants)
        XCTAssertNil(KeyboardSwipeCommand.parse("@"))
        XCTAssertNil(KeyboardSwipeCommand.parse("()"))
        XCTAssertEqual(KeyboardSwipeCommand.keycapBadge(for: "#paste"), "贴")
        XCTAssertEqual(KeyboardSwipeCommand.keycapBadge(for: "#firstChar"), "首")
        XCTAssertEqual(KeyboardSwipeCommand.keycapBadge(for: "@"), "@")
        for cmd in KeyboardSwipeCommand.allCases {
            XCTAssertLessThanOrEqual(cmd.keycapBadge.count, 2, "键帽角标不得超过 2 字符：\(cmd.rawValue)")
            XCTAssertEqual(KeyboardSwipeCommand.parse(cmd.rawValue), cmd)
        }
        XCTAssertEqual(KeyboardSwipeCommand.hamsterEfficiencyUpPreset["j"], "#firstChar")
        XCTAssertEqual(KeyboardSwipeCommand.hamsterEfficiencyDownPreset["v"], "#paste")

        // 2. 全栈斜杠 AI 宏指令引擎：前缀带参、尾缀作用于前文、/3v、自定义技能与流水线、URL 防误触
        let enPrefix = try XCTUnwrap(InlineAICommandDetector.detect(in: "/en 明天下午三点开会", customPrefix: "@ai"))
        XCTAssertEqual(enPrefix.command, "明天下午三点开会")
        XCTAssertEqual(enPrefix.triggerPrefix, "/en")
        XCTAssertEqual(enPrefix.actionTitle, "⚡ 译为英文")
        XCTAssertNotNil(enPrefix.systemInstruction)

        let fixSuffix = try XCTUnwrap(InlineAICommandDetector.detect(in: "这个方案我明天发给你看看 /fix", customPrefix: "@ai"))
        XCTAssertEqual(fixSuffix.command, "这个方案我明天发给你看看")
        XCTAssertEqual(fixSuffix.triggerPrefix, "/fix")
        XCTAssertEqual(fixSuffix.fullMatchCount, "这个方案我明天发给你看看 /fix".count)

        let threeV = try XCTUnwrap(InlineAICommandDetector.detect(in: "周末临时加班能不能调休 /3v", customPrefix: "@ai"))
        XCTAssertTrue(threeV.isThreeVariants)
        XCTAssertEqual(threeV.command, "周末临时加班能不能调休")

        // URL 路径里的 /en 或 /fix 绝不可误触发斜杠宏
        XCTAssertNil(InlineAICommandDetector.detect(in: "请访问 https://example.com/en", customPrefix: "@ai"))
        XCTAssertNil(InlineAICommandDetector.detect(in: "路径 docs/guide/fix", customPrefix: "@ai"))

        // 动态匹配用户自定义技能与多步链式流水线
        let customTpl = CustomAIPromptTemplate(title: "周报", instruction: "整理为要点式周报", isPinned: true, useDeepModel: true)
        let customMacro = try XCTUnwrap(InlineAICommandDetector.detect(
            in: "/周报 完成了登录模块和支付联调",
            customPrefix: "@ai",
            customPrompts: [customTpl]
        ))
        XCTAssertEqual(customMacro.command, "完成了登录模块和支付联调")
        XCTAssertEqual(customMacro.actionTitle, "⚡ 技能：周报")
        XCTAssertTrue(customMacro.preferDeep)

        let pipe = AIPromptPipeline(
            title: "精修发群",
            summary: "脱敏再润色",
            steps: [
                AIPromptPipelineStep(name: "提炼", instruction: "提炼重点"),
                AIPromptPipelineStep(name: "润色", instruction: "改为自然口语"),
            ]
        )
        let pipeMacro = try XCTUnwrap(InlineAICommandDetector.detect(
            in: "今天联调遇到个小问题已经修好了 /精修发群",
            customPrefix: "@ai",
            pipelines: [pipe]
        ))
        XCTAssertEqual(pipeMacro.actionTitle, "⚡ 流水线：精修发群")
        XCTAssertEqual(pipeMacro.command, "今天联调遇到个小问题已经修好了")

        // 3. 100% 离线中文文案与 AI 腔实时质检仪
        let cleanReport = OfflineTextLinter.analyze("今天下午 3 点我们一起开会同步进度，辛苦啦。")
        XCTAssertEqual(cleanReport.score, 100)
        XCTAssertTrue(cleanReport.findings.isEmpty)
        XCTAssertFalse(cleanReport.hasAutoFixChanges)

        let dirtyText = "各位好,我们在iPhone16上完成了的的闭环赋能!联系方式13812345678"
        let dirtyReport = OfflineTextLinter.analyze(dirtyText, bannedCliches: ["赋能", "闭环"], privacyCustomTerms: [])
        XCTAssertLessThan(dirtyReport.score, 75)
        XCTAssertTrue(dirtyReport.findings.contains(where: { $0.category == .privacy }))
        XCTAssertTrue(dirtyReport.findings.contains(where: { $0.category == .typoDuplicate }))
        XCTAssertTrue(dirtyReport.findings.contains(where: { $0.category == .aiCliche }))
        XCTAssertTrue(dirtyReport.findings.contains(where: { $0.category == .typography }))
        XCTAssertEqual(dirtyReport.privacyHitCount, 1)
        XCTAssertFalse(dirtyReport.privacyRedactedText.contains("13812345678"))
        XCTAssertTrue(dirtyReport.hasAutoFixChanges)
        XCTAssertFalse(dirtyReport.autoFixedText.contains("的的"))
        XCTAssertTrue(dirtyReport.autoFixedText.contains("各位好，我们在 iPhone16 上完成了的闭环赋能！"))
    }
}
