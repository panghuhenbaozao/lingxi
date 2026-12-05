import CryptoKit
import UIKit
import XCTest

final class V5FeatureTests: XCTestCase {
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
        let strat = AIAutoInsightService.parseStrategistResult(stratJSON, fallbackMessage: "周末加个班吧")
        XCTAssertEqual(strat.options.first?.tag, "🛡️ 温和太极")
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

    func testV5DualThemeContrastAndApplePasskeyCallback() throws {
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

        // 3. Apple iCloud Passkey 回调 URL 解析校验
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
        let session = try CloudBackendClient.shared.completeApplePasskeyCallback(url: url)
        XCTAssertEqual(session.userID, "apple-passkey-u1")
        XCTAssertFalse(CloudBackendConfig.load().isLocalOnlyAccount)
        // 清理测试会话避免污染后续测试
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

    func testV511PinyinStabilityLayoutAndNoHijack() throws {
        // 1. 拼音音节条确定性紧凑排版：2/3/6/10 音节必须严格从 x=0 连续紧贴，绝不横向拉宽乱跑
        let sampleWidths: [Double] = [14, 4, 24, 4, 18, 4, 28, 4, 16]
        let layout = ComposingSyllableLayout.computeHorizontalFrames(itemWidths: sampleWidths, spacing: 0.5)
        XCTAssertEqual(layout.rects.count, sampleWidths.count)
        XCTAssertEqual(layout.rects.first?.x ?? -1, 0.0, accuracy: 0.001)
        for i in 0..<(layout.rects.count - 1) {
            let curEnd = layout.rects[i].x + layout.rects[i].width
            let nextStart = layout.rects[i + 1].x
            XCTAssertGreaterThanOrEqual(nextStart, curEnd, "音节芯片不得重叠")
            XCTAssertEqual(nextStart - curEnd, 0.5, accuracy: 0.001, "音节间距必须恒定 0.5pt，严禁随容器拉伸")
        }
        XCTAssertLessThan(layout.totalWidth, 160.0, "5 音节总宽应保持紧凑自然宽度，绝不拉伸到整屏 366pt")

        // 2. 激活本地位置上下文（临沂/兰山/山东/泰盛广场），验证全拼与 T9 绝不劫持日常短词与前缀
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
        geo.pois = [
            GeoPinyinConverter.makeEntry(word: "临沂", category: "城市", boostScore: 15.0),
            GeoPinyinConverter.makeEntry(word: "山东", category: "省份", boostScore: 12.2),
            GeoPinyinConverter.makeEntry(word: "兰山", category: "区县", boostScore: 13.8),
            GeoPinyinConverter.makeEntry(word: "泰盛广场", category: "商圈", boostScore: 11.5),
            GeoPinyinConverter.makeEntry(word: "临沂北站", category: "交通", boostScore: 11.8),
        ].compactMap { $0 }
        geo.save()

        guard let dbURL = findTestDBURL() else {
            throw XCTSkip("未找到测试词库 pinyin.sqlite")
        }
        let engine = PinyinEngine(databaseURL: dbURL)
        var settings = LingxiSettings()
        settings.userLearningEnabled = false
        settings.geoLocationBoostEnabled = true

        // 2a. 全拼逐字连打：2字/3字/6字中间态与完整态均稳定输出中文，绝不被 2 字母英文(ok/ai/ui)或地名前缀劫持
        let stepInputs = ["w", "wo", "wox", "woxi", "woxia", "woxian", "woxiang", "woxiangq", "woxiangqu"]
        for s in stepInputs {
            let r = engine.query(raw: s, settings: settings)
            XCTAssertFalse(r.candidates.isEmpty, "中间输入 \(s) 不得为空")
            XCTAssertFalse(r.candidates.first?.word.contains("OK") ?? false)
            XCTAssertFalse(r.candidates.first?.word.contains("AI") ?? false)
        }
        XCTAssertEqual(engine.query(raw: "woxiangqu", settings: settings).candidates.first?.word, "我想去")
        XCTAssertEqual(engine.query(raw: "haokan", settings: settings).candidates.first?.word, "好看")
        XCTAssertFalse(engine.query(raw: "haokxi", settings: settings).candidates.first?.word.contains("OK") ?? false)
        XCTAssertFalse(engine.query(raw: "woshuijiao", settings: settings).candidates.first?.word.contains("UI") ?? false)
        XCTAssertEqual(engine.query(raw: "woshuijiao", settings: settings).candidates.first?.word, "我睡觉")

        // 2b. 3字母拼音 lin 不得被 临沂/临沂北站 抢占首位；完整 linyi 与 4字简拼 tsgc 精准首选
        let linTop = engine.query(raw: "lin", settings: settings).candidates.first?.word ?? ""
        XCTAssertEqual(linTop.count, 1, "单音节 lin 首选应为单字（林/临），不得被临沂前缀劫持")
        XCTAssertEqual(engine.query(raw: "linyi", settings: settings).candidates.first?.word, "临沂")
        XCTAssertEqual(engine.query(raw: "tsgc", settings: settings).candidates.first?.word, "泰盛广场")

        // 2c. 中英数混输依然精准可用且保持多候选
        let pdfRes = engine.query(raw: "fayigepdfgeiwo", settings: settings)
        XCTAssertTrue(pdfRes.candidates.contains(where: { $0.word.contains("PDF") }))
        let numRes = engine.query(raw: "mingtian3dianjian", settings: settings)
        XCTAssertTrue(numRes.candidates.contains(where: { $0.word == "明天3点见" }), "中数混输多候选应包含 明天3点见")
        XCTAssertGreaterThanOrEqual(numRes.candidates.count, 2, "中数混输应保留多个次选避免孤词")

        // 2d. T9 九宫格短数字前缀（546 / 742）绝不被 临沂(54694) / 山东(74263664) 劫持；完整 T9 54694 仍精准出 临沂
        let t9_546 = engine.queryT9(digits: "546", lockedSyllables: [], settings: settings)
        XCTAssertNotEqual(t9_546.candidates.first?.word, "临沂", "T9 三位前缀 546 不得被 临沂 劫持")
        let t9_742 = engine.queryT9(digits: "742", lockedSyllables: [], settings: settings)
        XCTAssertNotEqual(t9_742.candidates.first?.word, "山东", "T9 三位前缀 742 不得被 山东 劫持")
        let t9_linyi = engine.queryT9(digits: "54694", lockedSyllables: [], settings: settings)
        XCTAssertEqual(t9_linyi.candidates.first?.word, "临沂", "T9 完整编码 54694 应精准命中 临沂")
    }

    func testV514ThemeSyncIsolationAndChinaDirectTransport() async throws {
        // 1. 日夜自定义调色严格隔离：浅色自定义底板切到深色主题后，绝不串色污染深色主题
        var theme = ThemeCustomization()
        theme.appearanceMode = .alwaysLight
        theme.customCanvasHex = "#FFF8F0"
        theme.customKeyFillHex = "#FFFFFF"
        theme.appearanceMode = .alwaysDark
        theme.selectedThemeID = "deep_ocean"
        let darkPreset = theme.activePreset(isSystemDark: false)
        XCTAssertTrue(darkPreset.isDark, "深色模式下浅色自定义调色绝不能污染成亮色")
        XCTAssertEqual(darkPreset.canvasTop.hex.uppercased(), "#151C26")

        // 2. App 与键盘统一预设锁定语义：日间选深色皮肤立刻锁定为 .alwaysDark，不论系统怎么切明暗都不乱切颜色
        var synced = ThemeCustomization()
        synced.appearanceMode = .followSystem
        let ocean = KeyboardThemePreset.find(id: "deep_ocean")
        synced.applyPresetSelection(ocean, isSystemDark: false)
        XCTAssertEqual(synced.appearanceMode, .alwaysDark)
        XCTAssertEqual(synced.activePreset(isSystemDark: false).id, "deep_ocean")
        XCTAssertEqual(synced.activePreset(isSystemDark: true).id, "deep_ocean")

        // 3. 同秒连续写盘不应命中陈旧缓存（fileStamp 校验）
        let prevTheme = ThemeCustomization.load(force: true)
        defer { _ = prevTheme.save(notify: false) }
        var t1 = ThemeCustomization()
        t1.applyPresetSelection(KeyboardThemePreset.find(id: "lingxi_light"), isSystemDark: false)
        XCTAssertTrue(t1.save(notify: false))
        var t2 = ThemeCustomization()
        t2.applyPresetSelection(KeyboardThemePreset.find(id: "obsidian_gold"), isSystemDark: false)
        XCTAssertTrue(t2.save(notify: false))
        let reloaded = ThemeCustomization.load(force: false)
        XCTAssertEqual(reloaded.selectedThemeID, "obsidian_gold")
        XCTAssertEqual(reloaded.appearanceMode, .alwaysDark)

        // 4. 中国大陆强制 IPv4 HTTP/1.1 解析器：同时支持 Content-Length 与 Transfer-Encoding: chunked
        let plainRaw = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 15\r\n\r\n{\"status\":\"ok\"}".utf8)
        let parsedPlain = try XCTUnwrap(ChinaDirectIPv4Transport.parseHTTPResponse(plainRaw))
        XCTAssertEqual(parsedPlain.statusCode, 200)
        XCTAssertEqual(String(data: parsedPlain.data, encoding: .utf8), "{\"status\":\"ok\"}")

        let chunkedRaw = Data("HTTP/1.1 201 Created\r\nTransfer-Encoding: chunked\r\n\r\n7\r\n{\"ok\":t\r\n5\r\nrue}\n\r\n0\r\n\r\n".utf8)
        let parsedChunked = try XCTUnwrap(ChinaDirectIPv4Transport.parseHTTPResponse(chunkedRaw))
        XCTAssertEqual(parsedChunked.statusCode, 201)
        XCTAssertEqual(String(data: parsedChunked.data, encoding: .utf8), "{\"ok\":true}\n")

        let builtReq = String(
            data: ChinaDirectIPv4Transport.buildHTTP11Request(
                host: "lingxi-ime.pages.dev",
                method: "POST",
                path: "/api/v1/auth/login",
                headers: ["Content-Type": "application/json"],
                body: Data("{\"a\":1}".utf8)
            ),
            encoding: .utf8
        ) ?? ""
        XCTAssertTrue(builtReq.contains("POST /api/v1/auth/login HTTP/1.1\r\n"))
        XCTAssertTrue(builtReq.contains("Host: lingxi-ime.pages.dev\r\n"))
        XCTAssertTrue(builtReq.contains("Connection: close\r\n"))
        XCTAssertTrue(builtReq.contains("Accept-Encoding: identity\r\n"))
        XCTAssertTrue(builtReq.contains("Content-Length: 7\r\n"))

        // 5. 云端登录默认绝不静默降级成离线假账号；且真云端登录自动把旧版 localNoop 升级为 e2eeCloud
        var cfg = CloudBackendConfig.load()
        let prevURL = cfg.serverBaseURL
        let prevRelay = ClipboardRelayConfig.load()
        cfg.serverBaseURL = "http://127.0.0.1:1"
        cfg.save()
        defer {
            var r = CloudBackendConfig.load()
            r.serverBaseURL = prevURL
            r.save()
            _ = prevRelay.save()
            CloudCredentialStore.clearAll()
        }
        let strictClient = CloudBackendClient(timeout: 2)
        await strictClient.signOut()
        do {
            _ = try await strictClient.register(email: "strict@lingxi.test", username: "严检", password: "password123")
            XCTFail("默认云端注册在网络不可达时应明确抛错，绝不得静默伪造离线账号")
        } catch let err as CloudBackendError {
            if case .networkFailure = err {
                // 预期抛出 networkFailure
            } else {
                XCTFail("期望 networkFailure，实际收到：\(err)")
            }
        }
        XCTAssertFalse(strictClient.isLocalOfflineSession)
        XCTAssertFalse(strictClient.isRealCloudAuthenticated)

        var localRelay = ClipboardRelayConfig()
        localRelay.syncTransportMode = .localNoop
        localRelay.save()
        let mockAuthObj: [String: Any] = [
            "userID": "cloud-u-514",
            "email": "china@lingxi.ime",
            "username": "国内直连用户",
            "accessToken": "lxt.v514.token",
            "refreshToken": "lxr_v514_refresh",
            "accessExpiry": Int(Date().addingTimeInterval(3600).timeIntervalSince1970),
            "e2eeSalt": "0123456789abcdef0123456789abcdef"
        ]
        let b64u = try JSONSerialization.data(withJSONObject: mockAuthObj)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let cbURL = try XCTUnwrap(URL(string: "lingxi://auth-callback?payload=\(b64u)"))
        _ = try strictClient.completeApplePasskeyCallback(url: cbURL)
        XCTAssertTrue(strictClient.isRealCloudAuthenticated)
        XCTAssertFalse(strictClient.isLocalOfflineSession)
        XCTAssertEqual(ClipboardRelayConfig.load().syncTransportMode, .e2eeCloud, "云端真登录后必须自动将旧版 localNoop 升级为 e2eeCloud")

        // 6. workers.dev 带路径或末尾斜杠的旧配置也应自动迁移至 lingxi-ime.pages.dev
        let workersWithPath = Data("{\"serverBaseURL\":\"https://lingxi-cloud.1455952.workers.dev/\"}".utf8)
        let migrated = try JSONDecoder().decode(CloudBackendConfig.self, from: workersWithPath)
        XCTAssertEqual(migrated.normalizedBaseURL, "https://lingxi-ime.pages.dev")
    }

    func testV52AppGroupProvisionParserAndSideloadBridge() throws {
        // 1. 解析 embedded.mobileprovision CMS 二进制包中的 com.apple.security.application-groups
        let plistXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Entitlements</key>
            <dict>
                <key>com.apple.security.application-groups</key>
                <array>
                    <string>group.com.other.app</string>
                    <string>group.com.lingxi.ime.TEAM9988</string>
                </array>
            </dict>
        </dict>
        </plist>
        """
        var cmsWrapped = Data([0x30, 0x82, 0x01, 0x00, 0x06, 0x09])
        cmsWrapped.append(Data(plistXML.utf8))
        cmsWrapped.append(Data([0xA0, 0x82, 0x00, 0x10]))
        let parsedGroups = AppGroup.parseAppGroupsFromMobileProvisionData(cmsWrapped)
        XCTAssertEqual(parsedGroups.first, "group.com.lingxi.ime.TEAM9988", "应优先匹配含 lingxi 的 SideStore App Group")
        XCTAssertEqual(parsedGroups.count, 2)

        // 2. 免费侧载云桥接配对串导出/导入往返 & 敏感剪贴板屏蔽
        let prevCfg = CloudBackendConfig.load()
        defer {
            prevCfg.save()
            CloudCredentialStore.clearAll()
        }
        CloudCredentialStore.clearAll()
        var cloudCfg = CloudBackendConfig()
        cloudCfg.userID = "u-bridge-52"
        cloudCfg.username = "侧载桥接测试"
        cloudCfg.email = "bridge@lingxi.ime"
        cloudCfg.e2eeSalt = "abcdef0123456789abcdef0123456789"
        cloudCfg.isLocalOnlyAccount = false
        cloudCfg.save()
        CloudCredentialStore.saveAPIKey("lx_live_bridge_secret_token_520")

        let token = try XCTUnwrap(SideloadConfigBridge.exportPairingTokenFromMainApp())
        XCTAssertTrue(token.hasPrefix(SideloadConfigBridge.tokenPrefix))
        XCTAssertTrue(ClipboardClassifier.isSensitiveContent(token), "桥接配对串必须被 L1 隐私盾拦截，严禁写入剪贴板历史")

        // 清空本地凭证后模拟键盘端导入配对串
        CloudCredentialStore.clearAll()
        var blankCfg = CloudBackendConfig()
        blankCfg.save()
        XCTAssertTrue(SideloadConfigBridge.importPairingToken(token))
        XCTAssertEqual(CloudCredentialStore.loadAPIKey(), "lx_live_bridge_secret_token_520")
        XCTAssertEqual(CloudBackendConfig.load().userID, "u-bridge-52")
        XCTAssertEqual(CloudBackendConfig.load().e2eeSalt, "abcdef0123456789abcdef0123456789")
        XCTAssertTrue(SideloadConfigBridge.isPairedInThisProcess)
    }

    func testV521AIModelDiscoveryAllPagesShapesFullNamesAndSideloadAIHandoff() throws {
        // 1. Gemini 分页解析（保留 nextPageToken + 100% 保留非对话模型并标注 isChatModel，绝不截断完整 ID / displayName）
        let geminiPage1 = Data("""
        {
          "models": [
            {"name": "models/gemini-2.5-pro-preview-06-05", "displayName": "Gemini 2.5 Pro Preview 06-05", "inputTokenLimit": 1048576, "supportedGenerationMethods": ["generateContent"]},
            {"name": "models/text-embedding-004", "displayName": "Text Embedding 004", "supportedGenerationMethods": ["embedContent"]},
            {"name": "models/imagen-3.0-generate-002", "displayName": "Imagen 3.0", "supportedGenerationMethods": ["predict"]}
          ],
          "nextPageToken": "page_tok_2"
        }
        """.utf8)
        let parsedGemini = AIClient.parseGeminiModelsPage(geminiPage1, includeNonChat: true)
        XCTAssertEqual(parsedGemini.models.count, 3)
        XCTAssertEqual(parsedGemini.nextPageToken, "page_tok_2")
        XCTAssertEqual(parsedGemini.models[0].id, "gemini-2.5-pro-preview-06-05")
        XCTAssertEqual(parsedGemini.models[0].displayName, "Gemini 2.5 Pro Preview 06-05")
        XCTAssertTrue(parsedGemini.models[0].isChatModel)
        XCTAssertFalse(parsedGemini.models[1].isChatModel)
        XCTAssertFalse(parsedGemini.models[2].isChatModel)

        // Gemini 中转站返回 OpenAI {"data":[...]} 格式兜底
        let geminiRelayOpenAI = Data("""
        {"data": [{"id": "gemini-2.5-flash", "name": "Google: Gemini 2.5 Flash", "context_length": 1000000}]}
        """.utf8)
        let parsedGeminiRelay = AIClient.parseGeminiModelsPage(geminiRelayOpenAI, includeNonChat: true)
        XCTAssertEqual(parsedGeminiRelay.models.count, 1)
        XCTAssertEqual(parsedGeminiRelay.models.first?.id, "gemini-2.5-flash")
        XCTAssertEqual(parsedGeminiRelay.models.first?.displayName, "Google: Gemini 2.5 Flash")

        // 2. OpenAI 兼容多形态响应（标准分页 + 超长完整模型名 + displayName + ownedBy + 顶层数组 + 嵌套 data.models + 字符串数组）
        let openAIRich = Data("""
        {
          "data": [
            {
              "id": "Pro/deepseek-ai/DeepSeek-R1-Distill-Qwen-32B",
              "name": "DeepSeek R1 Distill Qwen 32B (Pro)",
              "owned_by": "siliconflow",
              "top_provider": {"context_length": 131072},
              "supported_parameters": ["reasoning"]
            },
            {"id": "BAAI/bge-m3", "owned_by": "BAAI"},
            {"id": "whisper-1", "owned_by": "openai"}
          ],
          "has_more": true,
          "last_id": "whisper-1"
        }
        """.utf8)
        let oPage = AIClient.parseOpenAIModelsPage(openAIRich, includeNonChat: true)
        XCTAssertEqual(oPage.models.count, 3, "拉取远端模型时应保留全部 3 个模型，不可静默丢弃")
        XCTAssertTrue(oPage.hasMore)
        XCTAssertEqual(oPage.lastID, "whisper-1")
        XCTAssertEqual(oPage.models[0].id, "Pro/deepseek-ai/DeepSeek-R1-Distill-Qwen-32B")
        XCTAssertEqual(oPage.models[0].displayName, "DeepSeek R1 Distill Qwen 32B (Pro)")
        XCTAssertEqual(oPage.models[0].ownedBy, "siliconflow")
        XCTAssertEqual(oPage.models[0].contextLength, 131072)
        XCTAssertTrue(oPage.models[0].supportsThinking)
        XCTAssertTrue(oPage.models[0].isChatModel)
        XCTAssertFalse(oPage.models[1].isChatModel)
        XCTAssertFalse(oPage.models[2].isChatModel)

        let topLevelArray = Data("""
        [{"id": "meta-llama/Llama-3.3-70B-Instruct-Turbo", "display_name": "Llama 3.3 70B Instruct Turbo"}]
        """.utf8)
        XCTAssertEqual(AIClient.parseOpenAIModelsPage(topLevelArray, includeNonChat: true).models.first?.displayName, "Llama 3.3 70B Instruct Turbo")

        let nestedDataModels = Data("""
        {"data": {"models": [{"model": "qwen3-235b-a22b", "title": "通义千问 Qwen3-235B"}]}}
        """.utf8)
        let nestedParsed = AIClient.parseOpenAIModelsPage(nestedDataModels, includeNonChat: true)
        XCTAssertEqual(nestedParsed.models.first?.id, "qwen3-235b-a22b")
        XCTAssertEqual(nestedParsed.models.first?.displayName, "通义千问 Qwen3-235B")

        let stringArray = Data("""
        ["gpt-4.1", "o4-mini"]
        """.utf8)
        XCTAssertEqual(AIClient.parseOpenAIModelsPage(stringArray, includeNonChat: true).models.count, 2)

        // 3. 大规模 300 模型完整持久化无截断验证
        let prevAI = AIConfig.load()
        defer { _ = prevAI.save() }
        var bulkCfg = AIConfig()
        bulkCfg.fetchedModels = (1...300).map { i in
            AIModelInfo(
                id: "org-\(i)/very-long-model-name-preview-2026-0\(i % 9 + 1)-v\(i)",
                displayName: "Model Full Display Name #\(i)",
                supportsThinking: i % 3 == 0,
                contextLength: 128_000,
                provider: .openAICompatible,
                isChatModel: i % 10 != 0,
                ownedBy: "provider-\(i % 5)"
            )
        }
        XCTAssertTrue(bulkCfg.save())
        let reloadedBulk = AIConfig.load()
        XCTAssertEqual(reloadedBulk.fetchedModels.count, 300)
        XCTAssertEqual(reloadedBulk.fetchedModels.last?.id, "org-300/very-long-model-name-preview-2026-04-v300")
        XCTAssertEqual(reloadedBulk.fetchedModels.last?.displayName, "Model Full Display Name #300")

        // 4. 免费侧载无云登录状态下也可通过本机直传口令把 AI 密钥/模型同步给键盘 + 键盘权限心跳往返
        let prevCloud = CloudBackendConfig.load()
        defer {
            prevCloud.save()
            CloudCredentialStore.clearAll()
        }
        CloudCredentialStore.clearAll()
        var loggedOut = CloudBackendConfig()
        loggedOut.save()

        var srcAI = AIConfig()
        srcAI.provider = .openAICompatible
        srcAI.openAIBaseURL = "https://openrouter.ai/api/v1"
        srcAI.openAIAPIKey = "sk-or-v1-test-handoff-key-999"
        srcAI.openAIModel = "anthropic/claude-sonnet-4"
        _ = srcAI.save()

        let localToken = try XCTUnwrap(SideloadConfigBridge.exportLocalConfigHandoffTokenFromMainApp())
        XCTAssertTrue(ClipboardClassifier.isSensitiveContent(localToken))

        // 清空本地 AI 配置，模拟键盘端导入
        var emptyAI = AIConfig()
        _ = emptyAI.save()
        XCTAssertFalse(AIConfig.load().isConfigured)
        XCTAssertTrue(SideloadConfigBridge.importPairingToken(localToken))
        let importedAI = AIConfig.load()
        XCTAssertTrue(importedAI.isConfigured)
        XCTAssertEqual(importedAI.openAIAPIKey, "sk-or-v1-test-handoff-key-999")
        XCTAssertEqual(importedAI.openAIModel, "anthropic/claude-sonnet-4")

        XCTAssertTrue(KeyboardPermissionHeartbeat.record(hasFullAccess: true, aiConfigured: true))
        let hb = try XCTUnwrap(KeyboardPermissionHeartbeat.load())
        XCTAssertTrue(hb.hasFullAccess)
        XCTAssertTrue(hb.aiConfigured)
    }

    func testV530VoiceTranslateModesAndToolbarVoiceButton() throws {
        // 1. 实时语音双语互译模式校验（说中文→英语 / 说英语→中文 / 中日互译 / 语音转文字）
        XCTAssertEqual(VoiceTranslateMode.zhToEn.sourceLocaleID, "zh-CN")
        XCTAssertEqual(VoiceTranslateMode.zhToEn.outputSpeechLocaleID, "en-US")
        XCTAssertEqual(VoiceTranslateMode.zhToEn.flipped, .enToZh)

        XCTAssertEqual(VoiceTranslateMode.enToZh.sourceLocaleID, "en-US")
        XCTAssertEqual(VoiceTranslateMode.enToZh.outputSpeechLocaleID, "zh-CN")
        XCTAssertEqual(VoiceTranslateMode.enToZh.flipped, .zhToEn)

        XCTAssertEqual(VoiceTranslateMode.zhToJa.sourceLocaleID, "zh-CN")
        XCTAssertEqual(VoiceTranslateMode.zhToJa.outputSpeechLocaleID, "ja-JP")
        XCTAssertEqual(VoiceTranslateMode.zhToJa.flipped, .jaToZh)
        XCTAssertEqual(VoiceTranslateMode.jaToZh.sourceLocaleID, "ja-JP")

        for mode in VoiceTranslateMode.allCases {
            XCTAssertFalse(mode.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertEqual(mode.flipped.flipped, mode, "双击翻转语种必须严格对称还原")
        }
        XCTAssertTrue(VoiceTranslateMode.zhToEn.isTranslationMode)
        XCTAssertTrue(VoiceTranslateMode.enToZh.isTranslationMode)
        XCTAssertFalse(VoiceTranslateMode.zhDictation.isTranslationMode)
        XCTAssertFalse(VoiceTranslateMode.enDictation.isTranslationMode)

        // 2. 键盘顶栏保留语音同传左侧入口（v7.1 极简默认隐藏，可在工具栏设置随时开启）
        XCTAssertTrue(ToolbarButtonID.voice.isPrimaryLeftAction)
        XCTAssertTrue(defaultToolbarLayout.contains(where: { $0.buttonID == .voice }))
    }

    func testV540FollowSystemNoPurpleThemeBleedAndAIHistoryPromptPersistence() throws {
        // 1. 曾经预览过赛博极光（紫）后切回纯白并选「跟随系统」：夜间搭档必须自动重置为苹果原生暗（绝不在抖音/暗色 App 里突然变紫）
        var theme = ThemeCustomization()
        theme.applyPresetSelection(KeyboardThemePreset.find(id: "cyber_neon"), isSystemDark: false)
        XCTAssertEqual(theme.darkThemeID, "cyber_neon")

        theme.applyPresetSelection(KeyboardThemePreset.find(id: "lingxi_pure"), isSystemDark: false)
        XCTAssertEqual(theme.lightThemeID, "lingxi_pure")
        XCTAssertEqual(theme.darkThemeID, "midnight_geek", "切回纯白浅色主题后应自动清除遗留赛博紫搭档")

        // 即使旧存档里残留 darkThemeID = cyber_neon，点击「跟随系统」也必须净化回苹果原生暗
        var legacyStale = ThemeCustomization()
        legacyStale.selectedThemeID = "lingxi_pure"
        legacyStale.lightThemeID = "lingxi_pure"
        legacyStale.darkThemeID = "cyber_neon"
        legacyStale.applyAppearanceMode(.followSystem)
        XCTAssertEqual(legacyStale.activePreset(isSystemDark: false).id, "lingxi_pure")
        XCTAssertEqual(legacyStale.activePreset(isSystemDark: true).id, "midnight_geek")

        // 2. AI 历史记录支持保存提问原文与回答正文，支持最多 30 条与单条删除
        let prevHistory = AIRecentHistoryStore.load()
        defer {
            AIRecentHistoryStore.clear()
            for item in prevHistory.reversed() {
                AIRecentHistoryStore.record(title: item.title, output: item.output, prompt: item.prompt)
            }
        }
        AIRecentHistoryStore.clear()
        AIRecentHistoryStore.record(title: "润色", output: "今晚七点老地方见，不见不散！", prompt: "晚上7点老地方见")
        let loaded = AIRecentHistoryStore.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.prompt, "晚上7点老地方见")
        XCTAssertEqual(loaded.first?.output, "今晚七点老地方见，不见不散！")

        // 旧版 JSON（无 prompt 字段）应向后兼容解码
        let legacyItemJSON = Data("{\"id\":\"old-1\",\"title\":\"译英\",\"output\":\"Hello world\",\"createdAt\":0}".utf8)
        let decodedLegacy = try JSONDecoder().decode(AIRecentResultItem.self, from: legacyItemJSON)
        XCTAssertEqual(decodedLegacy.prompt, "")
        XCTAssertEqual(decodedLegacy.output, "Hello world")
    }

    func testV542AntiSwallowAfterSendAndExternalTextDidChange() {
        // 1. 微信/QQ/抖音点击「发送」后 0.35s–1.4s 宿主异步清空输入框触发 textDidChange，
        //    用户已开始打下一句拼音时绝不可清空 rawComposing（根治点发送后莫名吞字）
        XCTAssertFalse(
            InputStabilityGuard.shouldClearComposingOnTextDidChange(
                hasRawComposing: true,
                hasEnglishComposing: false,
                hasActiveMarkedText: false,
                hostFieldChanged: false,
                secondsSinceLastInternalEdit: 0.35,
                secondsSinceLastKeystroke: 0.12,
                secondsSinceLastReturn: 0.35
            ),
            "点完发送 0.35s 内的宿主异步 textDidChange 绝不可吞掉用户新打的拼音"
        )
        XCTAssertFalse(
            InputStabilityGuard.shouldClearComposingOnTextDidChange(
                hasRawComposing: true,
                hasEnglishComposing: false,
                hasActiveMarkedText: false,
                hostFieldChanged: false,
                secondsSinceLastInternalEdit: 0.90,
                secondsSinceLastKeystroke: 0.25,
                secondsSinceLastReturn: 0.90
            ),
            "连续输入下一句期间（即使距上次 internalEdit 已超 0.45s）绝不可清空本地拼音"
        )
        // 2. 默认关闭内嵌拼音（hasActiveMarkedText == false）时，同一输入框即使静默 5 秒收到新群消息触发 textDidChange，也不应吞掉本地拼音
        XCTAssertFalse(
            InputStabilityGuard.shouldClearComposingOnTextDidChange(
                hasRawComposing: true,
                hasEnglishComposing: false,
                hasActiveMarkedText: false,
                hostFieldChanged: false,
                secondsSinceLastInternalEdit: 5.0,
                secondsSinceLastKeystroke: 5.0,
                secondsSinceLastReturn: 5.0
            ),
            "未写入宿主 markedText 的本地拼音缓冲绝不因同一输入框异步刷新被抹除"
        )
        // 3. 真正切换到另一个不同类型的输入框（如聊天框 -> 搜索框/密码框）时，应当清理旧组合态
        XCTAssertTrue(
            InputStabilityGuard.shouldClearComposingOnTextDidChange(
                hasRawComposing: true,
                hasEnglishComposing: false,
                hasActiveMarkedText: false,
                hostFieldChanged: true,
                secondsSinceLastInternalEdit: 0.1,
                secondsSinceLastKeystroke: 0.1,
                secondsSinceLastReturn: 0.1
            ),
            "切换到不同类型输入框应清理旧拼音缓冲"
        )
        // 4. 开启内嵌拼音（hasActiveMarkedText == true）且完全闲置超过所有保护窗后，允许同步清理失效 markedText
        XCTAssertTrue(
            InputStabilityGuard.shouldClearComposingOnTextDidChange(
                hasRawComposing: true,
                hasEnglishComposing: false,
                hasActiveMarkedText: true,
                hostFieldChanged: false,
                secondsSinceLastInternalEdit: 3.0,
                secondsSinceLastKeystroke: 3.0,
                secondsSinceLastReturn: 3.0
            )
        )
        // 5. 英文候选替换安全退格校验：宿主发送清空后 documentBeforeInput 为空，绝不能执行盲目 deleteBackward
        XCTAssertEqual(
            InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: "hel", documentBeforeInput: "Say hel"),
            3
        )
        XCTAssertEqual(
            InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: "Hel", documentBeforeInput: "say hel"),
            3
        )
        XCTAssertEqual(
            InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: "hel", documentBeforeInput: ""),
            0,
            "宿主已清空输入框时安全退格长度必须为 0，避免吞字"
        )
        XCTAssertEqual(
            InputStabilityGuard.safeEnglishReplacementDeleteLength(expectedPrefix: "hel", documentBeforeInput: "world"),
            0,
            "宿主光标前文本不以预期前缀结尾时绝不误删"
        )
        // 6. 英文直输模式 textDidChange 失同步判定：宿主还以该前缀结尾时保留，宿主已清空且过静默窗后清理
        XCTAssertFalse(
            InputStabilityGuard.shouldClearEnglishComposingOnTextDidChange(
                englishComposing: "hel",
                documentBeforeInput: "hel",
                hostFieldChanged: false,
                secondsSinceLastInternalEdit: 1.0,
                secondsSinceLastKeystroke: 1.0,
                secondsSinceLastReturn: 5.0
            )
        )
        XCTAssertTrue(
            InputStabilityGuard.shouldClearEnglishComposingOnTextDidChange(
                englishComposing: "hel",
                documentBeforeInput: "",
                hostFieldChanged: false,
                secondsSinceLastInternalEdit: 1.0,
                secondsSinceLastKeystroke: 1.0,
                secondsSinceLastReturn: 5.0
            )
        )
    }

    func testV550AITextSanitizerAndScreenshotVisionConfig() throws {
        // 1. 彻底清除 AI 输出中的 * / ** / ### / ``` / --- / > 等 Markdown 符号
        let messyAI = """
        ### 回复建议
        **太好了！**我们今晚 *七点半* 老地方见，别忘带 `身份证`。
        * 方案一：**先吃饭再看电影**
        - 方案二：直接去江边散步
        ---
        > 算式核对：2*3=6，5 * 8 = 40
        """
        let clean = AITextSanitizer.clean(messyAI, streaming: false)
        XCTAssertFalse(clean.contains("**"), "不应残留 ** 粗体符号")
        XCTAssertFalse(clean.contains("###"), "不应残留 ### 标题符号")
        XCTAssertFalse(clean.contains("`"), "不应残留反引号")
        XCTAssertFalse(clean.contains("---"), "不应残留分割线")
        XCTAssertTrue(clean.contains("太好了！我们今晚 七点半 老地方见"))
        XCTAssertTrue(clean.contains("• 方案一：先吃饭再看电影"))
        XCTAssertTrue(clean.contains("• 方案二：直接去江边散步"))
        XCTAssertTrue(clean.contains("2*3=6"), "正常数学乘号 2*3=6 必须保留")
        XCTAssertTrue(clean.contains("5 * 8 = 40"), "正常数学算式 5 * 8 必须保留")

        // 流式尾部未闭合的 ** 或 * 不得泄漏到界面
        let streamPartial = AITextSanitizer.clean("你好，这是**重点内容", streaming: true)
        XCTAssertFalse(streamPartial.contains("*"))
        XCTAssertEqual(streamPartial, "你好，这是重点内容")

        // 2. AIClient.mergeSystem 自动注入禁止 Markdown 的格式约束
        let merged = AIClient.mergeSystem(base: "测试提示词", config: AIConfig())
        XCTAssertTrue(merged.contains("严禁使用任何 Markdown 语法"))

        // 3. 截屏识图顶栏按钮保留配置位与上传后自动删图设置默认开启 + 向后兼容解码
        XCTAssertTrue(ToolbarButtonID.screenshot.isPrimaryLeftAction)
        XCTAssertTrue(defaultToolbarLayout.contains(where: { $0.buttonID == .screenshot }))
        XCTAssertTrue(LingxiSettings().autoDeleteUploadedScreenshot)
        let legacySettings = try JSONDecoder().decode(LingxiSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(legacySettings.autoDeleteUploadedScreenshot)
        XCTAssertGreaterThanOrEqual(ScreenshotVisionPreset.allCases.count, 5)
        for p in ScreenshotVisionPreset.allCases {
            XCTAssertFalse(p.promptText.isEmpty)
            XCTAssertFalse(p.systemInstruction.isEmpty)
        }
    }

    func testV560VoiceIPCBridgeAutoScreenshotAndUModeDisplay() throws {
        // 1. VoiceIPCCommand / VoiceIPCState 编解码与心跳保鲜校验
        let cmd = VoiceIPCCommand(action: .start, modeRaw: VoiceTranslateMode.zhToEn.rawValue)
        let cmdData = try JSONEncoder().encode(cmd)
        let decodedCmd = try JSONDecoder().decode(VoiceIPCCommand.self, from: cmdData)
        XCTAssertEqual(decodedCmd.action, .start)
        XCTAssertEqual(decodedCmd.modeRaw, VoiceTranslateMode.zhToEn.rawValue)

        var st = VoiceIPCState(
            engineWarm: true,
            isRecording: true,
            isTranslating: false,
            modeRaw: VoiceTranslateMode.enToZh.rawValue,
            transcript: "Hello world",
            translatedText: "你好世界",
            audioLevel: 0.42,
            statusText: "录音中",
            updatedAt: Date().timeIntervalSince1970
        )
        XCTAssertTrue(st.isHeartbeatFresh)
        st.updatedAt = Date().timeIntervalSince1970 - 30.0
        XCTAssertFalse(st.isHeartbeatFresh, "超时心跳应判定为后台语音引擎已休眠")

        // 2. 自动直弹截屏开关默认关闭（改为温和顶栏轻提示，绝不劫持日常截屏/乱弹删图框）且旧版 JSON 向后兼容
        XCTAssertFalse(LingxiSettings().autoAnalyzeNewScreenshot)
        let legacy = try JSONDecoder().decode(LingxiSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.autoAnalyzeNewScreenshot)

        // 3. 点按 u 键：queryUMode("u") 必须返回可读 displayBuffer，不丢失字母反馈
        let eng = PinyinEngine()
        let singleU = eng.queryUMode(raw: "u", limit: 12)
        XCTAssertFalse(singleU.displayBuffer.isEmpty, "单敲 u 必须返回清晰提示与字母回显")
        XCTAssertTrue(singleU.displayBuffer.hasPrefix("u"))
    }

    func testV561ScreenshotOCRVisionModelDetection() {
        // 原生视觉多模态模型应返回 true
        XCTAssertTrue(ScreenshotOCRService.modelLikelySupportsVision(modelID: "gemini-2.5-flash", provider: .gemini))
        XCTAssertTrue(ScreenshotOCRService.modelLikelySupportsVision(modelID: "gpt-4o-mini", provider: .openAICompatible))
        XCTAssertTrue(ScreenshotOCRService.modelLikelySupportsVision(modelID: "claude-sonnet-4-20250514", provider: .openAICompatible))
        XCTAssertTrue(ScreenshotOCRService.modelLikelySupportsVision(modelID: "qwen2.5-vl-72b-instruct", provider: .openAICompatible))
        XCTAssertTrue(ScreenshotOCRService.modelLikelySupportsVision(modelID: "glm-4v-flash", provider: .openAICompatible))
        XCTAssertTrue(ScreenshotOCRService.modelLikelySupportsVision(modelID: "doubao-1-5-vision-pro", provider: .openAICompatible))

        // 纯文本模型（如 DeepSeek）应返回 false，自动走端侧 Apple Vision OCR → 文本 LLM 链路
        XCTAssertFalse(ScreenshotOCRService.modelLikelySupportsVision(modelID: "deepseek-chat", provider: .openAICompatible))
        XCTAssertFalse(ScreenshotOCRService.modelLikelySupportsVision(modelID: "deepseek-reasoner", provider: .openAICompatible))
        XCTAssertFalse(ScreenshotOCRService.modelLikelySupportsVision(modelID: "qwen-plus", provider: .openAICompatible))
        XCTAssertFalse(ScreenshotOCRService.modelLikelySupportsVision(modelID: "glm-4-flash", provider: .openAICompatible))
    }

    func testV562VoiceIPCCommandDeduplicationAndLegacyDecode() throws {
        // 1. 新版 VoiceIPCCommand 携带唯一 requestID，VoiceIPCState 回传 lastCommandID 防止双通道重复 start
        let cmd = VoiceIPCCommand(action: .start, modeRaw: VoiceTranslateMode.enToZh.rawValue, requestID: "req-abc-123")
        let encoded = try JSONEncoder().encode(cmd)
        let decoded = try JSONDecoder().decode(VoiceIPCCommand.self, from: encoded)
        XCTAssertEqual(decoded.requestID, "req-abc-123")
        XCTAssertEqual(decoded.action, .start)

        // 2. 向后兼容旧版无 requestID / lastCommandID 的 JSON
        let legacyCmdJSON = Data("{\"action\":\"stop\",\"modeRaw\":\"zhToEn\"}".utf8)
        let legacyCmd = try JSONDecoder().decode(VoiceIPCCommand.self, from: legacyCmdJSON)
        XCTAssertEqual(legacyCmd.action, .stop)
        XCTAssertFalse(legacyCmd.requestID.isEmpty)

        let legacyStateJSON = Data("{\"engineWarm\":true,\"isRecording\":false}".utf8)
        let legacyState = try JSONDecoder().decode(VoiceIPCState.self, from: legacyStateJSON)
        XCTAssertTrue(legacyState.engineWarm)
        XCTAssertEqual(legacyState.lastCommandID, "")
    }

    func testV570AudioWAVEncoderAndPCMConversion() {
        // 构造 4 个 16-bit Little-Endian 采样: 0, 16384 (+0.5), -16384 (-0.5), 32767 (~+1.0)
        var pcm = Data()
        for v: Int16 in [0, 16384, -16384, 32767] {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }
        let wav = AudioWAVEncoder.encodePCM16MonoToWAV(pcm16Data: pcm, sampleRate: 16_000)
        XCTAssertEqual(wav.count, 44 + pcm.count)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")

        let floats = AudioWAVEncoder.pcm16ToFloat32Samples(pcm)
        XCTAssertEqual(floats.count, 4)
        XCTAssertEqual(floats[0], 0.0, accuracy: 0.0001)
        XCTAssertEqual(floats[1], 0.5, accuracy: 0.0001)
        XCTAssertEqual(floats[2], -0.5, accuracy: 0.0001)
        XCTAssertGreaterThan(floats[3], 0.999)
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
