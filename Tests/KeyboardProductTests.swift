import Foundation
import XCTest
import UIKit

final class KeyboardProductTests: XCTestCase {
    func testCollapsedCandidateLimitAvoidsWideSingleSyllableExpansion() {
        XCTAssertEqual(CandidateQueryPolicy.limit(isExpanded: false), 40)
        XCTAssertEqual(CandidateQueryPolicy.limit(isExpanded: true), 128)
    }

    func testCandidateQueryPolicyRecomputesOnEitherModeTransitionWhenComposing() {
        XCTAssertTrue(CandidateQueryPolicy.shouldRecomputeAfterExpansionChange(
            fromExpanded: false, toExpanded: true, hasComposition: true, isEditingSyllable: false
        ))
        XCTAssertTrue(CandidateQueryPolicy.shouldRecomputeAfterExpansionChange(
            fromExpanded: true, toExpanded: false, hasComposition: true, isEditingSyllable: false
        ))
        XCTAssertFalse(CandidateQueryPolicy.shouldRecomputeAfterExpansionChange(
            fromExpanded: true, toExpanded: true, hasComposition: true, isEditingSyllable: false
        ))
        XCTAssertFalse(CandidateQueryPolicy.shouldRecomputeAfterExpansionChange(
            fromExpanded: true, toExpanded: false, hasComposition: false, isEditingSyllable: false
        ))
        XCTAssertFalse(CandidateQueryPolicy.shouldRecomputeAfterExpansionChange(
            fromExpanded: true, toExpanded: false, hasComposition: true, isEditingSyllable: true
        ), "Presentation changes must not destroy a local syllable edit")
    }

    func testAsyncCandidateResultsAreRejectedWhenExpansionModeChanged() {
        XCTAssertTrue(CandidateQueryPolicy.shouldPublishAsyncResult(requestedExpanded: false, currentExpanded: false))
        XCTAssertTrue(CandidateQueryPolicy.shouldPublishAsyncResult(requestedExpanded: true, currentExpanded: true))
        XCTAssertFalse(CandidateQueryPolicy.shouldPublishAsyncResult(requestedExpanded: true, currentExpanded: false))
        XCTAssertFalse(CandidateQueryPolicy.shouldPublishAsyncResult(requestedExpanded: false, currentExpanded: true))
    }

    func testToolbarNeverLetsPassiveSuggestionsCoverCompositionOrSelection() {
        var context = KeyboardToolbarPresentation.Context(
            hasComposing: true, hasActiveAssistant: true, hasSelection: true,
            hasInlineCommand: true, hasClipboard: true, hasScreenshot: true, hasImpulseSuggestion: true
        )
        XCTAssertEqual(KeyboardToolbarPresentation.resolve(context), .candidates)
        context.hasComposing = false
        XCTAssertEqual(KeyboardToolbarPresentation.resolve(context), .idle)
        context.hasActiveAssistant = false
        XCTAssertEqual(KeyboardToolbarPresentation.resolve(context), .selection)
        context.hasSelection = false
        XCTAssertEqual(KeyboardToolbarPresentation.resolve(context), .inlineCommand)
        context.hasInlineCommand = false
        XCTAssertEqual(KeyboardToolbarPresentation.resolve(context), .clipboard)
        context.hasClipboard = false
        XCTAssertEqual(KeyboardToolbarPresentation.resolve(context), .screenshot)
        context.hasScreenshot = false
        XCTAssertEqual(KeyboardToolbarPresentation.resolve(context), .impulse)
        context.hasImpulseSuggestion = false
        XCTAssertEqual(KeyboardToolbarPresentation.resolve(context), .idle)
    }

    func testReceiptMustMatchCurrentBatchAndImportWindow() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let id = UUID()
        let pending = KeyboardConfigTransfer.Pending(id: id, createdAt: now,
                                                    expiresAt: now.addingTimeInterval(90), fingerprint: "a")
        let receipt = KeyboardConfigTransfer.Receipt(transferID: id, importedAt: now.addingTimeInterval(30),
                                                    hasFullAccess: true, aiConfigured: false)
        XCTAssertTrue(receipt.isValid(for: pending, now: now.addingTimeInterval(40)))
        XCTAssertFalse(receipt.isValid(for: pending, now: now.addingTimeInterval(1000)))
        XCTAssertFalse(KeyboardConfigTransfer.Receipt(transferID: UUID(), importedAt: now,
                                                     hasFullAccess: true, aiConfigured: true).isValid(for: pending, now: now))
        XCTAssertFalse(KeyboardConfigTransfer.Receipt(transferID: id, importedAt: now.addingTimeInterval(91),
                                                     hasFullAccess: true, aiConfigured: true).isValid(for: pending, now: now.addingTimeInterval(100)))
        XCTAssertFalse(KeyboardConfigTransfer.Receipt(transferID: id, importedAt: now,
                                                     hasFullAccess: false, aiConfigured: true).isValid(for: pending, now: now))
        let url = try XCTUnwrap(receipt.callbackURL)
        XCTAssertEqual(KeyboardConfigTransfer.receipt(from: url), receipt)
        XCTAssertNil(KeyboardConfigTransfer.receipt(from: try XCTUnwrap(URL(string: "https://example.com/keyboard-receipt"))))
        XCTAssertNil(KeyboardConfigTransfer.decodeReceipt("LXRECEIPT1:broken"))
        XCTAssertTrue(ClipboardClassifier.isSensitiveContent(try XCTUnwrap(receipt.token)))
    }

    func testCopiedConfigurationIsWaitingUntilReceiptAndChangesInvalidateConfirmation() {
        let now = Date()
        let id = UUID()
        let pending = KeyboardConfigTransfer.Pending(id: id, createdAt: now,
                                                    expiresAt: now.addingTimeInterval(90), fingerprint: "revision-a")
        var state = KeyboardConfigTransfer.State()
        XCTAssertEqual(state.status(currentFingerprint: "revision-a", now: now), .notTransferred)
        state.pending = pending
        XCTAssertEqual(state.status(currentFingerprint: "revision-a", now: now), .waiting)
        XCTAssertEqual(state.status(currentFingerprint: "revision-a", now: now.addingTimeInterval(91)), .expired)
        state.receipt = .init(transferID: id, importedAt: now, hasFullAccess: false, aiConfigured: false)
        XCTAssertEqual(state.status(currentFingerprint: "revision-a", now: now), .waiting)
        state.receipt = .init(transferID: id, importedAt: now, hasFullAccess: true, aiConfigured: false)
        XCTAssertEqual(state.status(currentFingerprint: "revision-a", now: now), .confirmed)
        XCTAssertEqual(state.status(currentFingerprint: "revision-b", now: now), .changesPending)
    }

    func testExpiredFutureAndDamagedTransfersDoNotChangeSettings() throws {
        let original = LingxiSettings.load(force: true)
        let encoded = try JSONEncoder().encode(original)
        func token(version: Int, createdAt: Date, expiresAt: Date, settings: Data? = nil) throws -> String {
            let payload = SideloadConfigBridge.PairingPayload(
                serverBaseURL: "", userID: "", username: "", email: "", apiKey: "", e2eeSalt: "",
                settingsJSON: settings ?? encoded, schemaVersion: version, transferID: UUID(), createdAt: createdAt, expiresAt: expiresAt
            )
            return SideloadConfigBridge.tokenPrefix + (try JSONEncoder().encode(payload)).base64EncodedString()
        }
        let now = Date()
        XCTAssertFalse(SideloadConfigBridge.importPairingToken(try token(version: 2, createdAt: now.addingTimeInterval(-100), expiresAt: now.addingTimeInterval(-10))))
        XCTAssertFalse(SideloadConfigBridge.importPairingToken(try token(version: 999, createdAt: now, expiresAt: now.addingTimeInterval(90))))
        XCTAssertFalse(SideloadConfigBridge.importPairingToken(try token(version: 2, createdAt: now.addingTimeInterval(30), expiresAt: now.addingTimeInterval(90))))
        XCTAssertFalse(SideloadConfigBridge.importPairingToken(try token(version: 2, createdAt: now, expiresAt: now.addingTimeInterval(90), settings: Data("not json".utf8))))
        XCTAssertFalse(SideloadConfigBridge.importPairingToken("LXBRIDGE1:T】【"))
        XCTAssertFalse(SideloadConfigBridge.importPairingToken("LXBRIDGE1:" + String(repeating: "A", count: SideloadConfigBridge.maxTokenBytes)))
        XCTAssertEqual(LingxiSettings.load(force: true), original)
        XCTAssertFalse(SideloadConfigBridge.isValidBackground(Data("not an image".utf8)))
    }

    func testLegacyConfigurationTokensStillImportAndQuickPhrasesMergeByID() throws {
        let files = ["lingxi_phrases.json", "lingxi_sideload_bridge.json"]
        let oldFiles = files.map { ($0, try? Data(contentsOf: AppGroup.fileURL($0))) }
        defer {
            for (name, data) in oldFiles {
                if let data { try? data.write(to: AppGroup.fileURL(name), options: [.atomic]) }
                else { try? FileManager.default.removeItem(at: AppGroup.fileURL(name)) }
            }
        }
        let id = UUID()
        let local = QuickPhrase(id: id, title: "旧标题", content: "旧正文")
        XCTAssertTrue(QuickPhraseStore.save([local]))
        let updated = QuickPhrase(id: id, title: "新标题", content: "新正文")
        let payload = SideloadConfigBridge.PairingPayload(
            serverBaseURL: "", userID: "", username: "", email: "", apiKey: "", e2eeSalt: "",
            quickPhrasesJSON: try JSONEncoder().encode([updated])
        )
        let token = SideloadConfigBridge.tokenPrefix + (try JSONEncoder().encode(payload)).base64EncodedString()
        XCTAssertTrue(SideloadConfigBridge.importPairingToken(token))
        XCTAssertTrue(SideloadConfigBridge.importPairingToken(token))
        XCTAssertEqual(QuickPhraseStore.load().filter { $0.id == id }, [updated])
    }

    func testComfortPresetUndoPreservesUnrelatedChangesAndExistingPreferences() throws {
        var settings = LingxiSettings()
        settings.hapticStrength = .strong
        settings.heightPreset = .comfortable
        settings.inputScheme = .xiaohe
        settings.incognitoModeEnabled = true
        let snapshot = KeyboardComfortSnapshot(settings: settings)
        KeyboardComfortPreset.quiet.apply(to: &settings)
        XCTAssertEqual(settings.hapticStrength, .off)
        XCTAssertFalse(settings.keySoundEnabled)
        settings.translateTargetLang = "日文"
        snapshot.restore(to: &settings)
        XCTAssertEqual(settings.hapticStrength, .strong)
        XCTAssertEqual(settings.heightPreset, .comfortable)
        XCTAssertEqual(settings.inputScheme, .xiaohe)
        XCTAssertTrue(settings.incognitoModeEnabled)
        XCTAssertEqual(settings.translateTargetLang, "日文")
        settings.setElderCareMode(true)
        let elder = settings
        KeyboardComfortPreset.quiet.apply(to: &settings)
        XCTAssertEqual(settings, elder)
        XCTAssertEqual(LingxiSettings().aiAutopilotMode, .suggest)
        let previous = try JSONDecoder().decode(LingxiSettings.self, from: Data("{\"aiAutopilotMode\":\"full_autopilot\",\"toolbarLayout\":[{\"buttonID\":\"voice\",\"isVisible\":true,\"order\":0}]}".utf8))
        XCTAssertEqual(previous.aiAutopilotMode, .fullAutopilot)
        XCTAssertTrue(previous.toolbarLayout.first(where: { $0.buttonID == .voice })?.isVisible == true)
    }

    func testSupersededAndCancelledGenerationsCannotPublish() {
        var gate = AIGenerationGate()
        let first = gate.begin()
        XCTAssertTrue(gate.accepts(first))
        let retry = gate.begin()
        XCTAssertFalse(gate.accepts(first))
        XCTAssertTrue(gate.accepts(retry))
        gate.invalidate()
        XCTAssertFalse(gate.accepts(first))
        XCTAssertFalse(gate.accepts(retry))
        let afterCancel = gate.begin()
        XCTAssertTrue(gate.accepts(afterCancel))
        XCTAssertFalse(gate.accepts(retry))
    }

    func testReplacementRejectsMovedCursorChangedTextAndDifferentDocument() {
        let document = UUID()
        let original = HostTextReplacementContext(documentID: document, before: "原文末尾有空格  ", selection: nil, after: "下一段")
        XCTAssertTrue(original.allowsReplacement(in: original, deleteCount: 9))
        XCTAssertFalse(original.allowsReplacement(in: original, deleteCount: 100))
        XCTAssertFalse(original.allowsReplacement(in: .init(documentID: document, before: "原文末尾", selection: nil, after: "有空格  下一段"), deleteCount: 9))
        XCTAssertFalse(original.allowsReplacement(in: .init(documentID: document, before: "新输入的文字", selection: nil, after: "下一段"), deleteCount: 9))
        XCTAssertFalse(original.allowsReplacement(in: .init(documentID: UUID(), before: "原文末尾有空格  ", selection: nil, after: "下一段"), deleteCount: 9))
        let selected = HostTextReplacementContext(documentID: document, before: "左边", selection: "选中的原文", after: "右边")
        XCTAssertTrue(selected.allowsReplacement(in: selected, deleteCount: 1))
        XCTAssertFalse(selected.allowsReplacement(in: .init(documentID: document, before: "左边", selection: "另一段", after: "右边"), deleteCount: 1))
        let unknown = HostTextReplacementContext(documentID: document, before: nil, selection: nil, after: nil)
        XCTAssertFalse(unknown.allowsReplacement(in: unknown, deleteCount: 1))
    }

    func testBackupRejectsInvalidKDFParametersBeforeDerivation() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        for rounds in [-1, 0, Int.max] {
            let file = LingxiBackup.File(format: "LINGXI-BACKUP", schemaVersion: 1,
                                         kdf: "PBKDF2-HMAC-SHA256", kdfRounds: rounds,
                                         salt: Data(repeating: 1, count: 32), createdAt: Date(),
                                         appVersion: "test", payload: Data(repeating: 0, count: 28))
            let data = try encoder.encode(file)
            XCTAssertThrowsError(try LingxiBackup.decrypt(data: data, password: "test-password")) { error in
                XCTAssertEqual(error as? LingxiBackup.BackupError, .invalidFormat)
            }
        }
    }

    func testRestoreRejectsUnexpectedPathsBeforeWritingAnything() throws {
        let name = "lingxi_settings.json"
        let original = try? Data(contentsOf: AppGroup.fileURL(name))
        let lexicon = UserLexicon()
        for invalid in ["../escape.json", "/absolute.json", "nested/lingxi_settings.json", "lingxi_cloud_credentials.json", "keyboard_config_transfer.json"] {
            let payload = LingxiBackup.Payload(schemaVersion: 1, createdAt: Date(), files: [
                name: Data("{}".utf8), invalid: Data("unexpected".utf8)
            ])
            XCTAssertThrowsError(try LingxiBackup.restoreFiles(payload, lexicon: lexicon))
            XCTAssertEqual(try? Data(contentsOf: AppGroup.fileURL(name)), original)
        }
        XCTAssertThrowsError(try LingxiBackup.restoreFiles(.init(schemaVersion: 999, createdAt: Date(), files: [name: Data("{}".utf8)]), lexicon: lexicon))
    }

    func testProminentButtonForegroundMeetsContrastInBothAppearances() {
        func luminance(_ color: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            XCTAssertTrue(color.getRed(&r, green: &g, blue: &b, alpha: &a))
            func linear(_ channel: CGFloat) -> Double {
                let value = Double(channel)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        for appearance in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: appearance)
            for background in [Design.Palette.ink, Design.Palette.accent, Design.Palette.success, Design.Palette.warning] {
                let bg = background.resolvedColor(with: traits)
                let fg = Design.Palette.actionText(on: background).resolvedColor(with: traits)
                let a = luminance(bg), b = luminance(fg)
                XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5)
            }
        }
    }

    func testSettingsSearchFindsActualDestinations() {
        XCTAssertTrue(KeyboardSettingsPage.feel.matches("声音"))
        XCTAssertTrue(KeyboardSettingsPage.scheme.matches("九键"))
        XCTAssertTrue(KeyboardSettingsPage.guide.matches("个人签名 配置"))
        XCTAssertTrue(KeyboardSettingsPage.fuzzy.matches("in ing"))
        XCTAssertFalse(KeyboardSettingsPage.sync.matches("声音"))
        XCTAssertEqual(Set(KeyboardSettingsPage.allCases.map(\.id)).count, KeyboardSettingsPage.allCases.count)
    }

    func testKeycapDefaultSwipeTableHasZeroDuplicatesAndRespectsEnglishHalfwidth() {
        let cnRows = KeycapDefaultSwipeTable.rows(isEnglishMode: false, punctuationStyle: .fullwidth, inputScheme: .quanpin)
        let cnAll = cnRows.row1 + cnRows.row2 + cnRows.row3
        XCTAssertEqual(cnAll.count, 26)
        let cnTokens = cnAll.flatMap { [$0.up, $0.down] }
        XCTAssertEqual(Set(cnTokens).count, cnTokens.count, "中文全角模式 52 个默认上下划槽位不应有重复标点")
        let cnN = cnAll.first { $0.key == "n" }
        let cnM = cnAll.first { $0.key == "m" }
        XCTAssertNotEqual(cnN?.up, cnN?.down, "N 键上下划不应重复")
        XCTAssertNotEqual(cnM?.up, cnM?.down, "M 键上下划不应重复")

        let enRows = KeycapDefaultSwipeTable.rows(isEnglishMode: true, punctuationStyle: .fullwidth, inputScheme: .quanpin)
        let enAll = enRows.row1 + enRows.row2 + enRows.row3
        XCTAssertEqual(enAll.count, 26)
        let enTokens = enAll.flatMap { [$0.up, $0.down] }
        XCTAssertEqual(Set(enTokens).count, enTokens.count, "英文模式 52 个默认上下划槽位不应有重复标点")
        let forbiddenFullwidth = Set(["，", "。", "、", "；", "：", "？", "！", "「", "」", "『", "』", "【", "】", "《", "》", "（", "）", "“", "”", "～"])
        for token in enTokens {
            XCTAssertFalse(forbiddenFullwidth.contains(token), "英文模式不应出现中文全角标点：\(token)")
        }
    }

    func testHostTraitAutoEnglishAndAutoCapitalizePolicies() {
        XCTAssertFalse(InputStabilityGuard.shouldAutoSwitchToEnglish(trait: .webSearch, isSecureField: false))
        XCTAssertTrue(InputStabilityGuard.shouldAutoSwitchToEnglish(trait: .url, isSecureField: false))
        XCTAssertTrue(InputStabilityGuard.shouldAutoSwitchToEnglish(trait: .email, isSecureField: false))
        XCTAssertTrue(InputStabilityGuard.shouldAutoSwitchToEnglish(trait: .standard, isSecureField: true))

        XCTAssertFalse(InputStabilityGuard.shouldAutoCapitalizeEnglish(
            beforeCursor: "", settingEnabled: true, isSecureField: false, trait: .url, policy: .sentences
        ))
        XCTAssertFalse(InputStabilityGuard.shouldAutoCapitalizeEnglish(
            beforeCursor: "", settingEnabled: true, isSecureField: false, trait: .webSearch, policy: .sentences
        ))
        XCTAssertFalse(InputStabilityGuard.shouldAutoCapitalizeEnglish(
            beforeCursor: "", settingEnabled: true, isSecureField: true, trait: .standard, policy: .sentences
        ))
        XCTAssertFalse(InputStabilityGuard.shouldAutoCapitalizeEnglish(
            beforeCursor: "", settingEnabled: true, isSecureField: false, trait: .standard, policy: .none
        ))
        XCTAssertTrue(InputStabilityGuard.shouldAutoCapitalizeEnglish(
            beforeCursor: "", settingEnabled: true, isSecureField: false, trait: .standard, policy: .sentences
        ))
        XCTAssertTrue(InputStabilityGuard.shouldAutoCapitalizeEnglish(
            beforeCursor: "Hello ", settingEnabled: true, isSecureField: false, trait: .standard, policy: .words
        ))
    }

    func testProactiveClipboardPreviewReadGuardIsOncePerChangeCountAndRespectsPrivacy() {
        XCTAssertTrue(InputStabilityGuard.shouldProactivelyReadClipboardPreview(
            changeCount: 10, lastAttemptedChangeCount: -1,
            hasFullAccess: true, isIncognito: false, isSecureField: false, autoReadPreviewEnabled: true
        ))
        // 同一 changeCount 拒绝后绝不重复弹窗
        XCTAssertFalse(InputStabilityGuard.shouldProactivelyReadClipboardPreview(
            changeCount: 10, lastAttemptedChangeCount: 10,
            hasFullAccess: true, isIncognito: false, isSecureField: false, autoReadPreviewEnabled: true
        ))
        // 新复制内容 changeCount 递增后恢复读取
        XCTAssertTrue(InputStabilityGuard.shouldProactivelyReadClipboardPreview(
            changeCount: 11, lastAttemptedChangeCount: 10,
            hasFullAccess: true, isIncognito: false, isSecureField: false, autoReadPreviewEnabled: true
        ))
        // 无完全访问 / 无痕 / 密码框 / 关闭自动预览均禁止主动读取
        XCTAssertFalse(InputStabilityGuard.shouldProactivelyReadClipboardPreview(
            changeCount: 12, lastAttemptedChangeCount: 11,
            hasFullAccess: false, isIncognito: false, isSecureField: false, autoReadPreviewEnabled: true
        ))
        XCTAssertFalse(InputStabilityGuard.shouldProactivelyReadClipboardPreview(
            changeCount: 12, lastAttemptedChangeCount: 11,
            hasFullAccess: true, isIncognito: true, isSecureField: false, autoReadPreviewEnabled: true
        ))
        XCTAssertFalse(InputStabilityGuard.shouldProactivelyReadClipboardPreview(
            changeCount: 12, lastAttemptedChangeCount: 11,
            hasFullAccess: true, isIncognito: false, isSecureField: true, autoReadPreviewEnabled: true
        ))
        XCTAssertFalse(InputStabilityGuard.shouldProactivelyReadClipboardPreview(
            changeCount: 12, lastAttemptedChangeCount: 11,
            hasFullAccess: true, isIncognito: false, isSecureField: false, autoReadPreviewEnabled: false
        ))
    }
}
