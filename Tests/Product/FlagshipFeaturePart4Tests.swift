import CryptoKit
import UIKit
import XCTest

final class FlagshipFeaturePart4Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
    }

    func testV70CommunicationGuardSmartInfoParserAndVModeV3() throws {
        // 1. 情绪防冲动温度计（0ms 离线识别与礼貌减压零误报）
        let calm = CommunicationGuardEngine.analyzeEmotion("不好意思麻烦帮我看一下周报，谢谢！")
        XCTAssertEqual(calm.level, .calm)
        XCTAssertFalse(calm.shouldWarnInKeyboard)

        let heated = CommunicationGuardEngine.analyzeEmotion("我都说了几遍了？！你到底听不懂人话吗？？？真服了你！")
        XCTAssertTrue(heated.level >= .heated)
        XCTAssertTrue(heated.shouldWarnInKeyboard)
        XCTAssertFalse(heated.matchedTriggers.isEmpty)
        XCTAssertFalse(heated.quickCalmSuggestions.isEmpty)

        // 2. 防诈与交易避坑雷达（9 类高频套路命中 + 正常会议通知零误报）
        let normalMeeting = CommunicationGuardEngine.analyzeScam("明天下午3点腾讯会议讨论架构评审，请准时参加")
        XCTAssertEqual(normalMeeting.level, .safe)
        XCTAssertFalse(normalMeeting.isRisky)

        let highScam = CommunicationGuardEngine.analyzeScam(
            "您的微信百万保障今日到期将自动扣费，请立即打开腾讯会议开启屏幕共享，并把短信验证码发我办理关闭。"
        )
        XCTAssertEqual(highScam.level, .highRisk)
        XCTAssertTrue(highScam.isRisky)
        XCTAssertGreaterThanOrEqual(highScam.hits.count, 3)

        let cautionScam = CommunicationGuardEngine.analyzeScam("房子很抢手，请先交押金500元锁定房源")
        XCTAssertEqual(cautionScam.level, .caution)
        XCTAssertTrue(cautionScam.isRisky)

        // 3. 万能收件地址 / 企业开票抬头 / 会议日程分字段拆解
        let addr = SmartInfoParser.parse("张三 138-1234-5678 山东省临沂市兰山区北京路88号科技大厦1201室")
        XCTAssertEqual(addr?.kind, .shippingAddress)
        XCTAssertEqual(addr?.fields.first(where: { $0.id == "name" })?.value, "张三")
        XCTAssertEqual(addr?.fields.first(where: { $0.id == "phone" })?.value, "13812345678")
        XCTAssertTrue(addr?.fields.first(where: { $0.id == "address" })?.value.contains("山东省临沂市") == true)

        let invoice = SmartInfoParser.parse(
            "抬头：灵犀智能科技有限公司\n税号：91371300MA3ABCD12X\n开户行：招商银行北京望京支行\n账号：110928374610901"
        )
        XCTAssertEqual(invoice?.kind, .corporateInvoice)
        XCTAssertEqual(invoice?.fields.first(where: { $0.id == "company" })?.value, "灵犀智能科技有限公司")
        XCTAssertEqual(invoice?.fields.first(where: { $0.id == "taxId" })?.value, "91371300MA3ABCD12X")
        XCTAssertEqual(invoice?.fields.first(where: { $0.id == "bankName" })?.value, "招商银行北京望京支行")
        XCTAssertEqual(invoice?.fields.first(where: { $0.id == "bankAccount" })?.value, "110928374610901")

        let meeting = SmartInfoParser.parse("明天下午14:30 腾讯会议号：888-123-456 入会密码：6688")
        XCTAssertEqual(meeting?.kind, .meetingSchedule)
        XCTAssertEqual(meeting?.fields.first(where: { $0.id == "meetingId" })?.value, "888-123-456")
        XCTAssertEqual(meeting?.fields.first(where: { $0.id == "passcode" })?.value, "6688")

        XCTAssertNil(SmartInfoParser.parse("今晚吃啥"))

        // 4. VModeToolEngine v3 全民生活速算（AA 分摊 / 折扣立省 / BMI / 日期倒计时）
        XCTAssertTrue(VModeToolEngine.isRecognizedQuery("aa368/4"))
        let aa = VModeToolEngine.candidates(forBody: "aa368/4")
        XCTAssertTrue(aa.first?.contains("92") == true)
        XCTAssertTrue(aa.first?.contains("4人") == true)

        XCTAssertTrue(VModeToolEngine.isRecognizedQuery("299z85"))
        let disc = VModeToolEngine.candidates(forBody: "299z85")
        XCTAssertTrue(disc.first?.contains("254.15") == true)
        XCTAssertTrue(disc.first?.contains("44.85") == true)

        XCTAssertTrue(VModeToolEngine.isRecognizedQuery("bmi175/68"))
        let bmi = VModeToolEngine.candidates(forBody: "bmi175/68")
        XCTAssertTrue(bmi.first?.contains("22.2") == true)
        XCTAssertTrue(bmi.first?.contains("正常标准") == true)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let baseDate = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 12)))
        XCTAssertTrue(VModeToolEngine.isRecognizedQuery("2026-12-07"))
        let countdown = VModeToolEngine.candidates(forBody: "2026-12-07", now: baseDate)
        XCTAssertEqual(countdown.first, "距 2026-12-07 还有 10 天")

        // 5. AIClient.mergeSystem 富文本 Markdown 通道与聊天纯文本通道精准分流
        let cfg = AIConfig()
        let plainSys = AIClient.mergeSystem(base: "你是助手", userPrompt: "你好", config: cfg, allowMarkdown: false)
        XCTAssertTrue(plainSys.contains(AITextSanitizer.plainTextOutputRule))
        XCTAssertFalse(plainSys.contains(AITextSanitizer.richMarkdownOutputRule))

        let richSys = AIClient.mergeSystem(base: "你是助手", userPrompt: "写段Swift代码", config: cfg, allowMarkdown: true)
        XCTAssertTrue(richSys.contains(AITextSanitizer.richMarkdownOutputRule))
        XCTAssertFalse(richSys.contains(AITextSanitizer.plainTextOutputRule))

        // 6. 扩容后 EmojiCatalog 高频中文词推荐命中
        XCTAssertFalse(EmojiCatalog.recommendForTopCandidate("辛苦了").isEmpty)
        XCTAssertFalse(EmojiCatalog.recommendForTopCandidate("暴富").isEmpty)
        XCTAssertFalse(EmojiCatalog.recommendForTopCandidate("火锅").isEmpty)
        XCTAssertFalse(EmojiCatalog.recommendForTopCandidate("绝绝子").isEmpty)
    }

    func testV71MassMarketFlagshipFeatures() throws {
        // 1. 分享链接去追踪与账号防暴露净链器（B 站 / 小红书 / 淘宝口令）
        let bili = LinkPrivacyCleaner.clean(
            "【超神技巧】https://www.bilibili.com/video/BV1xx411c7mD/?spm_id_from=333.1007&vd_source=secretuid123&p=2 复制打开哔哩哔哩"
        )
        XCTAssertTrue(bili.hasChanges)
        XCTAssertTrue(bili.hasIdentityLeakRisk)
        XCTAssertTrue(bili.removedIdentityLeakParams.contains("vd_source"))
        XCTAssertTrue(bili.strippedShareNoise)
        XCTAssertEqual(bili.extractedCleanURL, "https://www.bilibili.com/video/BV1xx411c7mD/?p=2")

        let xhs = LinkPrivacyCleaner.clean(
            "https://www.xiaohongshu.com/discovery/item/66abc123?xsec_token=keepMe&appuid=leak999&xhsshare=CopyLink"
        )
        XCTAssertTrue(xhs.hasIdentityLeakRisk)
        XCTAssertTrue(xhs.extractedCleanURL?.contains("xsec_token=keepMe") == true)
        XCTAssertFalse(xhs.extractedCleanURL?.contains("appuid") == true)

        // 2. 草稿防丢黑匣子（隐私边界 + 12 分钟续写原地更新 + 24 小时过期）
        let longDraft = "今天开会同步了三件事，第一是下周上线前把回归用例跑完，第二是整理客户报价单。"
        XCTAssertTrue(DraftRecoveryStore.shouldCapture(longDraft, isSecureField: false, isIncognito: false, enabled: true))
        XCTAssertFalse(DraftRecoveryStore.shouldCapture(longDraft, isSecureField: true, isIncognito: false, enabled: true))
        XCTAssertFalse(DraftRecoveryStore.shouldCapture(longDraft, isSecureField: false, isIncognito: true, enabled: true))
        XCTAssertFalse(DraftRecoveryStore.shouldCapture("好的收到", isSecureField: false, isIncognito: false, enabled: true))

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let m1 = DraftRecoveryStore.merge(draft: longDraft, into: [], now: t0)
        XCTAssertEqual(m1.count, 1)
        let extendedDraft = longDraft + "第三是周四晚上一起复盘。"
        let m2 = DraftRecoveryStore.merge(draft: extendedDraft, into: m1, now: t0.addingTimeInterval(120))
        XCTAssertEqual(m2.count, 1)
        XCTAssertEqual(m2[0].text, extendedDraft)
        let expired = DraftRecoveryStore.prune(m2, now: t0.addingTimeInterval(25 * 3600))
        XCTAssertTrue(expired.isEmpty)

        // 3. 个人速填名片夹智能建卡 + v 模式秒调（vdz / vkp / vshuihao）
        let card = try XCTUnwrap(PersonalFillCardStore.buildCardFromRawText(
            "抬头：灵犀科技有限公司\n税号：91371300MA3ABCD12X\n开户行：招商银行望京支行\n账号：110928374610901"
        ))
        XCTAssertEqual(card.kind, .invoice)
        let kpCandidates = PersonalFillCardStore.vModeCandidates(forBody: "shuihao", cards: [card])
        XCTAssertEqual(kpCandidates.first, "91371300MA3ABCD12X")

        // 4. 发帖防限流 / 广告法违禁词 0ms 检测与一键合规平替
        let post = "这款面霜全网第一、100%有效还能根治敏感肌，想要直接加微信私聊转账！"
        let report = OfflineTextLinter.analyze(post)
        XCTAssertGreaterThanOrEqual(report.platformRiskCount, 4)
        XCTAssertTrue(report.hasPlatformRisks)
        XCTAssertFalse(report.platformSafeText.contains("全网第一"))
        XCTAssertFalse(report.platformSafeText.contains("加微信"))
        XCTAssertTrue(report.platformSafeText.contains("口碑前列"))
        XCTAssertTrue(report.platformSafeText.contains("站内私信"))

        // 5. 离线高情商话术口袋覆盖全 6 类场景
        XCTAssertGreaterThanOrEqual(SocialScriptBank.all.count, 50)
        for cat in SocialScriptCategory.allCases {
            XCTAssertFalse(SocialScriptBank.filter(category: cat).isEmpty)
        }
        XCTAssertFalse(SocialScriptBank.filter(query: "借钱").isEmpty)

        // 6. 选区原地包裹与大小写轮换
        XCTAssertEqual(SelectionTextTransform.wrapBookTitle.apply(to: "灵犀输入法"), "《灵犀输入法》")
        XCTAssertEqual(SelectionTextTransform.wrapBookTitle.apply(to: "《灵犀输入法》"), "灵犀输入法")
        XCTAssertEqual(SelectionTextTransform.cycleCase.apply(to: "hello world"), "Hello World")
        XCTAssertEqual(SelectionTextTransform.cycleCase.apply(to: "Hello World"), "HELLO WORLD")
        XCTAssertEqual(SelectionTextTransform.cycleCase.apply(to: "HELLO WORLD"), "hello world")

        // 7. VModeToolEngine v4（房贷月供 / 月薪换时薪 / 多币种速估 / 随机强密码）
        XCTAssertTrue(VModeToolEngine.isRecognizedQuery("dk100/30/3.5"))
        let loan = VModeToolEngine.candidates(forBody: "dk100/30/3.5")
        XCTAssertTrue(loan.first?.contains("4490.45") == true)

        XCTAssertTrue(VModeToolEngine.isRecognizedQuery("sx15000"))
        let salary = VModeToolEngine.candidates(forBody: "sx15000")
        XCTAssertTrue(salary.first?.contains("86.2") == true)

        XCTAssertTrue(VModeToolEngine.isRecognizedQuery("100usd"))
        let fx = VModeToolEngine.candidates(forBody: "100usd")
        XCTAssertTrue(fx.first?.contains("725") == true)

        XCTAssertTrue(VModeToolEngine.isPasswordQuery("pw16"))
        let pwds = VModeToolEngine.candidates(forBody: "pw16")
        XCTAssertEqual(pwds.first?.count, 16)

        // 8. 验证码 15 分钟阅后即焚（保留置顶与非验证码，清理超时未置顶验证码）
        let oldOTP = ClipboardItem(text: "您的验证码为 482910", createdAt: t0.addingTimeInterval(-1200), isPinned: false)
        let pinnedOTP = ClipboardItem(text: "您的验证码为 998877", createdAt: t0.addingTimeInterval(-1200), isPinned: true)
        let normalNote = ClipboardItem(text: "周四下午项目复盘", createdAt: t0.addingTimeInterval(-3600), isPinned: false)
        let afterPrune = ClipboardStore.pruneExpiredOTPs([oldOTP, pinnedOTP, normalNote], enabled: true, now: t0)
        XCTAssertEqual(afterPrune.count, 2)
        XCTAssertFalse(afterPrune.contains(where: { $0.id == oldOTP.id }))

        // 9. 长辈大字关怀模式一键切换与原配置无损快照还原 + /cleanurl /checkpost 斜杠宏
        var settings = LingxiSettings()
        settings.candidateFontSize = 16.5
        settings.candidateBarHeight = 50
        settings.setElderCareMode(true)
        XCTAssertTrue(settings.elderCareModeEnabled)
        XCTAssertEqual(settings.candidateFontSize, 22)
        XCTAssertEqual(settings.candidateBarHeight, 60)
        settings.setElderCareMode(false)
        XCTAssertFalse(settings.elderCareModeEnabled)
        XCTAssertEqual(settings.candidateFontSize, 16.5)
        XCTAssertEqual(settings.candidateBarHeight, 50)

        let cleanCmd = InlineAICommandDetector.detect(in: "https://www.bilibili.com/video/BV1xx/?vd_source=123 /cleanurl")
        XCTAssertEqual(cleanCmd?.offlineMacro, .cleanURL)
        let postCmd = InlineAICommandDetector.detect(in: "这款面霜全网第一加微信 /checkpost")
        XCTAssertEqual(postCmd?.offlineMacro, .platformSafe)
    }

    func testV72AICognitiveMemoryDBAndAutopilot() throws {
        // 1. 独立临时 SQLite 认知学习数据库初始化、写入行为观察、模糊音统计、词汇共鸣、长期记忆 CRUD 与防敏感过滤
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi_cog_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("ai_cognitive_memory.sqlite")
        let db = AICognitiveMemoryDB(url: dbURL)

        let nightDate = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 23, minute: 15)))
        for _ in 0..<4 {
            db.recordTypingObservation(TypingObservationSample(
                charsCommitted: 24,
                wordsCommitted: 10,
                backspaceCount: 4,
                typoFixHits: 2,
                englishMixWords: 3,
                digitMixCount: 2,
                emojiPickCount: 1,
                bracketPairCount: 1,
                longDraftCount: 1,
                fuzzyConfusionKey: "in_ing"
            ), now: nightDate)
        }
        db.recordVocabLearning(word: "接口联调", pinyin: "jie'kou'lian'tiao")
        db.recordVocabLearning(word: "接口联调", pinyin: "jie'kou'lian'tiao")
        db.recordVocabLearning(word: "13812345678", pinyin: "") // 敏感手机号必须被拦截
        db.recordAIInteraction(featureTag: "polish", scene: "bossClient", outcome: "copied")

        let stats = db.loadStats()
        XCTAssertEqual(stats.totalObservations, 4)
        XCTAssertEqual(stats.totalCharsObserved, 96)
        XCTAssertEqual(stats.fuzzyConfusionCounts["in_ing"], 4)
        XCTAssertEqual(stats.vocabCount, 1, "敏感手机号不得写入词汇学习库")
        XCTAssertEqual(stats.interactionCount, 1)
        XCTAssertGreaterThan(stats.nightSessionRatio, 0.9)

        let topVocab = db.fetchTopVocab(limit: 10)
        XCTAssertEqual(topVocab.first?.word, "接口联调")
        XCTAssertEqual(topVocab.first?.domain, "研发技术")
        XCTAssertEqual(topVocab.first?.learnCount, 2)

        // 2. AI 全权托管本地引擎：自动开启核心功能 + 中英混输盘古空格 + 模糊音 in/ing + 写入透明审计日志与记忆
        var settings = LingxiSettings()
        XCTAssertEqual(settings.aiAutopilotMode, .suggest, "新用户默认给出建议，自动修改需明确选择")
        settings.aiAutopilotMode = .fullAutopilot
        settings.typoCorrectionEnabled = false
        settings.panguSpaceLetters = false
        settings.panguSpaceDigits = false
        settings.draftRecoveryEnabled = false
        settings.fuzzy.inIng = false
        settings.incognitoModeEnabled = false

        let outcome = AIAutopilotController.evaluateAndApplyLocal(
            settings: &settings,
            db: db,
            habitProfile: UserTypingHabitProfile(),
            topUserWords: ["发版回归", "需求评审"]
        )
        XCTAssertGreaterThanOrEqual(outcome.appliedCount, 5)
        XCTAssertTrue(settings.typoCorrectionEnabled)
        XCTAssertTrue(settings.panguSpaceLetters)
        XCTAssertTrue(settings.panguSpaceDigits)
        XCTAssertTrue(settings.draftRecoveryEnabled)
        XCTAssertTrue(settings.fuzzy.inIng, "in/ing 混淆 >= 3 次后 AI 必须自动开启模糊音 in↔ing")
        XCTAssertFalse(settings.incognitoModeEnabled, "AI 严禁触碰隐私红线开关")

        // 3. 决策审计日志与 1 键撤回
        let decisions = db.fetchDecisions(limit: 30)
        let inIngDecision = try XCTUnwrap(decisions.first(where: { $0.settingKey == "fuzzy.inIng" }))
        XCTAssertEqual(inIngDecision.oldValue, "关")
        XCTAssertEqual(inIngDecision.newValue, "开")
        XCTAssertFalse(inIngDecision.reverted)
        XCTAssertTrue(AIAutopilotController.revertDecision(inIngDecision, in: &settings, db: db))
        XCTAssertFalse(settings.fuzzy.inIng, "撤回后必须精确恢复原开关值")
        XCTAssertTrue(db.fetchDecisions(limit: 30).first(where: { $0.id == inIngDecision.id })?.reverted == true)

        // 4. 大模型 JSON 深度托管解析（仅白名单生效，拒绝越权隐私键）+ Prompt 记忆注入 + JSON 导出与清空
        let llmJSON = """
        ```json
        {
          "persona_digest": "偏爱中英混输的研发工程师，注重简洁直给的职场表达。",
          "summary": "已为你开启英文句首大写并沉淀 2 条专属记忆。",
          "memories": [
            {"category": "表达习惯", "key": "llm_direct", "content": "汇报沟通习惯先给结论再列要点", "confidence": 0.92}
          ],
          "setting_changes": [
            {"key": "autoCapitalizeEnglish", "value": false, "reason": "代码与技术缩写场景不强制首字母大写"},
            {"key": "incognitoModeEnabled", "value": true, "reason": "非法越权键应被严格忽略"}
          ]
        }
        ```
        """
        settings.autoCapitalizeEnglish = true
        let llmOutcome = AIAutopilotController.applyParsedLLMJSON(llmJSON, settings: &settings, db: db)
        XCTAssertTrue(llmOutcome.usedLLM)
        XCTAssertFalse(settings.autoCapitalizeEnglish, "白名单内合法决策应自动生效")
        XCTAssertFalse(settings.incognitoModeEnabled, "非白名单隐私键必须被忽略")

        let promptBlock = db.promptContextBlock(limit: 10)
        XCTAssertTrue(promptBlock.contains("偏爱中英混输的研发工程师"))
        XCTAssertTrue(promptBlock.contains("汇报沟通习惯先给结论再列要点"))

        let mems = db.fetchMemories(limit: 20)
        let directMem = try XCTUnwrap(mems.first(where: { $0.memoryKey == "llm_direct" }))
        db.togglePinMemory(id: directMem.id)
        XCTAssertTrue(db.fetchMemories(limit: 20).first(where: { $0.id == directMem.id })?.isPinned == true)
        XCTAssertNotNil(db.exportJSONSummary())

        // 5. LingxiSettings.aiAutopilotMode 旧版 JSON 向后兼容解码
        let legacyDecoded = try JSONDecoder().decode(LingxiSettings.self, from: Data("{\"keySoundEnabled\":false}".utf8))
        XCTAssertEqual(legacyDecoded.aiAutopilotMode, .suggest)
        let explicitAutopilot = try JSONDecoder().decode(LingxiSettings.self, from: Data("{\"aiAutopilotMode\":\"full_autopilot\"}".utf8))
        XCTAssertEqual(explicitAutopilot.aiAutopilotMode, .fullAutopilot, "已经保存的用户选择必须保留")

        db.clearAllData()
        XCTAssertEqual(db.loadStats().memoryCount, 0)
        XCTAssertEqual(db.loadStats().totalObservations, 0)
    }
}
