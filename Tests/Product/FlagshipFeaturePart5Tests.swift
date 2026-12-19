import CryptoKit
import UIKit
import XCTest

final class FlagshipFeaturePart5Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
    }

    func testV73ObsidianSelfLearningMemoryVaultAndGraphRAG() throws {
        // 1. 解析 Obsidian [[双向链接]]（含别名与章节锚点）与 #标签
        let md = """
        # 主标题不应被识别为标签
        平时给老板发汇报时遵循 [[职场汇报原则|结论先行]]，并结合 [[研发工作流#发版阶段]] 输出要点。
        #表达习惯 #职场沟通
        """
        XCTAssertEqual(ObsidianMemoryVaultEngine.parseWikilinks(in: md), ["职场汇报原则", "研发工作流"])
        XCTAssertEqual(ObsidianMemoryVaultEngine.parseHashtags(in: md), ["表达习惯", "职场沟通"])

        // 2. 独立临时 SQLite 图谱双链建库 + 出链/反链 + 2-Hop Graph-RAG 按需召回 + 记忆强化
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi_obs_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let db = AICognitiveMemoryDB(url: tmpDir.appendingPathComponent("obsidian_vault.sqlite"))

        db.upsertVaultNote(ObsidianVaultNote(
            title: "职场汇报原则",
            folder: .persona,
            summary: "给老板汇报务必先说结论，再列 3 条数据支撑，不用感叹号",
            bodyMarkdown: "汇报遵循结论先行，衔接 [[研发发版节奏]]。 #职场 #汇报",
            tags: ["职场", "汇报"],
            strength: 0.85,
            source: "ai_llm"
        ))
        db.upsertVaultNote(ObsidianVaultNote(
            title: "研发发版节奏",
            folder: .wiki,
            summary: "每周四晚回归测试并整理发版变更清单",
            bodyMarkdown: "核心工作节奏：周四晚回归，关联 [[职场汇报原则]]。 #研发",
            tags: ["研发"],
            strength: 0.78,
            source: "ai_llm"
        ))
        db.upsertVaultNote(ObsidianVaultNote(
            title: "周末露营清单",
            folder: .wiki,
            summary: "帐篷与手冲咖啡器材",
            bodyMarkdown: "户外休闲装备记录 #生活",
            tags: ["生活"],
            strength: 0.60,
            source: "user_manual"
        ))

        let outEdges = db.fetchOutlinks(forSlug: "职场汇报原则")
        let backEdges = db.fetchBacklinks(forSlug: "研发发版节奏")
        XCTAssertTrue(outEdges.contains(where: { $0.toSlug == "研发发版节奏" }))
        XCTAssertTrue(backEdges.contains(where: { $0.fromSlug == "职场汇报原则" }))

        // 查询「给老板写周报」应直接命中 [[职场汇报原则]] 并经 1-Hop 图谱召回 [[研发发版节奏]]，排在无关的 [[周末露营清单]] 前面
        let recalled = ObsidianMemoryVaultEngine.recallGraphNotes(
            query: "帮我给老板写本周工作汇报",
            scene: "老板客户",
            db: db,
            limit: 3,
            reinforce: false
        )
        XCTAssertEqual(recalled.first?.note.title, "职场汇报原则")
        XCTAssertTrue(recalled.prefix(2).contains(where: { $0.note.title == "研发发版节奏" }))
        let ctxBlock = ObsidianMemoryVaultEngine.recallPromptContextBlock(query: "给老板写汇报", scene: "老板客户", db: db, limit: 3)
        XCTAssertTrue(ctxBlock.contains("[[职场汇报原则]]"))

        // 3. 用用户 API 提炼结果 JSON 解析（新增双链原子笔记 + 重复合并重定向反链 + 安全白名单调优 + log.md 留痕 + 隐私脱敏）
        var settings = LingxiSettings()
        settings.aiAutopilotMode = .fullAutopilot
        settings.panguSpaceLetters = false
        settings.incognitoModeEnabled = false

        let apiJSON = """
        ```json
        {
          "persona_digest": "偏重效率与数据化表达的 iOS 研发负责人。",
          "summary": "提炼 1 篇双链笔记、合并 1 组重复节点并开启中英盘古空格。",
          "notes_to_upsert": [
            {
              "title": "极简回复美学",
              "folder": "persona",
              "summary": "杜绝官腔客套，保留关键数字与截止时间，手机 13812345678 应脱敏",
              "body_markdown": "所有回复保持干练，配合 [[职场汇报原则]] 使用。联系 13812345678 必须被脱敏。 #表达习惯",
              "tags": ["表达习惯"],
              "links": [{"to": "职场汇报原则", "relation": "prefers"}]
            }
          ],
          "notes_to_merge": [
            {
              "keep_title": "研发发版节奏",
              "drop_title": "周末露营清单",
              "merged_summary": "周四晚回归与周末复盘安排",
              "merged_body": "统一合并节奏记录，关联 [[职场汇报原则]]。"
            }
          ],
          "setting_changes": [
            {"key": "panguSpaceLetters", "value": true, "reason": "高频技术文档中英混输"},
            {"key": "incognitoModeEnabled", "value": true, "reason": "越权隐私键必须被拦截"}
          ]
        }
        ```
        """
        let outcome = ObsidianMemoryVaultEngine.applyConsolidationJSON(apiJSON, settings: &settings, db: db)
        XCTAssertTrue(outcome.usedLLM)
        XCTAssertEqual(outcome.upsertedNotesCount, 1)
        XCTAssertEqual(outcome.mergedNotesCount, 1)
        XCTAssertEqual(outcome.appliedSettingsCount, 1)
        XCTAssertTrue(settings.panguSpaceLetters)
        XCTAssertFalse(settings.incognitoModeEnabled, "越权隐私开关严禁被 API 修改")

        let aesthetics = try XCTUnwrap(db.fetchVaultNote(slug: "极简回复美学"))
        XCTAssertFalse(aesthetics.bodyMarkdown.contains("13812345678"), "笔记落库前必须经 AIPrivacyShield 脱敏敏感手机号")
        XCTAssertNil(db.fetchVaultNote(slug: "周末露营清单"), "被合并的旧笔记应已移除")
        XCTAssertFalse(db.fetchEvolutionLogs(limit: 20).isEmpty, "log.md 演化日志必须留痕")

        // 4. 真实 Obsidian YAML Frontmatter + 反向链接 + 整库 Markdown 导出校验
        let exportedVault = ObsidianMemoryVaultEngine.exportFullObsidianMarkdownVault(db: db)
        XCTAssertTrue(exportedVault.contains("title: \"极简回复美学\""))
        XCTAssertTrue(exportedVault.contains("## 反向链接 (Backlinks)"))
        XCTAssertTrue(exportedVault.contains("FILE: log.md"))

        // 5. Ebbinghaus 记忆强化与衰减单调性校验
        let now = Date()
        let fresh = ObsidianVaultNote(title: "新记忆", summary: "s", bodyMarkdown: "b", strength: 0.8, recallCount: 0, updatedAt: Int(now.timeIntervalSince1970))
        let stale = ObsidianVaultNote(title: "久远记忆", summary: "s", bodyMarkdown: "b", strength: 0.8, recallCount: 0, updatedAt: Int(now.addingTimeInterval(-60 * 86400).timeIntervalSince1970))
        XCTAssertGreaterThan(ObsidianMemoryVaultEngine.effectiveStrength(for: fresh, now: now), ObsidianMemoryVaultEngine.effectiveStrength(for: stale, now: now))
    }

    func testV74KeyboardStartupStabilityAndObsidianVocabLoop() throws {
        // 1. 键盘内置默认 8 项 AI 技能聚焦实用办公与表达，不含花哨套话模块
        let defaults = AIConfig.defaultKeyboardBuiltinActions
        XCTAssertEqual(defaults.count, 8)
        XCTAssertFalse(defaults.contains(.strategist))
        XCTAssertFalse(defaults.contains(.eqReply))
        XCTAssertFalse(defaults.contains(.xiaohongshu))
        XCTAssertTrue(defaults.contains(.polish))
        XCTAssertTrue(defaults.contains(.proofread))
        XCTAssertTrue(defaults.contains(.translateEn))

        // 2. 键盘主默认主题与 App 靛蓝设计语言统一且满足对比度要求
        let pure = KeyboardThemePreset.find(id: "lingxi_pure")
        let dark = KeyboardThemePreset.find(id: "midnight_geek")
        XCTAssertEqual(pure.accentFill.hex, "#2F5BFF")
        XCTAssertEqual(dark.accentFill.hex, "#5B82FF")
        XCTAssertGreaterThan(pure.accentFill.contrastRatio(with: pure.accentText), 4.5)

        // 3. 键盘快捷设置内嵌 AI 托管分段器标题完备
        XCTAssertEqual(AIAutopilotMode.allCases.count, 3)
        for mode in AIAutopilotMode.allCases {
            XCTAssertFalse(mode.shortBadge.isEmpty)
            XCTAssertFalse(mode.displayTitle.isEmpty)
        }

        // 4. 认知记忆库高频词条 -> UserLexicon 正向回流（单次偶然词与敏感手机号严禁回流）
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi_v74_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let db = AICognitiveMemoryDB(url: tmpDir.appendingPathComponent("v74_mem.sqlite"))

        // 高频确认 2 次的专业词应成功同步
        db.recordVocabLearning(word: "灵犀智脑", pinyin: "ling'xi'zhi'nao")
        db.recordVocabLearning(word: "灵犀智脑", pinyin: "ling'xi'zhi'nao")
        // 仅出现 1 次的偶然词不应同步
        db.recordVocabLearning(word: "偶然生词", pinyin: "ou'ran'sheng'ci")
        // 敏感手机号不应入库或回流
        db.recordVocabLearning(word: "13800138000", pinyin: "yi'san'ba")

        let lex = UserLexicon()
        lex.forget(word: "灵犀智脑", py: "ling'xi'zhi'nao")
        let synced = ObsidianMemoryVaultEngine.syncLearnedVocabToUserLexicon(lex, db: db, minLearnCount: 2, limit: 20)
        XCTAssertEqual(synced, 1, "仅达到 2 次确认且非敏感的高频专属词应同步回流至 UserLexicon")
        XCTAssertEqual(ObsidianMemoryVaultEngine.syncLearnedVocabToUserLexicon(lex, db: db, minLearnCount: 2, limit: 20), 0)
        lex.forget(word: "灵犀智脑", py: "ling'xi'zhi'nao")
    }

    func testV75TouchCalibratorNaturalFillCardsAndObsidianPinyinSync() throws {
        // 1. TouchOffsetCalibrator 偏移快照限幅与生效开关
        let calib = TouchOffsetCalibrator()
        calib.reset()
        for _ in 0..<8 {
            calib.recordTouch(key: "a", dx: 9.0, dy: -7.5)
        }
        let snap = calib.offsetSnapshot(minSamples: 5, maxClamp: 4.5)
        let aOff = try XCTUnwrap(snap["a"])
        XCTAssertEqual(aOff.dx, 4.5, accuracy: 0.01, "单键偏移必须严格限幅在 ±4.5pt，防止越界抢占相邻键")
        XCTAssertEqual(aOff.dy, -4.5, accuracy: 0.01)
        calib.setApplied(false)
        XCTAssertTrue(calib.offsetSnapshot().isEmpty, "关闭校准开关后快照应为空")
        calib.reset()

        // 2. 常规全拼直出个人速填名片（dizhi / youxiang / shouji / shuihao）与 v 模式 vyx / vdh 扩展
        let cards: [PersonalFillCard] = [
            PersonalFillCard(
                title: "常用联系",
                kind: .contact,
                fields: [
                    PersonalCardField(label: "姓名", value: "陈明远"),
                    PersonalCardField(label: "手机", value: "13900001234"),
                    PersonalCardField(label: "邮箱", value: "chen@lingxi.dev"),
                ]
            ),
            PersonalFillCard(
                title: "公司地址",
                kind: .workAddress,
                fields: [
                    PersonalCardField(label: "地址", value: "上海市浦东新区张江高科技园区 88 号"),
                ]
            ),
        ]
        XCTAssertTrue(PersonalFillCardStore.vModeTriggers.contains("yx"))
        XCTAssertTrue(PersonalFillCardStore.vModeTriggers.contains("dh"))
        let addressOnlyCard = PersonalFillCard(
            title: "仅有地址",
            kind: .homeAddress,
            fields: [PersonalCardField(label: "地址", value: "上海市浦东新区张江高科技园区 88 号")]
        )
        for body in ["yx", "youxiang", "dh", "dianhua", "shouji", "cp", "chepai", "kp", "kaipiao", "shuihao"] {
            XCTAssertTrue(PersonalFillCardStore.vModeCandidates(forBody: body, cards: [addressOnlyCard]).isEmpty,
                          "特定查询 \(body) 无匹配时不得回退到其他名片")
        }
        XCTAssertTrue(PersonalFillCardStore.naturalPinyinCandidates(forNormalizedPinyin: "youxiang", cards: [addressOnlyCard]).isEmpty)
        XCTAssertTrue(PersonalFillCardStore.vModeCandidates(forBody: "mp", cards: [addressOnlyCard]).contains("上海市浦东新区张江高科技园区 88 号"))
        XCTAssertTrue(PersonalFillCardStore.naturalPinyinCandidates(forNormalizedPinyin: "youxiang", cards: cards).contains("chen@lingxi.dev"))
        XCTAssertTrue(PersonalFillCardStore.naturalPinyinCandidates(forNormalizedPinyin: "shouji", cards: cards).contains("13900001234"))
        XCTAssertTrue(PersonalFillCardStore.naturalPinyinCandidates(forNormalizedPinyin: "dizhi", cards: cards).contains(where: { $0.contains("张江高科技园区") }))
        // 2 字母简拼不走 naturalPinyinCandidates（仅走 v 模式），避免打普通短拼干扰候选
        XCTAssertTrue(PersonalFillCardStore.naturalPinyinCandidates(forNormalizedPinyin: "dz", cards: cards).isEmpty)

        // 3. 系统转写只作辅助，笔记标题未确认读音时不得自动回流。
        XCTAssertEqual(ObsidianMemoryVaultEngine.deriveMandarinPinyin(for: "陈明远"), "chen'ming'yuan")
        XCTAssertNil(ObsidianMemoryVaultEngine.deriveMandarinPinyin(for: "Lingxi123"))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi_v75_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let db = AICognitiveMemoryDB(url: tmpDir.appendingPathComponent("v75_mem.sqlite"))
        db.upsertVaultNote(ObsidianVaultNote(
            title: "陈明远",
            folder: .wiki,
            summary: "项目核心后端负责人",
            bodyMarkdown: "负责网关和存储引擎开发 #人名",
            tags: ["人名"],
            strength: 0.9,
            source: "user_manual"
        ))
        db.upsertVaultNote(ObsidianVaultNote(
            title: "职场汇报原则",
            folder: .wiki,
            summary: "通用原则不应作为专名写入词库",
            bodyMarkdown: "先说结论",
            tags: ["原则"],
            strength: 0.9,
            source: "ai_llm"
        ))

        let lex = UserLexicon()
        let syncedCount = ObsidianMemoryVaultEngine.syncLearnedVocabToUserLexicon(lex, db: db, minLearnCount: 2, limit: 20)
        XCTAssertEqual(syncedCount, 0, "笔记标题不是确认读音，不能自动写入个人词库")
    }

    func testV76EnglishAutocorrectPinyinRAMCapAndFullSideloadBridge() throws {
        // 1. 英文缩略词补全 + 常见拼写纠错 + 1-Edit 颠倒/连按容错
        let dbURL = try XCTUnwrap(findTestDBURL(), "找不到 pinyin.sqlite 测试词库")
        let engine = PinyinEngine(databaseURL: dbURL)
        XCTAssertEqual(engine.queryEnglish(prefix: "dont").first, "don't")
        XCTAssertEqual(engine.queryEnglish(prefix: "Dont").first, "Don't")
        XCTAssertEqual(engine.queryEnglish(prefix: "im").first, "I'm")
        XCTAssertEqual(engine.queryEnglish(prefix: "teh").first, "the")
        XCTAssertEqual(engine.queryEnglish(prefix: "recieve").first, "receive")
        XCTAssertTrue(engine.queryEnglish(prefix: "wrod").contains("word"), "相邻字母颠倒 wrod 应自动纠错为 word")
        XCTAssertTrue(engine.queryEnglish(prefix: "helllo").contains("hello"), "误连按重复字母 helllo 应自动纠错为 hello")
        XCTAssertTrue(engine.queryEnglish(prefix: "iph").contains("iPhone"), "原有前缀补全 iph -> iPhone 不得回归")

        // 2. 拼音引擎内存硬上限 LRU 压力测试 + releaseMemory 后功能正常
        let settings = LingxiSettings()
        let probes = [
            "ni", "wo", "ta", "de", "le", "shi", "bu", "zai", "you", "ge",
            "ren", "zhe", "zhong", "guo", "da", "xiao", "shang", "xia", "lai", "qu",
            "hao", "duo", "shao", "tian", "di", "shui", "huo", "feng", "yun", "shan",
            "jin", "ming", "zuo", "hou", "qian", "zuo'tian", "ming'tian", "jin'tian", "ni'hao", "xie'xie",
            "wei'xin", "shu'ru'fa", "peng'you", "gong'zuo", "xue'xi", "sheng'huo", "dian'nao", "shou'ji", "wang'luo", "xi'tong",
            "kai'fa", "ce'shi", "she'ji", "chan'pin", "yun'ying", "shu'ju", "suan'fa", "mo'xing", "ji'yi", "zhi'neng",
        ]
        for p in probes {
            XCTAssertFalse(engine.query(raw: p, settings: settings, limit: 16).candidates.isEmpty, "查询 \(p) 不应为空")
        }
        engine.releaseMemory()
        XCTAssertEqual(engine.query(raw: "nihao", settings: settings).candidates.first?.word, "你好")

        // 3. 免费侧载桥接口令（含 LZFSE 压缩）：完整往返个人速填名片 + 自定义短语 + Obsidian 记忆笔记
        let cardID = UUID()
        let testCard = PersonalFillCard(
            id: cardID,
            title: "v7测试名片",
            kind: .contact,
            fields: [PersonalCardField(label: "邮箱", value: "v7bridge@lingxi.dev")]
        )
        let origCards = PersonalFillCardStore.load()
        let origWords = CustomWordStore.load(force: true)
        defer {
            PersonalFillCardStore.save(origCards)
            _ = CustomWordStore.save(origWords)
            AICognitiveMemoryDB.shared.deleteVaultNote(slug: "侧载桥接测试节点")
        }

        PersonalFillCardStore.upsert(testCard)
        CustomWordStore.add(code: "v7test", word: "灵犀七代桥接")
        AICognitiveMemoryDB.shared.upsertVaultNote(ObsidianVaultNote(
            title: "侧载桥接测试节点",
            folder: .wiki,
            summary: "用于验证免费侧载口令携带 Obsidian 笔记并经 LZFSE 压缩无损还原",
            bodyMarkdown: String(repeating: "记录一条较长的测试知识正文以触发 LZFSE 压缩帧路径。", count: 45),
            tags: ["测试"],
            strength: 0.88,
            source: "user_manual"
        ))

        let token = try XCTUnwrap(SideloadConfigBridge.exportLocalConfigHandoffTokenFromMainApp())
        XCTAssertTrue(token.hasPrefix(SideloadConfigBridge.tokenPrefix))

        // 清空目标端模拟免费侧载另一沙盒，再导入校验全部还原
        PersonalFillCardStore.delete(id: cardID)
        AICognitiveMemoryDB.shared.deleteVaultNote(slug: "侧载桥接测试节点")
        XCTAssertNil(AICognitiveMemoryDB.shared.fetchVaultNote(slug: "侧载桥接测试节点"))

        XCTAssertTrue(SideloadConfigBridge.importPairingToken(token))
        XCTAssertTrue(PersonalFillCardStore.load().contains(where: { $0.id == cardID }), "速填名片应通过侧载桥接无损还原")
        XCTAssertNotNil(AICognitiveMemoryDB.shared.fetchVaultNote(slug: "侧载桥接测试节点"), "Obsidian 记忆笔记应通过侧载桥接无损还原")
        XCTAssertTrue(CustomWordStore.load(force: true).contains(where: { $0.code == "v7test" && $0.word == "灵犀七代桥接" }))
    }
}
