import Foundation
import XCTest

/// P0-4 / P0-5（AI 部分）回归：完整出网文本载荷脱敏、无痕模式不注入个人上下文、
/// 图片/音频 fail-closed 确认与审计标记、审计预览不留原始敏感串。
final class AIPrivacyPayloadP0Tests: PrivacyIsolatedTestCase {
    private let phone = "13812345678"
    private let privateTerm = "星海机密项目"

    override func setUpWithError() throws {
        try super.setUpWithError()
        OutboundPrivacyAuditTrail.clear()
    }

    override func tearDownWithError() throws {
        OutboundPrivacyAuditTrail.clear()
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeShieldedConfig(style: AIPrivacyShield.MaskingStyle = .placeholder) -> AIConfig {
        var cfg = AIConfig()
        cfg.provider = .openAICompatible
        cfg.openAIBaseURL = "https://api.example.test/v1"
        cfg.openAIAPIKey = "sk-test-key-1234567890abcdef"
        cfg.openAIModel = "test-model"
        cfg.privacyShieldEnabled = true
        cfg.privacyMaskingStyle = style
        cfg.privacyAutoRestore = true
        cfg.privacyCustomTerms = [privateTerm]
        return cfg
    }

    // MARK: - 1. 完整文本载荷（turns + system prompt / 个人上下文）统一脱敏

    func testSystemPromptContextCardIsRedactedWithSharedMapping() {
        var cfg = makeShieldedConfig()
        cfg.contextCards = [
            PersonalContextCard(
                title: "客户背景",
                content: "对接人电话 \(phone)，项目代号 \(privateTerm)。",
                sceneTag: "通用"
            )
        ]
        let turns = [AIChatTurn(role: "user", content: "帮我润色发送给 \(privateTerm) 的回复，电话 \(phone)")]

        let prepared = AIClient.prepareTextPayload(
            turns: turns,
            systemInstruction: "你是写作助手。",
            config: cfg
        )

        // 出网系统提示与 turns 中都不含原始敏感值
        XCTAssertTrue(prepared.personalContextIncluded)
        XCTAssertTrue(prepared.systemPrompt.contains("客户背景"))
        XCTAssertFalse(prepared.systemPrompt.contains(phone))
        XCTAssertFalse(prepared.systemPrompt.contains(privateTerm))
        XCTAssertFalse(prepared.turns[0].content.contains(phone))
        XCTAssertFalse(prepared.turns[0].content.contains(privateTerm))

        // 同一原文在 turns 与上下文卡中复用同一占位符，不产生新编号冲突
        let phoneTokens = prepared.mapping.filter { $0.value == phone }.map(\.key)
        XCTAssertEqual(phoneTokens, ["[PHONE_1]"])
        XCTAssertTrue(prepared.turns[0].content.contains("[PHONE_1]"))
        XCTAssertTrue(prepared.systemPrompt.contains("电话 [PHONE_1]"))

        let termTokens = prepared.mapping.filter { $0.value == privateTerm }.map(\.key)
        XCTAssertEqual(termTokens, ["[PRIV_1]"])
        XCTAssertTrue(prepared.turns[0].content.contains("[PRIV_1]"))
        XCTAssertTrue(prepared.systemPrompt.contains("项目代号 [PRIV_1]"))

        // 模型回显的占位符可整体还原为原文（含系统提示里出现的占位符）
        let modelEcho = "已为你起草：请 [PRIV_1] 确认，回电 [PHONE_1]。"
        let restored = AIPrivacyShield.restore(modelEcho, mapping: prepared.mapping)
        XCTAssertEqual(restored, "已为你起草：请 \(privateTerm) 确认，回电 \(phone)。")
    }

    func testSystemPromptPersonaAndStyleDNAAreRedacted() {
        var cfg = makeShieldedConfig()
        cfg.customPersonaPrompt = "我是 \(privateTerm) 的负责人，联系方式 \(phone)"
        cfg.styleDNA.clonedStyleSummary = "常用署名：\(privateTerm) 团队"
        let prepared = AIClient.prepareTextPayload(
            turns: [AIChatTurn(role: "user", content: "写一段周报")],
            systemInstruction: "你是助手",
            config: cfg
        )
        XCTAssertTrue(prepared.systemPrompt.contains("用户附加人设偏好"))
        XCTAssertFalse(prepared.systemPrompt.contains(phone))
        XCTAssertFalse(prepared.systemPrompt.contains(privateTerm))
        XCTAssertTrue(prepared.systemPrompt.contains("[PRIV_1]"))
        XCTAssertTrue(prepared.systemPrompt.contains("[PHONE_1]"))
    }

    func testSystemPromptPrivacyConstraintIsNotRedactedIntoSelfDamage() {
        // 约束提示里的示例占位符（[PHONE_n] 等）不应被当作敏感值再次替换或破坏
        var cfg = makeShieldedConfig()
        let prepared = AIClient.prepareTextPayload(
            turns: [AIChatTurn(role: "user", content: "电话 \(phone)")],
            systemInstruction: "你是助手，回电 \(phone)",
            config: cfg
        )
        XCTAssertTrue(prepared.systemPrompt.contains("[PHONE_1]"))
        let constraint = AIPrivacyShield.systemConstraint(style: .placeholder, mapping: prepared.mapping)
        XCTAssertTrue(constraint.contains("[PHONE_n]"))
        let finalSystem = prepared.systemPrompt + constraint
        let again = AIPrivacyShield.sanitize(finalSystem, customTerms: cfg.privacyCustomTerms, style: .placeholder)
        XCTAssertFalse(again.sanitizedText.contains(phone))
        XCTAssertTrue(again.sanitizedText.contains("[PHONE_1]"))
        XCTAssertTrue(again.sanitizedText.contains("[PHONE_n]"))
    }

    func testSystemPromptHabitMemoryAndGeoBlocksAreRedacted() {
        // 习惯画像 / 认知记忆 / Obsidian 回忆 / 位置时间等系统块都走同一份 systemPrompt 脱敏。
        var cfg = makeShieldedConfig()
        cfg.privacyCustomTerms = [privateTerm]
        let syntheticSystem = """
        你是助手
        【灵犀打字习惯数据库画像】个人高频习惯词汇：\(privateTerm)、周报
        【灵犀 AI 本地 SQLite 长期认知记忆库（懂你档案）】
        - [事实] 客户负责人 \(privateTerm)，电话 \(phone)
        【Obsidian 双链知识图谱按需召回记忆（2-Hop Graph-RAG）】
        - [[\(privateTerm)项目]] 纪要：回拨 \(phone)
        【实时所在地区与时间】当前位于「\(privateTerm)园区」，时间：2026年12月19日 上午。
        """
        let prepared = AIClient.prepareTextPayload(
            turns: [AIChatTurn(role: "user", content: "整理今天的待办")],
            systemInstruction: syntheticSystem,
            config: cfg
        )
        XCTAssertFalse(prepared.systemPrompt.contains(privateTerm))
        XCTAssertFalse(prepared.systemPrompt.contains(phone))
        XCTAssertTrue(prepared.systemPrompt.contains("【灵犀打字习惯数据库画像】"))
        XCTAssertTrue(prepared.systemPrompt.contains("长期认知记忆库"))
        XCTAssertTrue(prepared.systemPrompt.contains("Obsidian"))
        XCTAssertTrue(prepared.systemPrompt.contains("实时所在地区与时间"))
        XCTAssertEqual(prepared.mapping.filter { $0.value == privateTerm }.count, 1)
        XCTAssertEqual(prepared.mapping.filter { $0.value == phone }.count, 1)
        // 还原仍能把整段占位符还原回原文
        let restored = AIPrivacyShield.restore(prepared.systemPrompt, mapping: prepared.mapping)
        XCTAssertTrue(restored.contains(privateTerm))
        XCTAssertTrue(restored.contains(phone))
    }

    // MARK: - 2. 无痕模式不得注入个人上下文

    func testIncognitoModeDoesNotInjectPersonalContextEvenWhenShielded() throws {
        try setIncognito(true)

        var cfg = makeShieldedConfig()
        cfg.customPersonaPrompt = "我是 \(privateTerm) 负责人"
        cfg.contextCards = [
            PersonalContextCard(title: "隐私卡", content: "秘密内容 \(phone)", sceneTag: "通用")
        ]
        let merged = AIClient.mergedSystem(
            base: "你是助手",
            userPrompt: "帮我写邮件",
            config: cfg,
            allowMarkdown: true,
            includePersonalContext: true
        )
        XCTAssertFalse(merged.personalContextIncluded)
        XCTAssertFalse(merged.text.contains("用户附加人设偏好"))
        XCTAssertFalse(merged.text.contains("用户背景知识卡片"))
        XCTAssertFalse(merged.text.contains("个人文风 DNA"))
        XCTAssertFalse(merged.text.contains("灵犀打字习惯数据库画像"))
        XCTAssertFalse(merged.text.contains("长期认知记忆库"))
        XCTAssertFalse(merged.text.contains("Obsidian"))
        XCTAssertFalse(merged.text.contains("实时所在地区与时间"))
        XCTAssertFalse(merged.text.contains(phone))
        XCTAssertFalse(merged.text.contains(privateTerm))

        let prepared = AIClient.prepareTextPayload(
            turns: [AIChatTurn(role: "user", content: "帮我写邮件")],
            systemInstruction: "你是助手",
            config: cfg,
            allowMarkdown: true,
            includePersonalContext: true
        )
        XCTAssertFalse(prepared.personalContextIncluded)
        XCTAssertFalse(prepared.systemPrompt.contains(phone))
        XCTAssertFalse(prepared.systemPrompt.contains(privateTerm))
    }

    // MARK: - 3. 审计条目标记与预览不留原始敏感串

    func testAuditEntryRecordsVisionAndAudioUnredactedFlags() {
        OutboundPrivacyAuditTrail.record(
            endpointURL: "https://vision.example.test/v1/chat",
            featureTag: "vision",
            shieldEnabled: true,
            redactedCategories: ["手机号"],
            sanitizedText: "帮我看看 phone [PHONE_1]",
            isIncognito: false,
            customTerms: [privateTerm],
            payloadScope: .textAndImage,
            textRedacted: true,
            imageUnredacted: true,
            audioUnredacted: false,
            personalContextIncluded: true
        )
        OutboundPrivacyAuditTrail.record(
            endpointURL: "https://audio.example.test/v1/audio/transcriptions",
            featureTag: "voice_stt",
            shieldEnabled: true,
            redactedCategories: [],
            sanitizedText: "",
            isIncognito: false,
            customTerms: [privateTerm],
            payloadScope: .audio,
            textRedacted: false,
            imageUnredacted: false,
            audioUnredacted: true,
            personalContextIncluded: false
        )

        let entries = OutboundPrivacyAuditTrail.recent(limit: 5)
        XCTAssertEqual(entries.count, 2)

        XCTAssertEqual(entries[0].host, "audio.example.test")
        XCTAssertEqual(entries[0].payloadScope, .audio)
        XCTAssertTrue(entries[0].audioUnredacted)
        XCTAssertFalse(entries[0].imageUnredacted)
        XCTAssertFalse(entries[0].textRedacted)
        XCTAssertFalse(entries[0].personalContextIncluded)

        XCTAssertEqual(entries[1].host, "vision.example.test")
        XCTAssertEqual(entries[1].payloadScope, .textAndImage)
        XCTAssertTrue(entries[1].imageUnredacted)
        XCTAssertFalse(entries[1].audioUnredacted)
        XCTAssertTrue(entries[1].textRedacted)
        XCTAssertTrue(entries[1].personalContextIncluded)
    }

    func testAuditPreviewNeverStoresRawSecretsOrPrivateTerms() {
        let previewText = "测试 phone \(phone) 和 \(privateTerm)，Key sk-abcdef1234567890abcd，邮箱 a@b.com"
        OutboundPrivacyAuditTrail.record(
            endpointURL: "https://api.example.test/v1",
            featureTag: "workbench_chat",
            shieldEnabled: false,
            redactedCategories: [],
            sanitizedText: previewText,
            isIncognito: false,
            customTerms: [privateTerm]
        )
        let entry = OutboundPrivacyAuditTrail.recent(limit: 1)[0]
        XCTAssertFalse(entry.sanitizedPreview.contains(phone))
        XCTAssertFalse(entry.sanitizedPreview.contains(privateTerm))
        XCTAssertFalse(entry.sanitizedPreview.contains("sk-abcdef1234567890abcd"))
        XCTAssertFalse(entry.personalContextIncluded)
        XCTAssertEqual(entry.payloadScope, .text)
        XCTAssertFalse(entry.textRedacted)
    }

    func testAuditPreviewHidesTextInIncognito() {
        OutboundPrivacyAuditTrail.record(
            endpointURL: "https://api.example.test/v1",
            featureTag: "workbench_chat",
            shieldEnabled: true,
            redactedCategories: ["手机号"],
            sanitizedText: "hello [PHONE_1]",
            isIncognito: true
        )
        let entry = OutboundPrivacyAuditTrail.recent(limit: 1)[0]
        XCTAssertEqual(entry.sanitizedPreview, "[无痕模式已隐藏文本预览]")
        XCTAssertTrue(entry.textRedacted)
    }

    // MARK: - 4. 图片/音频 fail-closed 与确认参数

    func testVisionFailsClosedWhenShieldOnAndUnconfirmed() async {
        var cfg = AIConfig()
        cfg.provider = .openAICompatible
        cfg.openAIBaseURL = "https://api.example.test/v1"
        cfg.privacyShieldEnabled = true
        let client = AIClient(timeout: 5)
        let image = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        PrivacySpyURLProtocol.reset()
        NetworkAuditTracker.reset()

        var thrown: Error?
        do {
            for try await _ in client.streamVisionEvents(
                imageData: image,
                mimeType: "image/jpeg",
                prompt: "看图 \(phone)",
                systemInstruction: "你是视觉助手",
                config: cfg,
                featureTag: "screenshot_vision"
            ) {
                XCTFail("护盾开启且未确认时不得产生任何事件")
            }
        } catch {
            thrown = error
        }

        XCTAssertEqual(thrown as? AIPrivacyGuardError, .unredactedImageNotConfirmed(provider: cfg.activeServiceName))
        // 明确未发出任何网络请求，且未写入「已发送」审计
        XCTAssertEqual(NetworkAuditTracker.snapshot().totalExternalCount, 0)
        XCTAssertTrue(OutboundPrivacyAuditTrail.recent(limit: 5).isEmpty)
        if let guardError = thrown as? AIPrivacyGuardError {
            XCTAssertTrue(AIErrorPresenter.present(guardError).title.contains("已阻止发送未脱敏图片"))
        }
    }

    func testVisionWithShieldOffIsNotRejectedByPrivacyGuard() async {
        // 护盾关闭时隐私护盾 guard 不应拦截；使用不可达本地地址，等待请求失败即可证明已越过 guard。
        var cfg = AIConfig()
        cfg.provider = .openAICompatible
        cfg.openAIBaseURL = "http://127.0.0.1:9/v1"
        cfg.openAIAPIKey = "sk-test-key-1234567890abcdef"
        cfg.privacyShieldEnabled = false
        let client = AIClient(timeout: 5)
        let image = Data([0xFF, 0xD8, 0xFF, 0xE0])
        var caughtPrivacyGuard = false
        do {
            for try await _ in client.streamVisionEvents(
                imageData: image,
                prompt: "hi",
                systemInstruction: "sys",
                config: cfg
            ) {
                break
            }
        } catch is AIPrivacyGuardError {
            caughtPrivacyGuard = true
        } catch {
            // 连接失败属预期：证明未被隐私 guard 提前拦截。
        }
        XCTAssertFalse(caughtPrivacyGuard, "护盾关闭时不应触发隐私拒绝")
    }

    func testAudioFailsClosedWhenShieldOnAndUnconfirmed() async {
        var cfg = makeShieldedConfig()
        cfg.provider = .gemini
        cfg.geminiBaseURL = "https://audio.example.test"
        cfg.geminiAPIKey = "AIza-test-key-1234567890abcd"
        cfg.geminiModel = "gemini-2.5-flash"
        let client = AIClient(timeout: 5)
        let wav = Data(repeating: 0x00, count: 64)

        do {
            _ = try await client.transcribeAndTranslateAudio(
                wavData: wav,
                mode: .zhToEn,
                config: cfg
            )
            XCTFail("护盾开启且未确认时不得上传原始音频")
        } catch let error as AIPrivacyGuardError {
            XCTAssertEqual(error, .unredactedAudioNotConfirmed(provider: cfg.activeServiceName))
        } catch {
            XCTFail("应抛出 unredactedAudioNotConfirmed，实际为 \(error)")
        }
        XCTAssertTrue(OutboundPrivacyAuditTrail.recent(limit: 5).isEmpty)
        XCTAssertEqual(NetworkAuditTracker.snapshot().totalExternalCount, 0)
    }

    func testAudioSystemPromptDoesNotMergePersonalContext() {
        // mergeSystem(includePersonalContext: false) 不得附加任何个人上下文段落
        var cfg = AIConfig()
        cfg.customPersonaPrompt = "我是 \(privateTerm)"
        cfg.contextCards = [
            PersonalContextCard(title: "卡", content: "秘密 \(phone)", sceneTag: "通用")
        ]
        let system = AIClient.mergeSystem(
            base: "你是精准的实时语音听写与双语翻译引擎。",
            config: cfg,
            includePersonalContext: false
        )
        XCTAssertFalse(system.contains("用户附加人设偏好"))
        XCTAssertFalse(system.contains("用户背景知识卡片"))
        XCTAssertFalse(system.contains("长期认知记忆库"))
        XCTAssertFalse(system.contains("Obsidian"))
        XCTAssertFalse(system.contains(privateTerm))
        XCTAssertFalse(system.contains(phone))
    }

    // MARK: - 5. 护盾会话共享映射（跨段不冲突、同一原文复用）

    func testRedactionSessionSharesMappingAcrossTexts() {
        var session = AIPrivacyShield.RedactionSession(customTerms: [privateTerm], style: .placeholder)
        let first = session.sanitize("联系 \(privateTerm)，电话 \(phone)")
        let second = session.sanitize("再次联系 \(privateTerm)，备用 13900001111")
        XCTAssertTrue(first.contains("[PRIV_1]"))
        XCTAssertTrue(second.contains("[PRIV_1]"))
        XCTAssertTrue(second.contains("[PHONE_2]"))
        XCTAssertEqual(session.mapping["[PRIV_1]"], privateTerm)
        XCTAssertEqual(session.mapping["[PHONE_1]"], phone)
        XCTAssertEqual(session.mapping["[PHONE_2]"], "13900001111")
        XCTAssertEqual(session.hits.count, 3)
    }

    func testShieldDisabledStillMergesPersonalContextButMarksAuditUnredacted() {
        var cfg = AIConfig()
        cfg.contextCards = [
            PersonalContextCard(title: "卡", content: "联系方式 \(phone)", sceneTag: "通用")
        ]
        let prepared = AIClient.prepareTextPayload(
            turns: [AIChatTurn(role: "user", content: "写邮件")],
            systemInstruction: "你是助手",
            config: cfg
        )
        // 护盾关闭：不做替换，但如实标记未脱敏、含个人上下文，供 UI/审计披露
        XCTAssertTrue(prepared.personalContextIncluded)
        XCTAssertTrue(prepared.systemPrompt.contains(phone))
        XCTAssertTrue(prepared.mapping.isEmpty)

        OutboundPrivacyAuditTrail.record(
            endpointURL: "https://api.example.test/v1",
            featureTag: "workbench_chat",
            shieldEnabled: false,
            redactedCategories: [],
            sanitizedText: prepared.turns[0].content,
            isIncognito: false,
            customTerms: cfg.privacyCustomTerms,
            payloadScope: .text,
            textRedacted: false,
            personalContextIncluded: prepared.personalContextIncluded
        )
        let entry = OutboundPrivacyAuditTrail.recent(limit: 1)[0]
        XCTAssertFalse(entry.textRedacted)
        XCTAssertTrue(entry.personalContextIncluded)
        XCTAssertEqual(entry.payloadScope, .text)
    }

    // MARK: - 6. 确认弹层文案所需的接收方标识

    func testOutboundProviderLabelNamesProviderAndHost() {
        var cfg = AIConfig()
        cfg.provider = .openAICompatible
        cfg.openAIBaseURL = "https://api.deepseek.com/v1"
        let label = cfg.outboundProviderLabel
        XCTAssertTrue(label.contains("OpenAI"))
        XCTAssertTrue(label.contains("api.deepseek.com"))
        XCTAssertFalse(label.contains("/v1"))
    }

    // MARK: - 7. 出网护盾覆盖 Lingxi 会话令牌与 Bearer 头

    func testShieldRedactsLingxiTokensAndBearerHeaders() {
        let input = "Authorization: Bearer abcdef1234567890 access lxt.mock.token refresh lxr_abcdefghijkl key lx_live_abcdefghijkl short sk-ant-1234567890ab"
        let result = AIPrivacyShield.sanitize(input, style: .placeholder)
        let secrets: [String] = ["abcdef1234567890", "lxt.mock.token", "lxr_abcdefghijkl", "lx_live_abcdefghijkl", "sk-ant-1234567890ab"]
        for raw in secrets {
            XCTAssertFalse(result.sanitizedText.contains(raw), "shield leaked secret: \(raw)")
        }
        XCTAssertEqual(result.hits.filter { $0.category == "API 密钥" }.count, 5)
        XCTAssertEqual(AIPrivacyShield.restore(result.sanitizedText, mapping: result.mapping), input)
    }
}
