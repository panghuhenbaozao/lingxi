import CryptoKit
import UIKit
import XCTest

final class FlagshipFeaturePart1Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
    }

    func testV59SecurityHardeningAndAIV4Upgrades() throws {
        // 1. 隐私剪贴板防泄漏策略（纯函数，不触碰 UIPasteboard.general）
        XCTAssertFalse(
            ConcealedPasteboard.shouldAllowPassiveRead(types: [ConcealedPasteboard.concealedType], text: "普通内容"),
            "带 ConcealedType 标记的剪贴板绝不得被被动读取"
        )
        XCTAssertFalse(
            ConcealedPasteboard.shouldAllowPassiveRead(types: ["public.utf8-plain-text"], text: "LXBRIDGE1:abc123"),
            "侧载桥接令牌绝不得被被动读入键盘历史或发给 AI"
        )
        XCTAssertFalse(
            ConcealedPasteboard.shouldAllowPassiveRead(types: ["public.utf8-plain-text"], text: "身份证 11010519900307281X"),
            "含敏感证件号文本应被被动读取拦截"
        )
        XCTAssertTrue(
            ConcealedPasteboard.shouldAllowPassiveRead(types: ["public.utf8-plain-text"], text: "明天下午三点会议室见"),
            "普通聊天文本应允许读取"
        )

        // 2. 本地保险箱 AES-256-GCM 静态加密（LXV1）+ 篡改拦截 + 旧明文迁移兼容
        let vaultKey = SymmetricKey(size: .bits256)
        let wrongKey = SymmetricKey(size: .bits256)
        let sampleItems = [
            SecureVaultItem(title: "开票税号", category: "开票", value: "91310000MA1FL8888X"),
            SecureVaultItem(title: "公司地址", category: "地址", value: "上海市浦东新区张江路 88 号"),
        ]
        let sealedVault = try SecureSnippetVault.sealItems(sampleItems, key: vaultKey)
        XCTAssertTrue(sealedVault.starts(with: Data("LXV1".utf8)), "加密保险箱应带 LXV1 魔数头")
        XCTAssertFalse(String(decoding: sealedVault, as: UTF8.self).contains("91310000MA1FL8888X"), "密文落盘不得泄露明文税号")
        let reopened = try SecureSnippetVault.openItems(sealedVault, key: vaultKey)
        XCTAssertEqual(reopened, sampleItems)
        XCTAssertThrowsError(try SecureSnippetVault.openItems(sealedVault, key: wrongKey), "错误密钥必须解密失败")
        var tampered = sealedVault
        tampered[tampered.count - 1] ^= 0xFF
        XCTAssertThrowsError(try SecureSnippetVault.openItems(tampered, key: vaultKey), "密文被篡改后必须认证失败")
        let legacyPlain = try JSONEncoder().encode(sampleItems)
        let migrated = try SecureSnippetVault.openItems(legacyPlain, key: vaultKey)
        XCTAssertEqual(migrated, sampleItems, "旧版明文保险箱 JSON 应无缝兼容解码")

        // 3. 零知识 E2EE 端侧 PBKDF2 主密钥派生
        let zk1 = try XCTUnwrap(CloudCredentialStore.deriveClientMasterSecret(password: "Passw0rd!2026", salt: "salt-a", rounds: 5_000))
        let zk2 = try XCTUnwrap(CloudCredentialStore.deriveClientMasterSecret(password: "Passw0rd!2026", salt: "salt-a", rounds: 5_000))
        let zkDiffPwd = try XCTUnwrap(CloudCredentialStore.deriveClientMasterSecret(password: "OtherPass!2026", salt: "salt-a", rounds: 5_000))
        let zkDiffSalt = try XCTUnwrap(CloudCredentialStore.deriveClientMasterSecret(password: "Passw0rd!2026", salt: "salt-b", rounds: 5_000))
        XCTAssertEqual(zk1.count, 32)
        XCTAssertEqual(zk1, zk2)
        XCTAssertNotEqual(zk1, zkDiffPwd)
        XCTAssertNotEqual(zk1, zkDiffSalt)

        // 4. AIConfig v4：多渠道档案不覆盖 + 四路模型路由 + 键盘技能排布 + 技能包 JSON 往返
        var cfg = AIConfig()
        XCTAssertEqual(cfg.geminiModel, GeminiModelOption.flash25.rawValue)
        cfg.provider = .openAICompatible
        cfg.openAIBaseURL = "https://api.deepseek.com/v1"
        cfg.openAIModel = "deepseek-chat"
        cfg.fastModel = "deepseek-chat"
        cfg.deepModel = "deepseek-reasoner"
        cfg.visionModel = "gpt-4o"
        cfg.sttModel = "whisper-large-v3"
        cfg.customHeaders = ["HTTP-Referer": "https://lingxi.ime"]
        cfg.saveCurrentAsProfile(name: "DeepSeek 主力", createNew: true)

        cfg.openAIBaseURL = "https://openrouter.ai/api/v1"
        cfg.openAIModel = "google/gemini-2.5-flash"
        cfg.visionModel = "google/gemini-2.5-flash"
        cfg.customHeaders = ["X-Title": "Lingxi"]
        cfg.saveCurrentAsProfile(name: "OpenRouter 备用", createNew: true)
        XCTAssertEqual(cfg.profiles.count, 2, "createNew: true 必须新增档案而非覆盖原档案")
        let openRouterProfile = try XCTUnwrap(cfg.profiles.first(where: { $0.name == "OpenRouter 备用" }))
        let deepSeekProfile = try XCTUnwrap(cfg.profiles.first(where: { $0.name == "DeepSeek 主力" }))
        XCTAssertEqual(cfg.profiles.first?.id, openRouterProfile.id, "最新保存的渠道档案应置顶显示")
        XCTAssertEqual(deepSeekProfile.visionModel, "gpt-4o")
        XCTAssertEqual(deepSeekProfile.customHeaders["HTTP-Referer"], "https://lingxi.ime")

        let applied = cfg.applying(profile: deepSeekProfile)
        XCTAssertEqual(applied.openAIModel, "deepseek-chat")
        XCTAssertEqual(applied.resolvedVisionModel(), "gpt-4o")
        XCTAssertEqual(applied.resolvedSTTModel(baseURL: "https://api.openai.com/v1"), "whisper-large-v3")

        var autoSTTCfg = AIConfig()
        autoSTTCfg.provider = .openAICompatible
        XCTAssertEqual(autoSTTCfg.resolvedSTTModel(baseURL: "https://api.siliconflow.cn/v1"), "FunAudioLLM/SenseVoiceSmall")
        XCTAssertEqual(autoSTTCfg.resolvedSTTModel(baseURL: "https://api.groq.com/openai/v1"), "whisper-large-v3-turbo")
        XCTAssertEqual(autoSTTCfg.resolvedSTTModel(baseURL: "https://api.openai.com/v1"), "whisper-1")

        XCTAssertEqual(cfg.resolvedKeyboardBuiltinActions.count, 8, "默认键盘内置技能应包含 8 项核心推荐能力")
        cfg.enabledBuiltinActions = [AIPresetAction.eqReply.rawValue, AIPresetAction.strategist.rawValue]
        XCTAssertEqual(cfg.resolvedKeyboardBuiltinActions, [.eqReply, .strategist])

        let p1 = CustomAIPromptTemplate(title: "催进度", instruction: "礼貌催促", isPinned: true)
        let p2 = CustomAIPromptTemplate(title: "写周报", instruction: "整理本周工作", isPinned: false)
        cfg.customPrompts = [p1, p2]
        cfg.keyboardShowAllCustomPrompts = true
        XCTAssertEqual(cfg.resolvedKeyboardCustomPrompts.map(\.title), ["催进度", "写周报"])
        cfg.keyboardShowAllCustomPrompts = false
        XCTAssertEqual(cfg.resolvedKeyboardCustomPrompts.map(\.title), ["催进度"])

        let exportedJSON = try XCTUnwrap(cfg.exportCustomPromptsJSON())
        let reimported = try XCTUnwrap(AIConfig.decodeCustomPromptsJSON(exportedJSON))
        XCTAssertEqual(reimported.map(\.title), ["催进度", "写周报"])

        // 5. 场景绑定知识卡过滤 + System Prompt 动态变量渲染
        let bossCard = PersonalContextCard(title: "汇报口径", content: "先说结论", sceneTag: "职场", boundScene: .bossClient, isEnabled: true)
        let friendCard = PersonalContextCard(title: "生活偏好", content: "轻松幽默", sceneTag: "生活", boundScene: .friendPartner, isEnabled: true)
        let globalCard = PersonalContextCard(title: "全局名片", content: "灵犀产品", sceneTag: "通用", boundScene: nil, isEnabled: true)
        cfg.contextCards = [bossCard, friendCard, globalCard]
        cfg.activeScenePersona = .bossClient
        let bossSystem = AIClient.mergeSystem(base: "日期 {{日期}}：请帮我改写。", config: cfg)
        XCTAssertFalse(bossSystem.contains("{{日期}}"), "System Prompt 内动态变量必须实时渲染")
        XCTAssertTrue(bossSystem.contains("[汇报口径]"), "老板场景应注入绑定的汇报口径知识卡")
        XCTAssertTrue(bossSystem.contains("[全局名片]"), "全局知识卡在所有场景均应生效")
        XCTAssertFalse(bossSystem.contains("[生活偏好]"), "绑定朋友场景的知识卡不应串入老板场景")

        // 6. OpenAI 推理模型适配 + 多轮 payload + 真实 Token 解析
        XCTAssertTrue(AIClient.isOpenAIReasoningModel("o3-mini"))
        XCTAssertTrue(AIClient.isOpenAIReasoningModel("openai/gpt-5-mini"))
        XCTAssertFalse(AIClient.isOpenAIReasoningModel("deepseek-chat"))

        let o3Payload = AIClient.buildOpenAIChatPayload(
            prompt: "",
            turns: [
                AIChatTurn(role: "user", content: "第一句"),
                AIChatTurn(role: "assistant", content: "好的"),
                AIChatTurn(role: "user", content: "再精简"),
            ],
            systemInstruction: "系统规则",
            model: "o3-mini",
            extraBody: ["reasoning_effort": "medium"],
            config: cfg
        )
        XCTAssertNotNil(o3Payload["max_completion_tokens"])
        XCTAssertNil(o3Payload["max_tokens"])
        XCTAssertNil(o3Payload["temperature"], "OpenAI 推理模型不得发送 temperature")
        let o3Msgs = try XCTUnwrap(o3Payload["messages"] as? [[String: Any]])
        XCTAssertEqual(o3Msgs.first?["role"] as? String, "developer")
        XCTAssertEqual(o3Msgs.count, 4)

        let stdPayload = AIClient.buildOpenAIChatPayload(
            prompt: "你好",
            systemInstruction: "系统规则",
            model: "deepseek-chat",
            extraBody: [:],
            config: cfg
        )
        XCTAssertNotNil(stdPayload["max_tokens"])
        XCTAssertNotNil(stdPayload["temperature"])
        XCTAssertNotNil(stdPayload["stream_options"])

        let oaiUsage = AIClient.parseOpenAIUsage(from: [
            "usage": [
                "prompt_tokens": 120,
                "completion_tokens": 80,
                "completion_tokens_details": ["reasoning_tokens": 30],
            ]
        ])
        XCTAssertEqual(oaiUsage, AITokenUsage(promptTokens: 120, completionTokens: 80, reasoningTokens: 30))
        let gemUsage = AIClient.parseGeminiUsage(from: [
            "usageMetadata": [
                "promptTokenCount": 200,
                "candidatesTokenCount": 90,
                "thoughtsTokenCount": 40,
            ]
        ])
        XCTAssertEqual(gemUsage, AITokenUsage(promptTokens: 200, completionTokens: 90, reasoningTokens: 40))

        // 7. AI 一键帮写技能解析 + 账本 Token 字段向后兼容
        let authored = AIAutoInsightService.parseGeneratedPromptTemplate(
            "```json\n{\"title\":\"客户跟进邮件\",\"category\":\"职场商务\",\"icon\":\"invalid.icon\",\"instruction\":\"把要点整理成礼貌跟进邮件\",\"useDeepModel\":true}\n```",
            fallbackGoal: "跟进邮件"
        )
        XCTAssertEqual(authored.title, "客户跟进邮件")
        XCTAssertEqual(authored.icon, "sparkles", "非法图标名必须自动回退为安全默认图标")
        XCTAssertTrue(authored.useDeepModel)
        XCTAssertTrue(authored.isAIGenerated)

        let legacyLedger = try JSONDecoder().decode(
            AIUsageLedgerEntry.self,
            from: Data("{\"id\":\"l1\",\"timestamp\":1730000000,\"provider\":\"gemini\",\"model\":\"gemini-2.5-flash\",\"feature\":\"polish\",\"thinkingMode\":\"auto\",\"ttftMs\":300,\"totalMs\":900,\"inputChars\":10,\"outputChars\":20,\"thoughtChars\":0}".utf8)
        )
        XCTAssertEqual(legacyLedger.totalReportedTokens, 0)
        let richLedger = AIUsageLedgerEntry(
            provider: "openai",
            model: "o3-mini",
            feature: "workbench_chat",
            thinkingMode: "medium",
            ttftMs: 420,
            totalMs: 1200,
            inputChars: 30,
            outputChars: 60,
            thoughtChars: 20,
            promptTokens: 100,
            completionTokens: 50,
            reasoningTokens: 25
        )
        XCTAssertEqual(richLedger.totalReportedTokens, 150)
    }

    func testV60FlagshipAIPrivacyDiffCostPipelinesAndRelayCrypto() throws {
        // 1. 端侧 AI 隐私脱敏护盾：6 大内置敏感类型 + 自定义隐私词 + 精确还原 + 跨分片流式还原
        let rawSecretMsg = "张伟手机 13812345678（备用 13812345678），邮箱 wei@lingxi.im，身份证 11010519900307281X，Key sk-abcdef1234567890abcd，内网 192.168.1.25。"
        let shielded = AIPrivacyShield.sanitize(rawSecretMsg, customTerms: ["张伟"])
        XCTAssertTrue(shielded.hasRedactions)
        XCTAssertFalse(shielded.sanitizedText.contains("张伟"))
        XCTAssertFalse(shielded.sanitizedText.contains("13812345678"))
        XCTAssertFalse(shielded.sanitizedText.contains("wei@lingxi.im"))
        XCTAssertFalse(shielded.sanitizedText.contains("11010519900307281X"))
        XCTAssertFalse(shielded.sanitizedText.contains("sk-abcdef1234567890abcd"))
        XCTAssertFalse(shielded.sanitizedText.contains("192.168.1.25"))
        XCTAssertTrue(shielded.sanitizedText.contains("[PRIV_1]"))
        XCTAssertTrue(shielded.sanitizedText.contains("[PHONE_1]"))
        XCTAssertTrue(shielded.sanitizedText.contains("[EMAIL_1]"))
        XCTAssertTrue(shielded.sanitizedText.contains("[ID_1]"))
        XCTAssertTrue(shielded.sanitizedText.contains("[SECRET_1]"))
        XCTAssertTrue(shielded.sanitizedText.contains("[IP_1]"))
        XCTAssertEqual(AIPrivacyShield.restore(shielded.sanitizedText, mapping: shielded.mapping), rawSecretMsg)

        // 跨分片流式还原状态机：占位符在任意位置被切断也不得闪烁泄露
        var restorer = AIPrivacyShield.StreamingRestoreBuffer(mapping: shielded.mapping)
        let chunks = ["收到，已联系 [PR", "IV_1]（电话 [PH", "ONE_1]", "），谢谢！"]
        var streamedOut = ""
        for ch in chunks {
            streamedOut += restorer.push(ch)
        }
        streamedOut += restorer.finish()
        XCTAssertEqual(streamedOut, "收到，已联系 张伟（电话 13812345678），谢谢！")

        // 2. 纯 Swift LCS 逐字红绿 Diff 引擎
        let sameDiff = AITextDiffEngine.diff(original: "今天天气不错", revised: "今天天气不错")
        XCTAssertEqual(sameDiff.deletedChars, 0)
        XCTAssertEqual(sameDiff.insertedChars, 0)
        XCTAssertEqual(sameDiff.unchangedChars, 6)

        let editDiff = AITextDiffEngine.diff(original: "我今天太忙了发不了", revised: "今天较忙明早发送")
        XCTAssertGreaterThan(editDiff.deletedChars, 0)
        XCTAssertGreaterThan(editDiff.insertedChars, 0)
        XCTAssertGreaterThan(editDiff.changeRatio, 0.2)
        // 验证 Diff 片段重拼后严格还原原文与新文
        let reconstructedOld = editDiff.segments.filter { $0.kind != .inserted }.map(\.text).joined()
        let reconstructedNew = editDiff.segments.filter { $0.kind != .deleted }.map(\.text).joined()
        XCTAssertEqual(reconstructedOld, "我今天太忙了发不了")
        XCTAssertEqual(reconstructedNew, "今天较忙明早发送")

        // 3. 主流模型成本估算器（本地 Ollama 免费、云端按 Token 估算）
        let ollamaEntry = AIUsageLedgerEntry(
            provider: "openAICompatible", model: "qwen2.5:7b", feature: "polish",
            thinkingMode: "off", ttftMs: 120, totalMs: 400, inputChars: 100, outputChars: 100, thoughtChars: 0,
            promptTokens: 1000, completionTokens: 1000
        )
        XCTAssertEqual(AICostEstimator.estimateUSD(for: ollamaEntry), 0.0, accuracy: 1e-9)

        let gemEntry = AIUsageLedgerEntry(
            provider: "gemini", model: "gemini-2.5-flash", feature: "workbench_chat",
            thinkingMode: "low", ttftMs: 320, totalMs: 900, inputChars: 500, outputChars: 500, thoughtChars: 0,
            promptTokens: 1_000_000, completionTokens: 1_000_000
        )
        XCTAssertEqual(AICostEstimator.estimateUSD(for: gemEntry), 2.80, accuracy: 0.01)
        XCTAssertTrue(AICostEstimator.formatCNY(2.80).hasPrefix("¥"))

        // 4. 多步 AI 链式流水线编译为键盘技能 + 多话题对话导出 Markdown + 自定义 @ai 前缀识别
        let pipe = try XCTUnwrap(AIPromptPipeline.defaultPipelines.first)
        let compiled = pipe.compiledAsCustomPrompt()
        XCTAssertEqual(compiled.category, "链式流水线")
        XCTAssertTrue(compiled.isPinned)
        XCTAssertTrue(compiled.instruction.contains("第1步"))
        XCTAssertTrue(compiled.instruction.contains("第2步"))

        let thread = AIWorkbenchThread(
            title: "周报润色",
            turns: [
                AIChatTurn(role: "user", content: "帮我润色周报"),
                AIChatTurn(role: "assistant", content: "本周核心产出如下。", model: "gemini-2.5-flash"),
            ]
        )
        let md = thread.exportMarkdown()
        XCTAssertTrue(md.contains("# 周报润色"))
        XCTAssertTrue(md.contains("本周核心产出如下。"))

        let customMatch = InlineAICommandDetector.detect(in: "前面聊了半天 !ai 帮我委婉拒绝加班", customPrefix: "!ai")
        XCTAssertEqual(customMatch?.command, "帮我委婉拒绝加班")
        XCTAssertEqual(customMatch?.triggerPrefix, "!ai")

        // 5. 跨屏剪贴板端到端加密信封（LXRL2: 高熵密钥 HKDF+AES-256-GCM 往返 + AAD 绑定 + 明文拒绝）
        let relaySecret = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        let relayItemId = "00112233445566778899aabbccddeeff"
        let sealedRelay = try ClipboardRelayCrypto.seal("跨屏验证码 654321", secret: relaySecret, itemId: relayItemId, senderDevice: "iPhone", expiresAt: 1_700_000_600)
        XCTAssertTrue(sealedRelay.hasPrefix(ClipboardRelayCrypto.prefix))
        XCTAssertFalse(sealedRelay.contains("654321"))
        XCTAssertEqual(ClipboardRelayCrypto.open(sealedRelay, secret: relaySecret, itemId: relayItemId, senderDevice: "iPhone", expiresAt: 1_700_000_600), "跨屏验证码 654321")
        XCTAssertNil(ClipboardRelayCrypto.open(sealedRelay, secret: ClipboardRelayCrypto.generateChannelSecret(), itemId: relayItemId, senderDevice: "iPhone", expiresAt: 1_700_000_600))
        XCTAssertNil(ClipboardRelayCrypto.open("网页端明文消息", secret: relaySecret, itemId: relayItemId, senderDevice: "iPhone", expiresAt: 1_700_000_600))
    }
}
