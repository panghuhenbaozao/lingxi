import CryptoKit
import UIKit
import XCTest

final class V5FeaturePart3Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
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
}
