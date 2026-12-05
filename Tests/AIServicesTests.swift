import Foundation
import XCTest

final class AIServicesTests: XCTestCase {
    private func configured() -> AIConfig {
        var cfg = AIConfig()
        cfg.addService(AIProviderProfile(id: "a", name: "主力", provider: .openAICompatible,
            baseURL: "https://api.deepseek.com/v1", apiKey: "key-a", model: "deepseek-chat"), activate: true)
        cfg.addService(AIProviderProfile(id: "b", name: "备用", provider: .gemini,
            baseURL: AIConfig.defaultGeminiBaseURL, apiKey: "key-b", model: "gemini-test"), activate: false)
        return cfg
    }

    func testLegacyMigrationIsDeterministicAndKeepsAllKeys() throws {
        let data = Data(#"{"provider":"openAICompatible","openAIAPIKey":"old","geminiAPIKey":"other"}"#.utf8)
        var first = try JSONDecoder().decode(AIConfig.self, from: data)
        var second = try JSONDecoder().decode(AIConfig.self, from: data)
        XCTAssertTrue(first.migrateServicesIfNeeded())
        XCTAssertTrue(second.migrateServicesIfNeeded())
        XCTAssertEqual(first.profiles, second.profiles)
        XCTAssertEqual(first.profiles.count, 2)
        XCTAssertEqual(first.activeAPIKey, "old")
        XCTAssertFalse(first.migrateServicesIfNeeded())
    }

    func testModelsAndKeysStayIndependentAcrossServices() {
        var cfg = configured()
        cfg.setActiveModel("reasoner")
        cfg.syncActiveServiceFromWorkingCopy()
        XCTAssertTrue(cfg.activateService(id: "b"))
        XCTAssertEqual(cfg.openAIAPIKey, "")
        XCTAssertTrue(cfg.activateService(id: "a"))
        XCTAssertEqual(cfg.activeAPIKey, "key-a")
        XCTAssertEqual(cfg.activeModelName, "reasoner")
    }

    func testDeleteLastServiceDoesNotReviveLocalEndpoint() {
        var cfg = AIConfig()
        cfg.addService(AIProviderProfile(id: "local", name: "本地", provider: .openAICompatible,
            baseURL: "http://192.168.1.2:11434/v1", model: "local-model"), activate: true)
        cfg.deleteService(id: "local")
        XCTAssertFalse(cfg.isConfigured)
        XCTAssertNil(cfg.activeProfileID)
        XCTAssertFalse(cfg.migrateServicesIfNeeded())
    }

    func testKeyListTrimsAndDeduplicatesWithoutOverwritingOnModelChange() {
        var cfg = configured()
        var service = cfg.profiles[0]
        service.setAPIKeys([" k1 ", "k2", "k1", ""])
        cfg.updateService(service)
        cfg.setActiveModel("updated")
        cfg.syncActiveServiceFromWorkingCopy()
        XCTAssertEqual(cfg.activeService?.apiKeys, ["k1", "k2"])
    }

    func testTaskAndSkillOverridesHaveStablePriority() {
        var cfg = configured()
        cfg.taskRoutes[AITask.translate.rawValue] = AIRoute(serviceID: "b", model: "translate-model")
        let task = AITaskRouter.resolve(config: cfg, task: .translate, preferDeep: false, override: nil)
        XCTAssertEqual(task.config.activeProfileID, "b")
        XCTAssertEqual(task.model, "translate-model")
        let skill = AITaskRouter.resolve(config: cfg, task: .translate, preferDeep: false,
            override: AIRoute(serviceID: "a", model: "skill-model"))
        XCTAssertEqual(skill.config.activeProfileID, "a")
        XCTAssertEqual(skill.model, "skill-model")
        cfg.deleteService(id: "b")
        XCTAssertNil(AITaskRouter.resolve(config: cfg, task: .translate, preferDeep: false, override: nil).model)
    }

    func testLocalEndpointChecksHostInsteadOfSubstring() {
        for url in ["http://192.168.1.2/v1", "http://10.0.0.2/v1", "http://[::1]:1234/v1", "http://studio.local:1234/v1"] {
            XCTAssertTrue(AIEndpointClassifier.isLocal(url), url)
        }
        for url in ["https://api.v10.ai/v1", "https://example.com/10.1/v1", "http://172.32.0.1/v1"] {
            XCTAssertFalse(AIEndpointClassifier.isLocal(url), url)
        }
    }

    func testConnectivityTestsNeverRotateOrFailOver() {
        XCTAssertFalse(AIClient.shouldTriggerFailover(for: AIClientError.httpError(503, ""), featureTag: "connectivity_test"))
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: AIClientError.httpError(503, "")))
        var cfg = configured()
        var service = cfg.profiles[0]
        service.setAPIKeys(["one", "two"])
        service.rotateKeys = true
        cfg.updateService(service)
        XCTAssertEqual(AIKeyRotation.orderedKeys(for: cfg, featureTag: "connectivity_test"), ["one"])
    }

    func testNewHandoffReplacesServicesAndDoesNotReuseDifferentEndpointCache() {
        var existing = configured()
        existing.profiles[0].fetchedModels = [AIModelInfo(id: "cached")]
        var incoming = configured()
        incoming.deleteService(id: "b")
        incoming.profiles[0].baseURL = "https://different.example/v1"
        let merged = SideloadConfigBridge.mergeIncomingAI(incoming, existing: existing)
        XCTAssertEqual(merged.profiles.count, 1)
        XCTAssertTrue(merged.profiles[0].fetchedModels.isEmpty)
    }
    func testRequestTraceKeepsLatestActualServiceWithoutKeys() {
        let trace = AIRouteTrace()
        trace.record(AIRouteReport(serviceID: "a", serviceName: "主力", model: "first", notice: nil))
        trace.record(AIRouteReport(serviceID: "b", serviceName: "备用", model: "second", notice: "已改用备用"))
        XCTAssertEqual(trace.report?.serviceID, "b")
        XCTAssertEqual(trace.report?.model, "second")
    }

    func testSpeechRejectsClaudeAndDeletedRoutesKeepAnExplanation() {
        var cfg = configured()
        cfg.addService(AIProviderProfile(id: "c", name: "Claude", provider: .anthropic,
            baseURL: AIConfig.defaultAnthropicBaseURL, apiKey: "key-c", model: "claude-test"), activate: false)
        cfg.taskRoutes[AITask.speech.rawValue] = AIRoute(serviceID: "c", model: "claude-test")
        XCTAssertNil(AITaskRouter.resolve(config: cfg, task: .speech, preferDeep: false, override: nil).model)
        XCTAssertEqual(AITaskRouter.summary(for: AIRoute(serviceID: "gone", model: "m"), in: cfg), "原服务已删除 · 跟随当前 AI")
    }

    func testTaskMapDoesNotOverrideComparisonAndTests() {
        for tag in ["connectivity_test", "arena_a", "arena_b", "ai_council_seat", "ai_council_chairman"] {
            XCTAssertNil(AITaskRouter.task(forFeatureTag: tag))
        }
        XCTAssertEqual(AITaskRouter.task(forFeatureTag: "translateEn"), .translate)
        XCTAssertEqual(AITaskRouter.task(forFeatureTag: "obsidian_vault_learn"), .background)
    }

    func testServiceValidationAndModelAliases() {
        var service = configured().profiles[0]
        service.modelAliases["deepseek-chat"] = "V3"
        XCTAssertEqual(service.displayName(forModel: "deepseek-chat"), "V3")
        XCTAssertTrue(AIServiceValidator.issues(name: "A", baseURL: "https://", keys: ["key"], defaultModel: "m").contains(AIServiceValidator.invalidAddress))
        XCTAssertTrue(AIServiceValidator.issues(name: "A", baseURL: "http://api.example.com/v1", keys: ["key"], defaultModel: "m").contains(AIServiceValidator.insecureRemoteAddress))
        XCTAssertFalse(AIServiceValidator.issues(name: "A", baseURL: "http://192.168.1.10:11434/v1", keys: [], defaultModel: "m").contains(AIServiceValidator.insecureRemoteAddress))
        XCTAssertTrue(AIServiceValidator.issues(name: "A", baseURL: "https://example.com", keys: [], defaultModel: "m").contains(AIServiceValidator.missingKey))
    }

    func testInlineCustomSkillPreservesExplicitModel() throws {
        let route = AIRoute(serviceID: "b", model: "writer")
        let skill = CustomAIPromptTemplate(title: "周报", instruction: "写周报", route: route)
        let match = InlineAICommandDetector.detect(in: "/周报 项目完成", customPrompts: [skill])
        XCTAssertEqual(try XCTUnwrap(match).route, route)
    }

    func testCachedModelsAreNeverWrittenBackAcrossAnEndpointChange() {
        var cfg = configured()
        cfg.fetchedModels = [AIModelInfo(id: "old-model")]
        cfg.fetchedModelsSourceKey = "different-source"
        cfg.syncActiveServiceFromWorkingCopy()
        XCTAssertTrue(cfg.activeService?.fetchedModels.isEmpty == true)
    }

    func testDeletingBackupClearsFailoverAndOldProfileJSONStillLoads() throws {
        var cfg = configured()
        cfg.failoverProfileID = "b"
        cfg.deleteService(id: "b")
        XCTAssertNil(cfg.failoverProfileID)
        let raw = try JSONSerialization.data(withJSONObject: ["name": "旧服务", "provider": "openAICompatible", "baseURL": "https://example.com/v1", "apiKey": "old-key", "model": "old-model"])
        let old = try JSONDecoder().decode(AIProviderProfile.self, from: raw)
        XCTAssertEqual(old.apiKeys, ["old-key"])
        XCTAssertFalse(old.rotateKeys)
        XCTAssertEqual(old.selectableModels, ["old-model"])
    }

    func testWorkingCredentialsNeverBorrowKeysFromAnUnrelatedService() {
        let original = configured()
        var changedHost = original
        changedHost.openAIBaseURL = "https://other.example/v1"
        changedHost.openAIAPIKey = "other-key"
        XCTAssertEqual(changedHost.activeServiceKeys, ["other-key"])
        var changedProtocol = original
        changedProtocol.provider = .gemini
        changedProtocol.geminiAPIKey = "new-google-key"
        XCTAssertEqual(changedProtocol.activeServiceKeys, ["new-google-key"])
    }

    func testSwitchKeepsUnsavedModelOnThePreviousService() {
        var cfg = configured()
        cfg.setActiveModel("edited")
        cfg.activateService(id: "b")
        cfg.activateService(id: "a")
        XCTAssertEqual(cfg.activeModelName, "edited")
    }

    func testRetryStopsAsSoonAsAnyOutputWasReceived() {
        let badKey = AIClientError.httpError(401, "")
        XCTAssertTrue(AIRequestRetryPolicy.canTryNextKey(error: badKey, receivedOutput: false,
            attempt: 0, keyCount: 2, featureTag: "ai_ask"))
        XCTAssertFalse(AIRequestRetryPolicy.canTryNextKey(error: badKey, receivedOutput: true,
            attempt: 0, keyCount: 2, featureTag: "ai_ask"))
        XCTAssertFalse(AIRequestRetryPolicy.canTryNextKey(error: badKey, receivedOutput: false,
            attempt: 0, keyCount: 2, featureTag: "connectivity_test"))
    }

    func testDuplicateModelsAndKeysDoNotCreateDuplicateSelectionRows() {
        var service = configured().profiles[0]
        service.additionalAPIKeys = ["key-a", "key-b", "key-b"]
        service.enabledModels = ["deepseek-chat", "deepseek-chat", " extra "]
        XCTAssertEqual(service.apiKeys, ["key-a", "key-b"])
        XCTAssertEqual(service.selectableModels, ["deepseek-chat", "extra"])
    }

    func testSaveAndLoadPersistModelEditsAndEveryService() throws {
        let names = ["lingxi_ai_config.json", AIConfig.promptsSyncFileName, PersonalStyleDNA.fileName]
        let originals = names.map { try? Data(contentsOf: AppGroup.fileURL($0)) }
        defer {
            for (index, name) in names.enumerated() {
                if let data = originals[index] { try? data.write(to: AppGroup.fileURL(name), options: .atomic) }
                else { try? FileManager.default.removeItem(at: AppGroup.fileURL(name)) }
            }
        }
        var cfg = configured()
        cfg.setActiveModel("edited-and-saved")
        XCTAssertTrue(cfg.save())
        let loaded = AIConfig.load()
        XCTAssertEqual(loaded.service(id: "a")?.model, "edited-and-saved")
        XCTAssertEqual(loaded.profiles.map(\.id), ["a", "b"])
    }

    func testLegacyHandoffMergesInsteadOfRemovingKeyboardServices() throws {
        let raw = try JSONSerialization.data(withJSONObject: ["provider": "gemini", "geminiAPIKey": "legacy-key"])
        let legacy = try JSONDecoder().decode(AIConfig.self, from: raw)
        let merged = SideloadConfigBridge.mergeIncomingAI(legacy, existing: configured())
        XCTAssertEqual(merged.servicesSchemaVersion, AIConfig.currentServicesSchemaVersion)
        XCTAssertEqual(merged.profiles.count, 3)
        XCTAssertNotNil(merged.service(id: "a"))
        XCTAssertNotNil(merged.service(id: "b"))
    }

    func testTranslationSlashCommandKeepsItsTaskClassification() throws {
        let match = try XCTUnwrap(InlineAICommandDetector.detect(in: "/en 明天开会"))
        XCTAssertEqual(match.featureTag, AIPresetAction.translateEn.rawValue)
        XCTAssertEqual(AITaskRouter.task(forFeatureTag: match.featureTag), .translate)
    }

    func testHandoffCacheDoesNotCrossKeysOrAuthenticationHeaders() {
        var existing = configured()
        existing.fetchedModels = [AIModelInfo(id: "key-one-model")]
        existing.fetchedModelsSourceKey = existing.currentModelsSourceKey
        existing.syncActiveServiceFromWorkingCopy()
        for changeKey in [true, false] {
            var incoming = configured()
            var changed = incoming.profiles[0]
            if changeKey { changed.setAPIKeys(["key-two"]) }
            else { changed.customHeaders = ["X-Custom-Auth": "different-account"] }
            incoming.updateService(changed)
            var merged = SideloadConfigBridge.mergeIncomingAI(incoming, existing: existing)
            merged.syncActiveServiceFromWorkingCopy()
            XCTAssertTrue(merged.fetchedModels.isEmpty)
            XCTAssertTrue(merged.service(id: "a")?.fetchedModels.isEmpty == true)
        }
    }

    func testHandoffRestoresCacheOnlyForTheSameConnection() {
        var existing = configured()
        existing.fetchedModels = [AIModelInfo(id: "cached")]
        existing.fetchedModelsSourceKey = existing.currentModelsSourceKey
        existing.syncActiveServiceFromWorkingCopy()
        let merged = SideloadConfigBridge.mergeIncomingAI(configured(), existing: existing)
        XCTAssertEqual(merged.fetchedModels.map(\.id), ["cached"])
        XCTAssertEqual(merged.activeService?.fetchedModels.map(\.id), ["cached"])
    }

    func testLocalClaudeAndGeminiProxiesAllowKeylessConfiguration() {
        var claudeCfg = AIConfig()
        claudeCfg.addService(AIProviderProfile(
            id: "local-claude",
            name: "Local Claude Proxy",
            provider: .anthropic,
            baseURL: "http://127.0.0.1:4000",
            apiKey: "",
            model: "claude-3-7-sonnet"
        ), activate: true)
        XCTAssertTrue(claudeCfg.isLocalNoKeyEndpoint)
        XCTAssertTrue(claudeCfg.isConfigured)

        var geminiCfg = AIConfig()
        geminiCfg.addService(AIProviderProfile(
            id: "local-gemini",
            name: "Local Gemini Proxy",
            provider: .gemini,
            baseURL: "http://localhost:8080/v1beta",
            apiKey: "",
            model: "gemini-2.5-flash"
        ), activate: true)
        XCTAssertTrue(geminiCfg.isLocalNoKeyEndpoint)
        XCTAssertTrue(geminiCfg.isConfigured)
    }

    func testVoiceFeatureTagsMapToSpeechTask() {
        XCTAssertEqual(AITaskRouter.task(forFeatureTag: "voice_audio_translate"), .speech)
        XCTAssertEqual(AITaskRouter.task(forFeatureTag: "voice_stt"), .speech)
    }
}
