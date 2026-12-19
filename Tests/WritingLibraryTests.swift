import Foundation
import XCTest

final class WritingLibraryTests: XCTestCase {
    func testLibraryRejectsFutureVersionDuplicateIDsAndOrphanReferences() throws {
        var library = WritingLibrary()
        library.schemaVersion = 99
        XCTAssertThrowsError(try library.validate())
        library = WritingLibrary()
        let project = WritingProject(title: "项目")
        library.projects = [project, project]
        XCTAssertThrowsError(try library.validate())
        library.projects = []
        library.materials = [ProjectMaterial(title: "资料", text: "内容", projectID: project.id)]
        XCTAssertThrowsError(try library.validate())
    }

    func testReviewCannotApplyAfterEditingEvenWhenTextChangesBack() {
        var draft = WritingDraft(title: "草稿", text: "完成3。地址 example.com，数值3.14。")
        let proposal = WritingReviewProposal(draft: draft, output: "建议正文")
        XCTAssertTrue(proposal.canApply(to: draft))
        draft.text = "新内容"
        draft.revision += 1
        XCTAssertFalse(proposal.canApply(to: draft))
        draft.text = proposal.original
        XCTAssertFalse(proposal.canApply(to: draft))
    }

    func testMaterialsRequireProjectAndExplicitPermission() {
        let project = WritingProject(title: "甲")
        let other = WritingProject(title: "乙")
        var library = WritingLibrary()
        library.projects = [project, other]
        library.materials = [
            ProjectMaterial(title: "启用", text: "约定接口", projectID: project.id, allowsAI: true),
            ProjectMaterial(title: "未授权", text: "不能外发", projectID: project.id),
            ProjectMaterial(title: "另一个项目", text: "不能串用", projectID: other.id, allowsAI: true)
        ]
        XCTAssertEqual(library.reviewMaterials(projectID: project.id).map(\.title), ["启用"])
        XCTAssertTrue(library.reviewMaterials(projectID: nil).isEmpty)
    }

    func testGlossaryMatchesDirectionBoundaryAndProject() {
        let project = UUID()
        let terms = [
            TranslationTerm(source: "API", target: "接口", targetLanguage: "zh"),
            TranslationTerm(source: "cat", target: "猫", targetLanguage: "zh"),
            TranslationTerm(source: "灵犀", target: "Lingxi", targetLanguage: "en", projectID: project),
            TranslationTerm(source: "API", target: "项目接口", targetLanguage: "zh", projectID: project)
        ]
        XCTAssertEqual(TranslationTerm.matches(in: "api catalog", targetLanguage: "zh", projectID: nil, terms: terms).map(\.target), ["接口"])
        XCTAssertEqual(TranslationTerm.matches(in: "API", targetLanguage: "zh", projectID: project, terms: terms).map(\.target), ["项目接口"])
        XCTAssertTrue(TranslationTerm.matches(in: "灵犀", targetLanguage: "en", projectID: nil, terms: terms).isEmpty)
    }

    func testMigrationKeepsLocalConflictAndIsIdempotent() throws {
        let project = WritingProject(title: "本地")
        var local = WritingLibrary()
        local.projects = [project]
        var incoming = WritingLibrary()
        var conflicting = project
        conflicting.title = "远端旧名"
        incoming.projects = [conflicting]
        incoming.drafts = [WritingDraft(title: "新文稿", text: "正文", projectID: project.id)]
        let preview = try local.merging(incoming)
        XCTAssertEqual(preview.conflicts, 1)
        XCTAssertEqual(preview.additions, 1)
        XCTAssertEqual(preview.library.projects.first?.title, "本地")
        XCTAssertEqual(try preview.library.merging(incoming).additions, 0)
    }

    func testStoreRejectsStaleRevisionAndDoesNotRecreateDeletedDraft() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WritingLibraryStore(url: directory.appendingPathComponent("library.json"))
        let draft = WritingDraft(title: "草稿", text: "原文")
        try store.update { $0.drafts.append(draft) }
        var edited = draft
        edited.text = "新文"
        let saved = try store.saveDraft(edited, expectedRevision: 0)
        XCTAssertEqual(saved.revision, 1)
        XCTAssertThrowsError(try store.saveDraft(draft, expectedRevision: 0))
        var restored = saved
        restored.text = "备份还原的另一份正文"
        try store.update { $0.drafts = [restored] }
        XCTAssertThrowsError(try store.saveDraft(saved, expectedRevision: saved.revision, expectedDraft: saved))
        try store.update { $0.drafts.removeAll() }
        XCTAssertThrowsError(try store.saveDraft(saved, expectedRevision: 1))
    }

    func testSearchMatchesAllWordsAndNeverIndexesConfigurationTokens() {
        let entries = [
            WritingSearchEntry(id: "a", kind: .phrase, title: "项目 Alpha", text: "部署资料"),
            WritingSearchEntry(id: "b", kind: .phrase, title: "项目 Beta", text: "部署"),
            WritingSearchEntry(id: "secret", kind: .phrase, title: "口令", text: "LXBRIDGE1:secret")
        ]
        XCTAssertEqual(WritingSearchEntry.search("alpha 部署", in: entries).map(\.id), ["a"])
        XCTAssertTrue(WritingSearchEntry.search("口令", in: entries).isEmpty)
    }

    func testTemplateValidationRequiresValuesButAcceptsDefaults() {
        XCTAssertEqual(PromptVariableEngine.missingRequiredFields(template: "{{对象|同事,客户}} {{字数=80}} {{正文}}", values: [:]), ["正文"])
        XCTAssertTrue(PromptVariableEngine.missingRequiredFields(template: "{{正文}}", values: ["正文": "实际内容"]).isEmpty)
    }

    func testRelayRejectsInvalidCodeAndUndecryptableEnvelope() {
        XCTAssertTrue(ClipboardRelayService.isValidPairCode("123456"))
        XCTAssertFalse(ClipboardRelayService.isValidPairCode("1234"))
        XCTAssertFalse(ClipboardRelayService.isValidPairCode("１２３４５６"))
        let secret = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        let itemId = "00112233445566778899aabbccddeeff"
        XCTAssertNil(ClipboardRelayCrypto.openForImport("LXRL1:broken", secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: 1_700_000_600))
        XCTAssertNil(ClipboardRelayCrypto.openForImport("LXRL2:broken", secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: 1_700_000_600))
        XCTAssertNil(ClipboardRelayCrypto.openForImport("LXBRIDGE1:private", secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: 1_700_000_600))
        XCTAssertNil(ClipboardRelayCrypto.openForImport("网页端明文消息", secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: 1_700_000_600))
        XCTAssertFalse(ClipboardRelayCrypto.isValidChannelSecret("123456"))
    }

    func testRelayHandlesEnvelopeWhitespaceWithoutImportingWrongKeyOrEmbeddedTokens() throws {
        let secret = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        let itemId = "00112233445566778899aabbccddeeff"
        let expiresAt = 1_700_000_600
        let sealed = try ClipboardRelayCrypto.seal("普通项目消息", secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: expiresAt)
        XCTAssertTrue(sealed.hasPrefix(ClipboardRelayCrypto.prefix))
        XCTAssertEqual(ClipboardRelayCrypto.openForImport(" \n" + sealed + "\n ", secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: expiresAt), "普通项目消息")
        let wrongSecret = ClipboardRelayCrypto.generateChannelSecret()
        XCTAssertNil(ClipboardRelayCrypto.openForImport(sealed, secret: wrongSecret, itemId: itemId, senderDevice: "iPhone", expiresAt: expiresAt))
        XCTAssertNil(ClipboardRelayCrypto.openForImport(sealed, secret: secret, itemId: "ffeeddccbbaa99887766554433221100", senderDevice: "iPhone", expiresAt: expiresAt))
        XCTAssertNil(ClipboardRelayCrypto.openForImport(sealed, secret: secret, itemId: itemId, senderDevice: "Mac", expiresAt: expiresAt))
        XCTAssertNil(ClipboardRelayCrypto.openForImport(sealed, secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: expiresAt + 1))
        XCTAssertNil(ClipboardRelayCrypto.openForImport("说明：LXBRIDGE1:private", secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: expiresAt))
    }

    func testRelayPairingTokenChannelIdAndCrossLanguageVector() throws {
        let secret = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        let token = try XCTUnwrap(ClipboardRelayCrypto.makePairingToken(pairCode: "123456", secret: secret))
        XCTAssertTrue(token.hasPrefix("LXR2.123456."))
        let parsed = try XCTUnwrap(ClipboardRelayCrypto.parsePairingToken("  " + token + "\n"))
        XCTAssertEqual(parsed.pairCode, "123456")
        XCTAssertEqual(parsed.secret, secret)
        XCTAssertNil(ClipboardRelayCrypto.parsePairingToken("LXR2.12345." + secret))
        XCTAssertNil(ClipboardRelayCrypto.parsePairingToken("LXR1.123456." + secret))
        XCTAssertNil(ClipboardRelayCrypto.channelId(forSecret: "123456"))
        XCTAssertEqual(ClipboardRelayCrypto.channelId(forSecret: secret), "Xir-o1foZrKmCKnNSRB1qKsOM_itQLhi8OhWQXSKBQg")

        // Python/Node 生成的同一测试向量：Swift 必须能解开，证明 HKDF/AAD/LXRL2 字节布局一致
        let vector = "LXRL2:AAECAwQFBgcICQoLqm+NddVRhLTk1M31osaWpWSnowmN7QsEWvXsc8v/Qw8YZo/NQ8c="
        let itemId = "00112233445566778899aabbccddeeff"
        XCTAssertEqual(ClipboardRelayCrypto.open(vector, secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: 1_700_000_600), "跨屏验证码 654321")
        XCTAssertNil(ClipboardRelayCrypto.open(vector, secret: secret, itemId: itemId, senderDevice: "iPhone", expiresAt: 1_700_000_601))
        XCTAssertNil(ClipboardRelayCrypto.open(vector, secret: secret, itemId: itemId, senderDevice: "Mac", expiresAt: 1_700_000_600))
        XCTAssertNil(ClipboardRelayCrypto.open(vector, secret: ClipboardRelayCrypto.generateChannelSecret(), itemId: itemId, senderDevice: "iPhone", expiresAt: 1_700_000_600))
    }

    func testEmbeddedConfigurationTokensNeverEnterOrdinaryClipboardOrRelayUpload() {
        XCTAssertTrue(ClipboardClassifier.isSensitiveContent("请导入：" + SideloadConfigBridge.tokenPrefix + "private"))
        XCTAssertTrue(ClipboardClassifier.isSensitiveContent("回执\n" + KeyboardConfigTransfer.receiptPrefix + "private"))
        let relayToken = ClipboardRelayCrypto.makePairingToken(pairCode: "123456", secret: ClipboardRelayCrypto.generateChannelSecret()) ?? ""
        XCTAssertTrue(ClipboardClassifier.isSensitiveContent(relayToken), "高熵配对令牌不得进入剪贴板历史或 AI 上下文")
        XCTAssertTrue(ClipboardClassifier.isSensitiveContent("LXRL2:AAECAwQFBgcICQoL"), "LXRL2 密文不应被当普通剪贴板内容保存")
        XCTAssertFalse(ClipboardClassifier.isSensitiveContent("普通项目消息"))
    }

    func testImportGenerationGuardRejectsOutdatedPreview() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WritingLibraryStore(url: directory.appendingPathComponent("library.json"))
        let preview = try store.load()
        try store.update(expectedGeneration: preview.generation) { $0.projects = [WritingProject(title: "新项目")] }
        XCTAssertThrowsError(try store.update(expectedGeneration: preview.generation) { $0.projects.removeAll() })
        XCTAssertEqual(try store.load().projects.map(\.title), ["新项目"])
    }

    func testCorruptLibraryCannotBeSilentlyOverwritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.json")
        let corrupt = Data("{broken".utf8)
        try corrupt.write(to: url)
        let store = WritingLibraryStore(url: url)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.update { $0.drafts.append(WritingDraft(title: "新稿", text: "内容")) })
        XCTAssertEqual(try Data(contentsOf: url), corrupt)
    }

    func testImportDisablesMaterialPermissionAndKeepsExistingPermission() throws {
        let project = WritingProject(title: "项目")
        let material = ProjectMaterial(title: "资料", text: "内容", projectID: project.id, allowsAI: true)
        var incoming = WritingLibrary()
        incoming.projects = [project]
        incoming.materials = [material]
        let imported = try WritingLibrary().merging(incoming).library
        XCTAssertFalse(try XCTUnwrap(imported.materials.first).allowsAI)
        XCTAssertTrue(try XCTUnwrap(incoming.merging(imported).library.materials.first).allowsAI)
    }

    func testLongDiffAvoidsUnboundedSentenceMatrix() {
        let original = String(repeating: "甲。", count: 5000)
        let revised = String(repeating: "乙。", count: 5000)
        let diff = AITextDiffEngine.diff(original: original, revised: revised)
        XCTAssertEqual(diff.deletedChars, original.count)
        XCTAssertEqual(diff.insertedChars, revised.count)
        XCTAssertEqual(diff.unchangedChars, 0)
    }

    func testExplicitContextModeDoesNotExpandDynamicClipboardTokens() {
        let base = "按原文审校 {{剪贴板}}"
        let system = AIClient.mergeSystem(base: base, userPrompt: "正文", config: AIConfig(), includePersonalContext: false)
        XCTAssertTrue(system.hasPrefix(base))
        XCTAssertFalse(system.contains("用户背景知识卡片"))
    }

    func testTranslationDataIsStructuredAndShieldCoversTermValues() throws {
        let terms = [TranslationTerm(source: "甲公司", target: "私有公司名", targetLanguage: "en")]
        let prompt = try TranslationTerm.translationPrompt(text: "甲公司\n报价\"确认\"", terms: terms)
        let data = try XCTUnwrap(prompt.data(using: .utf8))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["text"] as? String, "甲公司\n报价\"确认\"")
        let shielded = AIPrivacyShield.sanitize(prompt, customTerms: ["私有公司名"])
        XCTAssertFalse(shielded.sanitizedText.contains("私有公司名"))
    }

    func testDurableReviewHistoryIsOptionalForOldFilesAndRoundTrips() throws {
        var library = WritingLibrary()
        var draft = WritingDraft(title: "正文", text: "修订后的内容")
        draft.previousTexts = ["采用前的正文"]
        library.drafts = [draft]
        let decoded = try WritingLibrary.decode(JSONEncoder().encode(library))
        XCTAssertEqual(decoded.drafts.first?.previousTexts, ["采用前的正文"])
        let data = try JSONEncoder().encode(draft)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "previousTexts")
        let legacyDraft = try JSONDecoder().decode(WritingDraft.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(legacyDraft.previousTexts)
        XCTAssertEqual(legacyDraft.text, "修订后的内容")
        XCTAssertTrue(LingxiBackup.jsonFileNames.contains(WritingLibrary.fileName))
    }
}
