import CryptoKit
import UIKit
import XCTest

final class V5FeaturePart1Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
    }

    func testAIAutoInsightAndSmartContextDetector() throws {
        // 1. 旧版 AIConfig JSON 向后兼容解码（无 customPrompts 字段时自动补齐默认模板并保留原 API Key）
        let legacyAIJSON = Data("{\"provider\":\"gemini\",\"geminiAPIKey\":\"AIza_test_key\",\"temperature\":0.6}".utf8)
        let decodedAI = try JSONDecoder().decode(AIConfig.self, from: legacyAIJSON)
        XCTAssertEqual(decodedAI.geminiAPIKey, "AIza_test_key")
        XCTAssertEqual(decodedAI.temperature, 0.6, accuracy: 0.001)
        XCTAssertFalse(decodedAI.customPrompts.isEmpty)
        XCTAssertTrue(decodedAI.smartContextRecommendEnabled)

        // 2. 端侧自动诊断报告：结合混淆矩阵与领域生成专属人设、定制提示词、短语与模糊音建议
        var profile = UserTypingHabitProfile()
        profile.totalChars = 2600
        profile.totalWords = 900
        profile.avgCPM = 68
        profile.backspaceRate = 0.19
        profile.confusionMatrix = ["zh_z": 6, "en_eng": 4]
        profile.domainAffinity = LexiconDomainAffinity(primaryDomain: "科技开发", preferredTone: "简洁高效")
        let stats = TypingStatsStore.Summary(
            totalChars: 2600,
            totalActiveSeconds: 2200,
            averageCharsPerMinute: 68,
            streakDays: 7,
            todayChars: 320,
            dayCount: 10
        )
        var settings = LingxiSettings()
        let localReport = AIAutoInsightService.generateLocalReport(profile: profile, stats: stats, settings: settings)
        XCTAssertFalse(localReport.personaTitle.isEmpty)
        XCTAssertFalse(localReport.recommendedPersonaPrompt.isEmpty)
        XCTAssertGreaterThanOrEqual(localReport.suggestedPrompts.count, 4)
        XCTAssertGreaterThanOrEqual(localReport.suggestedPhrases.count, 3)
        XCTAssertEqual(Set(localReport.suggestedFuzzyKeys), Set(["zh_z", "en_eng"]))

        let appliedFuzzy = AIAutoInsightService.applyFuzzyKeys(localReport.suggestedFuzzyKeys, to: &settings)
        XCTAssertEqual(appliedFuzzy, 2)
        XCTAssertTrue(settings.fuzzy.zhZ)
        XCTAssertTrue(settings.fuzzy.enEng)

        // 3. 大模型 Markdown JSON 响应健壮解析
        let mockLLM = """
        ```json
        {
          "personaTitle": "极客效率建筑师",
          "styleSummary": "节奏极快且表达直接。",
          "efficiencyDiagnosis": "平翘舌与前后鼻音偶有误拼。",
          "recommendedPersonaPrompt": "保持极简专业的工程师口吻。",
          "suggestedPrompts": [
            {"title": "代码评审", "icon": "sparkles", "category": "职场商务", "instruction": "整理成温和专业的代码评审意见"}
          ],
          "suggestedPhrases": [
            {"title": "已修复", "content": "已修复并验证通过，请查收", "category": "AI推荐"}
          ],
          "actionableTips": ["开启模糊音 zh/z 提速"]
        }
        ```
        """
        let parsed = AIAutoInsightService.parseLLMResponse(mockLLM, fallback: localReport, sourceLabel: "AI 深度分析 · gemini-3.8-flash")
        XCTAssertTrue(parsed.isFromLLM)
        XCTAssertEqual(parsed.personaTitle, "极客效率建筑师")
        XCTAssertEqual(parsed.suggestedPrompts.first?.title, "代码评审")
        XCTAssertEqual(parsed.suggestedPhrases.first?.title, "已修复")

        // 4. 键盘内零延迟语境感知器
        let enRec = SmartContextPromptDetector.analyze(text: "Could you please share the updated API spec before Friday?", isClipboard: false, customPrompts: CustomAIPromptTemplate.defaultTemplates)
        XCTAssertEqual(enRec.recommendedPresets.first, .translateZh)

        let bizRec = SmartContextPromptDetector.analyze(text: "下午项目评审的排期和汇报方案麻烦同步一下", isClipboard: false, customPrompts: CustomAIPromptTemplate.defaultTemplates)
        XCTAssertTrue(bizRec.recommendedCustomIDs.contains("preset_work_report"))

        let askRec = SmartContextPromptDetector.analyze(text: "今晚有空一起吃饭吗？", isClipboard: true, customPrompts: CustomAIPromptTemplate.defaultTemplates)
        XCTAssertEqual(askRec.recommendedPresets.first, .replyClipboard)
    }

    func testV5AIThinkingModelDiscoveryAndStyleDNA() throws {
        // 1. 跨分片 <think> 状态机：绝不向正文泄漏思考草稿
        var splitter = ThinkTagStreamSplitter()
        let parts = ["<thi", "nk>先分析语气与", "重点</th", "ink>收到啦，下午三点同步给你～"]
        var thoughts = ""
        var answers = ""
        for p in parts {
            for ev in splitter.push(p) {
                switch ev {
                case .thought(let t): thoughts += t
                case .answer(let a): answers += a
                }
            }
        }
        for ev in splitter.finish() {
            switch ev {
            case .thought(let t): thoughts += t
            case .answer(let a): answers += a
            }
        }
        XCTAssertEqual(thoughts, "先分析语气与重点")
        XCTAssertEqual(answers, "收到啦，下午三点同步给你～")

        // 2. 远端模型列表动态解析 (Gemini / OpenAI / Ollama)
        let geminiPayload = Data("""
        {
          "models": [
            {"name": "models/gemini-3.8-flash", "displayName": "Gemini 3.8 Flash", "inputTokenLimit": 1048576, "supportedGenerationMethods": ["generateContent"]},
            {"name": "models/text-embedding-004", "displayName": "Embedding", "supportedGenerationMethods": ["embedContent"]}
          ]
        }
        """.utf8)
        let gModels = AIClient.parseGeminiModelsPayload(geminiPayload)
        XCTAssertEqual(gModels.count, 1)
        XCTAssertEqual(gModels.first?.id, "gemini-3.8-flash")
        XCTAssertEqual(gModels.first?.supportsThinking, true)

        let openAIPayload = Data("""
        {"data": [{"id": "deepseek-reasoner", "context_length": 65536}, {"id": "whisper-1"}]}
        """.utf8)
        let oModels = AIClient.parseOpenAIModelsPayload(openAIPayload)
        XCTAssertEqual(oModels.count, 1)
        XCTAssertEqual(oModels.first?.id, "deepseek-reasoner")
        XCTAssertEqual(oModels.first?.supportsThinking, true)

        let ollamaPayload = Data("{\"models\": [{\"name\": \"qwen3:8b\"}]}".utf8)
        let olModels = AIClient.parseOllamaTagsPayload(ollamaPayload)
        XCTAssertEqual(olModels.first?.id, "qwen3:8b")
        XCTAssertEqual(olModels.first?.supportsThinking, true)

        // 3. 跨协议思考模式参数构造
        let g38High = AIClient.geminiThinkingPayload(model: "gemini-3.8-flash", mode: .high, budget: 2048)
        XCTAssertEqual(g38High["thinking_level"] as? String, "high")
        let g25Custom = AIClient.geminiThinkingPayload(model: "gemini-2.5-pro", mode: .customBudget, budget: 4096)
        XCTAssertEqual(g25Custom["thinking_budget"] as? Int, 4096)
        let qwenOff = AIClient.openAIThinkingExtraBody(model: "qwen3-235b", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", mode: .off, budget: 1024)
        XCTAssertEqual(qwenOff["enable_thinking"] as? Bool, false)
        let o3Med = AIClient.openAIThinkingExtraBody(model: "o3-mini", baseURL: "https://api.openai.com/v1", mode: .medium, budget: 1024)
        XCTAssertEqual(o3Med["reasoning_effort"] as? String, "medium")

        // 4. 多渠道档案保存与秒切 + 文风 DNA Diff 自学习 + 博弈军师解析
        var aiCfg = AIConfig()
        aiCfg.provider = .openAICompatible
        aiCfg.openAIBaseURL = "https://api.deepseek.com/v1"
        aiCfg.openAIModel = "deepseek-chat"
        aiCfg.deepModel = "deepseek-reasoner"
        aiCfg.saveCurrentAsProfile(name: "DeepSeek 通道")
        XCTAssertEqual(aiCfg.profiles.count, 1)
        XCTAssertEqual(aiCfg.resolvedModel(preferDeep: true), "deepseek-reasoner")

        var dna = PersonalStyleDNA()
        AIAutoInsightService.learnFromUserEditDiff(
            aiOriginal: "您好，感谢您的耐心等待，我这边已经完整审阅了您的全部方案并准备好了详细反馈。",
            userFinal: "收到，我看完了～",
            into: &dna
        )
        XCTAssertTrue(dna.learnedDiffRules.contains(where: { $0.contains("简短") }))
        XCTAssertTrue(dna.learnedDiffRules.contains(where: { $0.contains("您好") }))
        XCTAssertTrue(dna.learnedDiffRules.contains(where: { $0.contains("波浪号") }))

        let stratJSON = """
        {"subtext": "对方想临时加需求但不好直说", "options": [{"tag": "🛡️ 温和太极", "toneLabel": "先缓冲", "reply": "收到啦，我先核对下排期～"}]}
        """
        let strat = try AIAutoInsightService.parseStrategistResult(stratJSON)
        XCTAssertEqual(strat.options.first?.tag, "🛡️ 温和太极")
        // 非 JSON 输出只保留模型原文一个选项，绝不伪造三条看似模型生成的回复
        let plain = try AIAutoInsightService.parseStrategistResult("好的，我来帮你分析一下。")
        XCTAssertEqual(plain.options.count, 1)
        XCTAssertEqual(plain.options.first?.reply, "好的，我来帮你分析一下。")
        XCTAssertThrowsError(try AIAutoInsightService.parseStrategistResult("   "))
    }

    func testV5MixedInputToneFilterTemplatesAndFormatting() throws {
        // 1. 动态变量短语渲染
        let fixedDate = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00 UTC
        let rendered = DynamicTemplateEngine.render("汇报日期 {{日期}} | 引用: {{剪贴板}}", clipboard: "测试进度", now: fixedDate)
        XCTAssertTrue(rendered.contains("引用: 测试进度"))
        XCTAssertFalse(rendered.contains("{{日期}}"))

        // 2. 排版微整形工具箱（盘古空格 / 去空行 / 编号 / 财务大写金额）
        XCTAssertEqual(TextFormatterToolbox.addPanguSpaces("我在iPhone16上用Swift写代码"), "我在 iPhone16 上用 Swift 写代码")
        XCTAssertEqual(TextFormatterToolbox.collapseBlankLines("第一行\n\n  \n第二行\n"), "第一行\n第二行")
        XCTAssertEqual(TextFormatterToolbox.toNumberedList("准备数据\n发布版本"), "1. 准备数据\n2. 发布版本")
        XCTAssertEqual(TextFormatterToolbox.amountToChineseCapital(12800), "壹万贰仟捌佰元整")

        // 3. v 模式财务大写与 AA 均摊
        let vSettings = LingxiSettings()
        let vRmb = SmartCandidateHelper.extraCandidates(forRawInput: "v12800rmb", settings: vSettings, consumedLength: 9)
        XCTAssertTrue(vRmb.contains(where: { $0.word == "壹万贰仟捌佰元整" }))
        let vAA = SmartCandidateHelper.extraCandidates(forRawInput: "v1280/4", settings: vSettings, consumedLength: 7)
        XCTAssertTrue(vAA.contains(where: { $0.word == "人均 ¥320" }))

        // 4. 汉字四声调识别器（妈/麻/马/骂）
        XCTAssertEqual(PinyinToneClassifier.tone(for: "妈"), 1)
        XCTAssertEqual(PinyinToneClassifier.tone(for: "麻"), 2)
        XCTAssertEqual(PinyinToneClassifier.tone(for: "马"), 3)
        XCTAssertEqual(PinyinToneClassifier.tone(for: "骂"), 4)

        // 5. 本地安全保险箱脱敏展示
        let vaultItem = SecureVaultItem(title: "税号", category: "开票", value: "91310000MA1FL8888X")
        XCTAssertTrue(vaultItem.maskedPreview.hasPrefix("91"))
        XCTAssertTrue(vaultItem.maskedPreview.hasSuffix("8X"))
        XCTAssertTrue(vaultItem.maskedPreview.contains("••••"))

        // 6. 中数英无缝混输 + 点击音节单字反查
        guard let dbURL = findTestDBURL() else {
            throw XCTSkip("未找到测试词库 pinyin.sqlite")
        }
        let engine = PinyinEngine(databaseURL: dbURL)
        var settings = LingxiSettings()
        settings.userLearningEnabled = false

        let mixedNum = engine.query(raw: "mingtian3dianjian", settings: settings)
        XCTAssertTrue(mixedNum.candidates.contains(where: { $0.word.contains("3") && $0.word.contains("明天") }), "中数混输应直出含数字的中文短语")

        let mixedEng = engine.query(raw: "fayigepdfgeiwo", settings: settings)
        XCTAssertTrue(mixedEng.candidates.contains(where: { $0.word.contains("PDF") }), "中英混输应识别内嵌英文词 PDF")

        let singleTok = PinyinToken(text: "ni", raw: "ni", kind: .complete, end: 2)
        let singleChars = engine.candidatesForSingleToken(singleTok, isT9: false, settings: settings, limit: 20)
        XCTAssertTrue(singleChars.contains(where: { $0.word == "你" }), "点击单个音节应返回对应高频单字")
    }

    func testV5DualThemeContrastAndApplePasskeyCallback() async throws {
        // 1. 全部 12 套精校主题必须满足 WCAG AA 键帽文字可读对比度 (>= 4.5:1)
        XCTAssertEqual(KeyboardThemePreset.presets.count, 12)
        for preset in KeyboardThemePreset.presets {
            let ratio = preset.keyFill.contrastRatio(with: preset.keyText)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "主题 \(preset.name) 键帽对比度不足: \(ratio)")
            let accentRatio = preset.accentFill.contrastRatio(with: preset.accentText)
            XCTAssertGreaterThanOrEqual(accentRatio, 3.0, "主题 \(preset.name) 强调按钮对比度不足: \(accentRatio)")
        }

        // 2. 日夜双套独立自由调色在「跟随系统」模式下互不串色
        var theme = ThemeCustomization()
        theme.appearanceMode = .followSystem
        theme.customCanvasHex = "#E5EEF8"
        theme.customKeyFillHex = "#FFFFFF"
        theme.customKeyTextHex = "#111827"
        let dayPreset = theme.activePreset(isSystemDark: false)
        let nightPreset = theme.activePreset(isSystemDark: true)
        XCTAssertEqual(dayPreset.canvasTop.hex.uppercased(), "#E5EEF8")
        XCTAssertTrue(nightPreset.isDark, "浅色自定义调色绝不能污染深色模式")
        XCTAssertNotEqual(nightPreset.canvasTop.hex.uppercased(), "#E5EEF8")

        // 3. P0-7：Apple iCloud Passkey 回调不再接受 payload 令牌；伪造回调必须在本地被拒绝且不改动会话/配置
        CloudCredentialStore.clearAll()
        CloudCredentialStore.clearPendingPasskeyAuth()
        let savedCfg = CloudBackendConfig.load()
        defer {
            savedCfg.save()
            CloudCredentialStore.clearAll()
        }
        var sentinelCfg = CloudBackendConfig()
        sentinelCfg.userID = "sentinel-user-p0-7"
        sentinelCfg.e2eeSalt = "sentinel-salt-p0-7"
        sentinelCfg.save()
        let mockAuthObj: [String: Any] = [
            "userID": "apple-passkey-u1",
            "email": "apple_test@icloud.lingxi.ime",
            "username": "Apple 体验官",
            "accessToken": "lxt.mock.token",
            "refreshToken": "lxr_mock_refresh",
            "accessExpiry": Int(Date().addingTimeInterval(3600).timeIntervalSince1970),
            "e2eeSalt": "0123456789abcdef0123456789abcdef"
        ]
        let rawJSON = try JSONSerialization.data(withJSONObject: mockAuthObj)
        let b64u = rawJSON.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = try XCTUnwrap(URL(string: "lingxi://auth-callback?payload=\(b64u)"))
        // 无 pending 时也必须因 payload 被拒绝（即使伪造 pending 也拒绝，不发起网络请求）。
        let forgedPending = AuthHardening.PendingPasskeyAuth(
            state: AuthHardening.makeState(),
            codeVerifier: AuthHardening.makeCodeVerifier(),
            deviceID: "ios-test-device",
            baseURL: CloudBackendConfig.defaultCloudServerURL,
            createdAt: Date()
        )
        XCTAssertThrowsError(try AuthHardening.parsePasskeyCallbackURL(url, pending: forgedPending)) { error in
            guard let backendError = error as? CloudBackendError, case .badRequest = backendError else {
                return XCTFail("伪造 payload 回调应被 badRequest 拒绝，实际：\(error)")
            }
        }
        do {
            _ = try await CloudBackendClient.shared.completeApplePasskeyCallback(url: url)
            XCTFail("伪造 payload 回调绝不能建立会话")
        } catch {
            // 预期：本地拒绝
        }
        XCTAssertNil(CloudCredentialStore.loadSession(), "伪造回调不得写入会话")
        XCTAssertNil(CloudCredentialStore.loadPendingPasskeyAuth())
        let afterCfg = CloudBackendConfig.load()
        XCTAssertEqual(afterCfg.userID, "sentinel-user-p0-7", "伪造回调不得改动账号配置")
        XCTAssertEqual(afterCfg.e2eeSalt, "sentinel-salt-p0-7", "伪造回调不得改动 E2EE 盐")
        XCTAssertFalse(afterCfg.isLocalOnlyAccount)
        // 清理测试会话避免污染后续测试（defer 会恢复原配置并清空凭证）
        CloudCredentialStore.clearAll()
    }

    func testV51GeoLocationLexiconAndAICoPilotUpgrades() throws {
        // 1. 地名多音字清洗与拼音转换器
        XCTAssertEqual(GeoPinyinConverter.cleanPOIName("临沂万象汇(兰山店)"), "临沂万象汇")
        let mallEntry = try XCTUnwrap(GeoPinyinConverter.makeEntry(word: "临沂万象汇(兰山店)", category: "商圈", boostScore: 12.0))
        XCTAssertEqual(mallEntry.pinyin, "lin'yi'wan'xiang'hui")
        XCTAssertEqual(mallEntry.abbr, "lywxh")
        let cqEntry = try XCTUnwrap(GeoPinyinConverter.makeEntry(word: "重庆北站", category: "交通", boostScore: 12.0))
        XCTAssertEqual(cqEntry.pinyin, "chong'qing'bei'zhan")

        // 2. 实时 GPS / 周边 POI 上下文、vwz/vdz 快捷地址、动态模板与 AI 地域上下文
        let prevGeo = GeoLocationContext.load(force: true)
        defer {
            if prevGeo.isPopulated {
                prevGeo.save()
            } else {
                GeoLocationContext.clear()
            }
        }
        var geo = GeoLocationContext()
        geo.province = "山东省"
        geo.city = "临沂市"
        geo.district = "兰山区"
        geo.street = "北京路"
        geo.formattedAddress = "山东省临沂市兰山区北京路"
        geo.updatedAt = Date()
        geo.pois = [
            GeoPinyinConverter.makeEntry(word: "临沂", category: "城市", boostScore: 15.0),
            GeoPinyinConverter.makeEntry(word: "兰山", category: "区县", boostScore: 13.8),
            GeoPinyinConverter.makeEntry(word: "泰盛广场", category: "商圈", boostScore: 11.5),
            GeoPinyinConverter.makeEntry(word: "临沂北站", category: "交通", boostScore: 11.8),
        ].compactMap { $0 }
        geo.save()

        let settings = LingxiSettings()
        XCTAssertTrue(SmartCandidateHelper.isVToolQuery("vwz", scheme: .quanpin))
        XCTAssertTrue(SmartCandidateHelper.isVToolQuery("vdz", scheme: .quanpin))
        let vwzHits = SmartCandidateHelper.extraCandidates(forRawInput: "vwz", settings: settings, consumedLength: 3)
        XCTAssertTrue(vwzHits.contains(where: { $0.word == "山东省临沂市兰山区北京路" }))
        XCTAssertTrue(vwzHits.contains(where: { $0.word == "山东省临沂市兰山区" }))
        XCTAssertTrue(vwzHits.contains(where: { $0.word == "临沂" }))

        let renderedGeoTpl = DynamicTemplateEngine.render("我现在在{{当前城市}}{{当前区县}}：{{当前位置}}")
        XCTAssertEqual(renderedGeoTpl, "我现在在临沂兰山区：山东省临沂市兰山区北京路")

        let aiGeoPrompt = geo.aiTimeLocationPromptSuffix()
        XCTAssertTrue(aiGeoPrompt.contains("山东省临沂市兰山区"))
        XCTAssertTrue(aiGeoPrompt.contains("泰盛广场"))

        // 3. 全国 6,403 地名内置词库 + 实时周边地标动态提权
        if let dbURL = findTestDBURL() {
            let engine = PinyinEngine(databaseURL: dbURL)
            var testSettings = LingxiSettings()
            testSettings.userLearningEnabled = false
            testSettings.geoLocationBoostEnabled = false

            // 即使关闭 GPS 实时提权，全国重点省市区县也必须直接首选出词
            let builtinChecks: [(String, String)] = [
                ("linyi", "临沂"),
                ("heze", "菏泽"),
                ("feixian", "费县"),
                ("linshu", "临沭"),
                ("chongqing", "重庆"),
                ("bengbu", "蚌埠"),
                ("lu'an", "六安"),
                ("panyu", "番禺"),
                ("xiamen", "厦门"),
            ]
            for (py, expected) in builtinChecks {
                let res = engine.query(raw: py, settings: testSettings)
                XCTAssertEqual(res.candidates.first?.word, expected, "内置地名库 \(py) 应首选 \(expected)")
            }
            // 同音区县（临沂兰山区 vs 日照岚山区）离线双候选均在前两位；开启实时定位至临沂兰山后立刻置顶
            let lanshanOffline = engine.query(raw: "lanshanqu", settings: testSettings).candidates.prefix(2).map(\.word)
            XCTAssertTrue(lanshanOffline.contains("兰山区"), "离线词库 lanshanqu 前两位应包含 兰山区")

            // 开启实时 GPS 位置提权后，当前城市周边特有商圈/缩写应立刻跃升首位
            testSettings.geoLocationBoostEnabled = true
            let localMall = engine.query(raw: "taishengguangchang", settings: testSettings)
            XCTAssertEqual(localMall.candidates.first?.word, "泰盛广场")
            let localMallAbbr = engine.query(raw: "tsgc", settings: testSettings)
            XCTAssertEqual(localMallAbbr.candidates.first?.word, "泰盛广场")
            let localDistrict = engine.query(raw: "lanshan", settings: testSettings)
            XCTAssertEqual(localDistrict.candidates.first?.word, "兰山")
        }

        // 4. @ai / /ai / // 随打随唤内联指令检测器
        let inlineInput = "@ai 帮我委婉拒绝周末加班"
        let inlineMatch = try XCTUnwrap(InlineAICommandDetector.detect(in: inlineInput))
        XCTAssertEqual(inlineMatch.command, "帮我委婉拒绝周末加班")
        XCTAssertEqual(inlineMatch.fullMatchCount, inlineInput.count)

        let slashMatch = try XCTUnwrap(InlineAICommandDetector.detect(in: "前一段话\n// 写一条临沂美食朋友圈"))
        XCTAssertEqual(slashMatch.command, "写一条临沂美食朋友圈")
        XCTAssertNil(InlineAICommandDetector.detect(in: "普通日常聊天内容不包含命令"))

        // 5. AI 最近生成历史缓存 + 20 条场景指令市场 + 顺着续写/纠错技能
        let prevHistory = AIRecentHistoryStore.load()
        defer {
            AIRecentHistoryStore.clear()
            for item in prevHistory.reversed() {
                AIRecentHistoryStore.record(title: item.title, output: item.output)
            }
        }
        AIRecentHistoryStore.clear()
        AIRecentHistoryStore.record(title: "润色", output: "第一条测试输出")
        AIRecentHistoryStore.record(title: "续写", output: "第二条测试输出")
        AIRecentHistoryStore.record(title: "润色重用", output: "第一条测试输出")
        let loadedHistory = AIRecentHistoryStore.load()
        XCTAssertEqual(loadedHistory.count, 2)
        XCTAssertEqual(loadedHistory.first?.output, "第一条测试输出")

        XCTAssertGreaterThanOrEqual(AIPromptMarketplaceCatalog.allTemplates.count, 20)
        XCTAssertGreaterThanOrEqual(AIPromptMarketplaceCatalog.categories.count, 5)
        XCTAssertTrue(AIPresetAction.smartContinue.prefersAppendInsert)
        XCTAssertFalse(AIPresetAction.polish.prefersAppendInsert)
        XCTAssertTrue(AIPresetAction.allCases.contains(.proofread))
    }
}
