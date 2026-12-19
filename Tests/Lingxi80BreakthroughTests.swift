import XCTest

final class Lingxi80BreakthroughTests: XCTestCase {
    func testAmbientContextRecallMatchesNaturalChinesePromptsAndObeysPrivacy() {
        let homeCard = PersonalFillCard(
            title: "家庭收件",
            kind: .homeAddress,
            fields: [
                .init(label: "姓名", value: "张三"),
                .init(label: "手机", value: "13800138000"),
                .init(label: "地址", value: "上海市浦东新区世纪大道100号")
            ]
        )
        let invoiceCard = PersonalFillCard(
            title: "公司开票",
            kind: .invoice,
            fields: [
                .init(label: "抬头", value: "灵犀科技有限公司"),
                .init(label: "税号", value: "91310000MA1K88888X")
            ]
        )

        let addrHits = AmbientContextRecallEngine.recallForBeforeCursor(
            "帮我寄一下，我地址是",
            cards: [homeCard, invoiceCard],
            isIncognito: false,
            isSecureField: false
        )
        XCTAssertTrue(addrHits.contains(where: { $0.text == "上海市浦东新区世纪大道100号" }))

        let taxHits = AmbientContextRecallEngine.recallForBeforeCursor(
            "公司税号：",
            cards: [homeCard, invoiceCard],
            isIncognito: false,
            isSecureField: false
        )
        XCTAssertEqual(taxHits.first?.text, "91310000MA1K88888X")

        XCTAssertTrue(AmbientContextRecallEngine.recallForBeforeCursor(
            "我地址是",
            cards: [homeCard],
            isIncognito: true,
            isSecureField: false
        ).isEmpty)
        XCTAssertTrue(AmbientContextRecallEngine.recallForBeforeCursor(
            "我地址是",
            cards: [homeCard],
            isIncognito: false,
            isSecureField: true
        ).isEmpty)
    }

    func testAmbientRecallDefersCardLoadingUntilPersonalFillIntent() {
        let card = PersonalFillCard(
            title: "公司开票",
            kind: .invoice,
            fields: [.init(label: "税号", value: "TEST-TAX-ID")]
        )
        var reads = 0
        func loadCards() -> [PersonalFillCard] {
            reads += 1
            return [card]
        }

        _ = AmbientContextRecallEngine.recallForBeforeCursor(
            "明天上午开会", cards: loadCards(), isIncognito: false, isSecureField: false
        )
        XCTAssertEqual(reads, 0)

        let hits = AmbientContextRecallEngine.recallForBeforeCursor(
            "公司税号：", cards: loadCards(), isIncognito: false, isSecureField: false
        )
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(hits.first?.text, "TEST-TAX-ID")
    }

    func testAmbientRecallPrivacyGuardsDoNotLoadCards() {
        var reads = 0
        func loadCards() -> [PersonalFillCard] {
            reads += 1
            return []
        }

        _ = AmbientContextRecallEngine.recallForBeforeCursor(
            "我地址是", cards: loadCards(), isIncognito: true, isSecureField: false
        )
        _ = AmbientContextRecallEngine.recallForBeforeCursor(
            "我地址是", cards: loadCards(), isIncognito: false, isSecureField: true
        )

        XCTAssertEqual(reads, 0)
    }

    func testStealthNoteAndInlineToneMacrosDetectProperly() throws {
        let notePrefix = try XCTUnwrap(InlineAICommandDetector.detect(in: "/note 下周把反向键盘上线 #产品"))
        XCTAssertEqual(notePrefix.offlineMacro, .stealthNote)
        XCTAssertEqual(notePrefix.command, "下周把反向键盘上线 #产品")

        let noteSuffix = try XCTUnwrap(InlineAICommandDetector.detect(in: "记住买咖啡 /note"))
        XCTAssertEqual(noteSuffix.offlineMacro, .stealthNote)
        XCTAssertEqual(noteSuffix.command, "记住买咖啡")

        let soft = try XCTUnwrap(InlineAICommandDetector.detect(in: "明天三点不行 /soft"))
        XCTAssertNil(soft.offlineMacro)
        XCTAssertEqual(soft.triggerPrefix, "/soft")

        let sharp = try XCTUnwrap(InlineAICommandDetector.detect(in: "/sharp 我觉得这件事可能不太行"))
        XCTAssertNil(sharp.offlineMacro)
        XCTAssertEqual(sharp.triggerPrefix, "/sharp")

        // 暗道闪念写入测试数据库并验证无痕/敏感信息拦截
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-stealth-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL) }
        let db = AICognitiveMemoryDB(url: dbURL)

        XCTAssertNil(AmbientContextRecallEngine.captureStealthNote("机密内容", isIncognito: true, isSecureField: false, db: db))
        XCTAssertNil(AmbientContextRecallEngine.captureStealthNote("我的手机号13812345678", isIncognito: false, isSecureField: false, db: db))
        let saved = AmbientContextRecallEngine.captureStealthNote("设计 [[灵犀8.0]] 闪念入口 #产品", isIncognito: false, isSecureField: false, db: db)
        XCTAssertNotNil(saved)
        XCTAssertEqual(saved?.folder, .inbox)
        XCTAssertTrue(saved?.tags.contains("产品") == true)
    }

    func testNegativeCorrectionImmunityPenalizesPersistsAndHeals() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-immunity-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let lex = UserLexicon(databaseURL: url)
        let rec = try XCTUnwrap(lex.learn(word: "误触词", py: "wu'chu'ci"))
        XCTAssertEqual(lex.rejectionPenalty(word: "误触词", py: "wu'chu'ci"), 0.0)

        lex.undoLearn(rec)
        XCTAssertTrue(lex.hasNegativePenalties)
        let pen1 = lex.rejectionPenalty(word: "误触词", py: "wu'chu'ci")
        XCTAssertGreaterThanOrEqual(pen1, 1.5)

        // 重开库后免疫记录仍然生效
        let reopened = UserLexicon(databaseURL: url)
        XCTAssertGreaterThanOrEqual(reopened.rejectionPenalty(word: "误触词", py: "wu'chu'ci"), 1.5)

        // 用户主动再次选中该词后，免疫惩罚平滑解除
        _ = reopened.learn(word: "误触词", py: "wu'chu'ci")
        XCTAssertEqual(reopened.rejectionPenalty(word: "误触词", py: "wu'chu'ci"), 0.0)
    }

    func testSemanticPrivacyShield20AndGlassBoxAuditTrail() {
        let input = "请联系张总，电话13812345678，邮箱boss@acme.com，服务器10.20.30.40。"
        let res = AIPrivacyShield.sanitize(input, customTerms: ["张总"], style: .semanticAlias)
        XCTAssertTrue(res.hasRedactions)
        XCTAssertFalse(res.sanitizedText.contains("张总"))
        XCTAssertFalse(res.sanitizedText.contains("13812345678"))
        XCTAssertFalse(res.sanitizedText.contains("boss@acme.com"))
        XCTAssertTrue(res.sanitizedText.contains("实体甲"))
        XCTAssertTrue(res.sanitizedText.contains("13900000001"))
        XCTAssertTrue(res.sanitizedText.contains("contact1@example.invalid"))

        // 逐字符切分流式还原：验证语义替身无闪烁完整还原
        var restorer = AIPrivacyShield.StreamingRestoreBuffer(mapping: res.mapping)
        var restored = ""
        for ch in res.sanitizedText {
            restored += restorer.push(String(ch))
        }
        restored += restorer.finish()
        XCTAssertEqual(restored, input)

        // 玻璃盒出网审计墙验证
        OutboundPrivacyAuditTrail.clear()
        OutboundPrivacyAuditTrail.record(
            endpointURL: "https://api.deepseek.com/v1",
            featureTag: "polish",
            shieldEnabled: true,
            redactedCategories: ["手机号", "自定义隐私词"],
            sanitizedText: res.sanitizedText,
            isIncognito: false
        )
        OutboundPrivacyAuditTrail.record(
            endpointURL: "https://api.deepseek.com/v1",
            featureTag: "polish",
            shieldEnabled: true,
            redactedCategories: ["手机号"],
            sanitizedText: "hidden",
            isIncognito: true
        )
        let entries = OutboundPrivacyAuditTrail.recent(limit: 5)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].sanitizedPreview, "[无痕模式已隐藏文本预览]")
        XCTAssertEqual(entries[1].host, "api.deepseek.com")
        XCTAssertEqual(entries[1].redactedCount, 2)
        XCTAssertEqual(OutboundPrivacyAuditTrail.totalInterceptedRedactions, 3)
        OutboundPrivacyAuditTrail.clear()
    }

    func testReverseKeyboardEnvelopeAndZeroSecretRecipePack() throws {
        let secret = ClipboardRelayCrypto.generateChannelSecret()
        let itemId = ClipboardRelayCrypto.generateItemId()
        let expiresAt = Int(Date().timeIntervalSince1970) + 600
        let wrapped = ReverseKeyboardEnvelope.wrap("从电脑机械键盘直接发给 iPhone 光标")
        let sealed = try ClipboardRelayCrypto.seal(wrapped, secret: secret, itemId: itemId, senderDevice: "反向键盘", expiresAt: expiresAt)
        XCTAssertTrue(sealed.hasPrefix(ClipboardRelayCrypto.prefix))
        let opened = try XCTUnwrap(ClipboardRelayCrypto.openForImport(sealed, secret: secret, itemId: itemId, senderDevice: "反向键盘", expiresAt: expiresAt))
        let unwrapped = ReverseKeyboardEnvelope.unwrap(opened)
        XCTAssertTrue(unwrapped.isReverseKeyboard)
        XCTAssertEqual(unwrapped.text, "从电脑机械键盘直接发给 iPhone 光标")

        // .lingxipack 导出零密钥、拒绝带 Key 的外部包、导入不破坏原有 AI 服务
        var settings = LingxiSettings()
        var theme = ThemeCustomization()
        theme.customBackgroundFileName = "private_bg.jpg"
        var aiConfig = AIConfig()
        aiConfig.openAIAPIKey = "sk-supersecret1234567890abcdef"
        aiConfig.customPrompts = [
            CustomAIPromptTemplate(
                title: "技术评审",
                instruction: "请评审这段代码，联系13812345678",
                route: AIRoute(serviceID: "private-svc", model: "gpt-4o")
            )
        ]

        let exported = LingxiRecipePack.exportFromCurrent(
            name: "我的开发配方",
            tagline: "测试配方",
            settings: settings,
            theme: theme,
            aiConfig: aiConfig
        )
        let data = try XCTUnwrap(exported.encodeJSON())
        let jsonString = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(jsonString.contains("sk-supersecret"))
        XCTAssertFalse(jsonString.contains("private_bg.jpg"))
        XCTAssertFalse(jsonString.contains("private-svc"))
        XCTAssertFalse(jsonString.contains("13812345678"))

        let decoded = try XCTUnwrap(LingxiRecipePack.decodeJSON(data))
        XCTAssertEqual(decoded.name, "我的开发配方")

        let tainted = Data("{\"format\":\"LINGXI-RECIPE-PACK-V1\",\"name\":\"bad\",\"tagline\":\"sk-1234567890abcdefghij\"}".utf8)
        XCTAssertNil(LingxiRecipePack.decodeJSON(tainted))
        XCTAssertEqual(LingxiRecipePack.validateJSON(tainted), .failure(.containsSecretKey))
        XCTAssertEqual(LingxiRecipePack.validateJSON(Data("not-json".utf8)), .failure(.invalidFormat))
        XCTAssertEqual(LingxiRecipePack.validateJSON(Data(repeating: 0x20, count: 260 * 1024)), .failure(.payloadTooLarge))

        let elderRecipe = try XCTUnwrap(LingxiRecipePack.curatedRecipes.first { $0.id == "curated_elder_care" })
        let devRecipe = try XCTUnwrap(LingxiRecipePack.curatedRecipes.first { $0.id == "curated_developer" })
        var targetAI = AIConfig()
        targetAI.openAIAPIKey = "sk-user-owned-key-1234567890"
        _ = elderRecipe.apply(to: &settings, theme: &theme, aiConfig: &targetAI)
        XCTAssertTrue(settings.elderCareModeEnabled)
        let added = devRecipe.apply(to: &settings, theme: &theme, aiConfig: &targetAI)
        XCTAssertEqual(added, 2)
        XCTAssertFalse(settings.elderCareModeEnabled)
        XCTAssertEqual(settings.inputScheme, .xiaohe)
        XCTAssertEqual(targetAI.openAIAPIKey, "sk-user-owned-key-1234567890")
        XCTAssertTrue(devRecipe.featureTags.contains("独立数字行"))
    }

    func testClipboardItemReverseKeyboardTagAndAIConfigMaskingStyleCompatibility() throws {
        // 旧版剪贴板 JSON 不含 sourceTag 字段时应无损解码
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "text": "普通剪贴板文本",
          "createdAt": 0,
          "isPinned": false,
          "category": "text"
        }
        """
        let legacyItem = try JSONDecoder().decode(ClipboardItem.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacyItem.isReverseKeyboard)
        XCTAssertNil(legacyItem.sourceTag)

        let kbItem = ClipboardItem(text: "来自电脑机械键盘", sourceTag: ClipboardItem.reverseKeyboardSourceTag)
        let kbRoundTrip = try JSONDecoder().decode(ClipboardItem.self, from: try JSONEncoder().encode(kbItem))
        XCTAssertTrue(kbRoundTrip.isReverseKeyboard)
        XCTAssertEqual(kbRoundTrip.sourceTag, ClipboardItem.reverseKeyboardSourceTag)

        // AIConfig 旧版 JSON 默认自动升级到语义替身 2.0，且显式选择经典占位符可持久化往返
        let legacyAI = try JSONDecoder().decode(AIConfig.self, from: Data("{\"privacyShieldEnabled\":true}".utf8))
        XCTAssertEqual(legacyAI.privacyMaskingStyle, .semanticAlias)
        var customAI = AIConfig()
        customAI.privacyMaskingStyle = .placeholder
        let aiRoundTrip = try JSONDecoder().decode(AIConfig.self, from: try JSONEncoder().encode(customAI))
        XCTAssertEqual(aiRoundTrip.privacyMaskingStyle, .placeholder)

        let semanticPrompt = AIPrivacyShield.systemConstraint(style: .semanticAlias, mapping: ["实体甲": "张总"])
        XCTAssertTrue(semanticPrompt.contains("实体甲"))
        let placeholderPrompt = AIPrivacyShield.systemConstraint(style: .placeholder, mapping: ["[PRIV_1]": "张总"])
        XCTAssertTrue(placeholderPrompt.contains("[PHONE_n]"))
    }

    func testTouchDriftInsightAnalyzesEmptyLearningAndCalibratedProfiles() {
        let empty = TouchDriftInsight.analyze(TouchCalibrationProfile())
        XCTAssertEqual(empty.totalSamples, 0)
        XCTAssertEqual(empty.calibratedKeyCount, 0)
        XCTAssertTrue(empty.topDriftedKeys.isEmpty)

        var profile = TouchCalibrationProfile()
        profile.perKey["e"] = KeyTouchOffsetStat(count: 20, avgDX: 3.6, avgDY: 1.8)
        profile.perKey["t"] = KeyTouchOffsetStat(count: 12, avgDX: 1.5, avgDY: 0.4)
        profile.perKey["a"] = KeyTouchOffsetStat(count: 3, avgDX: -4.0, avgDY: 0.0) // 未满 5 次不计入已校准

        let insight = TouchDriftInsight.analyze(profile)
        XCTAssertEqual(insight.totalSamples, 35)
        XCTAssertEqual(insight.calibratedKeyCount, 2)
        XCTAssertEqual(insight.topDriftedKeys.first?.key, "e")
        XCTAssertEqual(insight.topDriftedKeys.first?.arrowSymbol, "↘")
        XCTAssertEqual(insight.topDriftedKeys.last?.arrowSymbol, "→")
        XCTAssertTrue(insight.dominantBiasSummary.contains("偏右"))
    }
}
