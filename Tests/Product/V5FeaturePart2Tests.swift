import CryptoKit
import UIKit
import XCTest

final class V5FeaturePart2Tests: XCTestCase {
    private func findTestDBURL() -> URL? {
        TestDBHelper.findTestDBURL()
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
        // P0-7：旧版 lingxi://auth-callback?payload=<base64 JSON> 伪造回调必须被本地拒绝：
        // 绝不建立真实云端会话，也不得把 localNoop 同步传输层升级为 e2eeCloud。
        CloudCredentialStore.clearPendingPasskeyAuth()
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
        let forgedPending = AuthHardening.PendingPasskeyAuth(
            state: AuthHardening.makeState(),
            codeVerifier: AuthHardening.makeCodeVerifier(),
            deviceID: "ios-test-device",
            baseURL: "http://127.0.0.1:1",
            createdAt: Date()
        )
        XCTAssertThrowsError(try AuthHardening.parsePasskeyCallbackURL(cbURL, pending: forgedPending)) { error in
            guard let backendError = error as? CloudBackendError, case .badRequest = backendError else {
                return XCTFail("伪造 payload 回调应被 badRequest 拒绝，实际：\(error)")
            }
        }
        do {
            _ = try await strictClient.completeApplePasskeyCallback(url: cbURL)
            XCTFail("伪造 payload 回调绝不能完成登录")
        } catch {
            // 预期：本地直接拒绝，不发起任何网络请求
        }
        XCTAssertFalse(strictClient.isRealCloudAuthenticated, "伪造回调不得标记真实云端已登录")
        XCTAssertNil(CloudCredentialStore.loadSession(), "伪造回调不得写入会话")
        XCTAssertEqual(ClipboardRelayConfig.load().syncTransportMode, .localNoop, "伪造回调不得升级 localNoop 同步传输层")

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
}
