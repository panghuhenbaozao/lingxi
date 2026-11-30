import Foundation
import XCTest

final class AdaptiveTypingTests: XCTestCase {
    private func punctuation(_ input: String, before: String, english: Bool = false,
                             literal: Bool = false, field: SmartPunctuation.Field = .text) -> String {
        var dq = false
        var sq = false
        return SmartPunctuation.convert(input, style: .fullwidth, beforeCursor: before,
                                        isEnglishMode: english, field: field, literal: literal,
                                        openDoubleQuote: &dq, openSingleQuote: &sq)
    }

    func testEnglishModeAndExplicitSymbolsDoNotBecomeChinesePunctuation() {
        XCTAssertEqual(punctuation(",", before: "Hello", english: true), ",")
        XCTAssertEqual(punctuation("。", before: "Hello", english: true), ".")
        XCTAssertEqual(punctuation("。", before: "hello", literal: true), "。")
        XCTAssertEqual(punctuation(".", before: "中文", literal: true), ".")
    }

    func testSentencePeriodAndDecimalPointRemainDistinguishable() {
        XCTAssertEqual(punctuation("。", before: "完成3"), "。")
        XCTAssertEqual(punctuation(".", before: "3"), ".")
        XCTAssertEqual(punctuation(".", before: "完成"), "。")
        XCTAssertEqual(punctuation("，", before: "一共3"), "，")
        XCTAssertEqual(punctuation(":", before: "20"), ":")
    }

    func testURLsEmailAndDoubleSpaceUseTheSameContextRules() {
        XCTAssertEqual(punctuation("。", before: "example", field: .url), ".")
        XCTAssertEqual(punctuation("，", before: "name@example.com", field: .email), ",")
        XCTAssertEqual(punctuation("。", before: "访问 https://example"), ".")
        XCTAssertNil(SmartPunctuation.doubleSpaceReplacement(beforeCursor: "https://example.com ",
                                                             style: .fullwidth, isEnglishMode: false))
        XCTAssertEqual(SmartPunctuation.doubleSpaceReplacement(beforeCursor: "完成3 ",
                                                               style: .fullwidth, isEnglishMode: false), "。")
        XCTAssertEqual(SmartPunctuation.doubleSpaceReplacement(beforeCursor: "Hello ",
                                                               style: .fullwidth, isEnglishMode: true), ". ")
    }

    func testGeometrySettingsRejectInvalidValuesAndRoundTrip() throws {
        var settings = LingxiSettings()
        XCTAssertTrue(AIAutopilotController.writeSettingValue("keyboardHeightOffset", value: "8", into: &settings))
        XCTAssertTrue(AIAutopilotController.writeSettingValue("keySpacingScale", value: "0.9", into: &settings))
        XCTAssertFalse(AIAutopilotController.writeSettingValue("keyboardHeightOffset", value: "10000", into: &settings))
        XCTAssertFalse(AIAutopilotController.writeSettingValue("keySpacingScale", value: "nan", into: &settings))
        XCTAssertFalse(AIAutopilotController.writeSettingValue("incognitoModeEnabled", value: "开", into: &settings))
        XCTAssertFalse(AIAutopilotController.writeSettingValue("userLearningEnabled", value: "开", into: &settings))
        let decoded = try JSONDecoder().decode(LingxiSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.keyboardBodyHeight, 226)
        XCTAssertEqual(decoded.keySpacingScale, 0.9)
        let legacy = try JSONDecoder().decode(LingxiSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.keyboardBodyHeight, 218)
    }

    func testBackgroundMergePreservesManualChangesAndPrivacy() {
        let original = LingxiSettings()
        var proposed = original
        proposed.keyboardHeightOffset = 8
        proposed.keySpacingScale = 0.9
        var current = original
        current.keyboardHeightOffset = 4
        let merged = AIAutopilotController.mergingChanges(from: original, proposed: proposed, into: current)
        XCTAssertEqual(merged.keyboardHeightOffset, 4)
        XCTAssertEqual(merged.keySpacingScale, 0.9)
        current.incognitoModeEnabled = true
        XCTAssertEqual(AIAutopilotController.mergingChanges(from: original, proposed: proposed, into: current), current)
    }

    func testAnalysisDoesNotFabricateVocabularyUsesAndIncludesSingleCharacters() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        db.recordVocabLearning(word: "昱", pinyin: "yu")
        var settings = LingxiSettings()
        _ = AIAutopilotController.evaluateAndApplyLocal(settings: &settings, db: db, habitProfile: .init(), topUserWords: ["昱"])
        _ = AIAutopilotController.evaluateAndApplyLocal(settings: &settings, db: db, habitProfile: .init(), topUserWords: ["昱"])
        XCTAssertEqual(db.fetchTopVocab(limit: 10).first?.word, "昱")
        XCTAssertEqual(db.fetchTopVocab(limit: 10).first?.pinyin, "yu")
        XCTAssertEqual(db.fetchTopVocab(limit: 10).first?.learnCount, 1)
    }

    private func withDatabase(_ body: (AICognitiveMemoryDB) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite")))
    }

    func testAutomaticStyleRecognizesEnglishAndChineseClauses() {
        var dq = false
        var sq = false
        XCTAssertEqual(SmartPunctuation.convert(",", style: .automatic, beforeCursor: "Hello world",
            openDoubleQuote: &dq, openSingleQuote: &sq), ",")
        XCTAssertEqual(SmartPunctuation.convert(".", style: .automatic, beforeCursor: "今天完成",
            openDoubleQuote: &dq, openSingleQuote: &sq), "。")
        XCTAssertNil(SmartPunctuation.doubleSpaceReplacement(beforeCursor: "name@example.com ",
            style: .automatic, isEnglishMode: false))
        XCTAssertNil(SmartPunctuation.doubleSpaceReplacement(beforeCursor: "Hello ",
            style: .automatic, isEnglishMode: false, field: .email))
        XCTAssertEqual(SmartPunctuation.doubleSpaceReplacement(beforeCursor: "完成3 ",
            style: .halfwidth, isEnglishMode: false), ". ")
    }

    func testGeometryNeedsEvidenceUsesSmallStepsAndHonorsCooldown() throws {
        try withDatabase { db in
            var settings = LingxiSettings()
            settings.aiAutopilotMode = .fullAutopilot
            var habit = UserTypingHabitProfile()
            habit.totalSessions = 3
            habit.totalChars = 200
            habit.backspaceRate = 0.2
            db.recordTypingObservation(.init(charsCommitted: 200, backspaceCount: 40))
            var touch = TouchCalibrationProfile()
            touch.perKey["a"] = .init(count: 60, avgDX: 4, avgDY: 4)
            touch.perKey["s"] = .init(count: 60, avgDX: 4, avgDY: 4)
            let proposals = AIAutopilotController.geometryProposals(settings: settings, habit: habit, touch: touch, db: db)
            XCTAssertEqual(proposals.first { $0.settingKey == "keyboardHeightOffset" }?.targetValue, "4.0")
            XCTAssertEqual(proposals.count, 1)
            settings.keyboardHeightOffset = 8
            XCTAssertEqual(AIAutopilotController.geometryProposals(settings: settings, habit: habit, touch: touch, db: db)
                .first { $0.settingKey == "keySpacingScale" }?.targetValue, "0.95")
            settings.keyboardHeightOffset = 0
            habit.totalChars = 199
            XCTAssertTrue(AIAutopilotController.geometryProposals(settings: settings, habit: habit, touch: touch, db: db).isEmpty)
            habit.totalChars = 200
            touch.perKey["s"]?.count = 59
            XCTAssertTrue(AIAutopilotController.geometryProposals(settings: settings, habit: habit, touch: touch, db: db).isEmpty)
            touch.perKey["s"]?.count = 60
            db.setMeta("last_geometry_adjustment_at", value: String(Date().timeIntervalSince1970))
            XCTAssertTrue(AIAutopilotController.geometryProposals(settings: settings, habit: habit, touch: touch, db: db).isEmpty)
        }
    }

    func testRevertedGeometryIsPausedAndStaleRevertIsRejected() throws {
        try withDatabase { db in
            var settings = LingxiSettings()
            settings.aiAutopilotMode = .fullAutopilot
            settings.keyboardHeightOffset = 4
            let record = AutopilotDecisionRecord(settingKey: "keyboardHeightOffset", settingTitle: "高度",
                oldValue: "0.0", newValue: "4.0", reason: "试调", evidence: "触点", confidence: 0.8, source: "local_auto")
            db.insertDecision(record)
            XCTAssertTrue(AIAutopilotController.revertDecision(record, in: &settings, db: db))
            XCTAssertEqual(settings.keyboardHeightOffset, 0)
            XCTAssertTrue(settings.aiAutopilotPausedKeys.contains("keyboardHeightOffset"))
            XCTAssertFalse(AIAutopilotController.canAdjust("keyboardHeightOffset", settings: settings, db: db))
            settings.keyboardHeightOffset = 8
            XCTAssertFalse(AIAutopilotController.revertDecision(record, in: &settings, db: db))
            XCTAssertEqual(settings.keyboardHeightOffset, 8)
        }
    }

    func testWorseSizingTrialRollsBackAndPausesInsteadOfGrowingAgain() throws {
        try withDatabase { db in
            var settings = LingxiSettings()
            settings.aiAutopilotMode = .fullAutopilot
            settings.keyboardHeightOffset = 4
            var baseline = UserTypingHabitProfile()
            baseline.totalChars = 200
            baseline.backspaceRate = 0.2
            db.recordTypingObservation(.init(charsCommitted: 200, backspaceCount: 40))
            let change = AutopilotProposedChange(settingKey: "keyboardHeightOffset", settingTitle: "高度",
                currentValue: "0.0", targetValue: "4.0", reason: "试调", evidence: "触点", confidence: 0.8)
            AIAutopilotController.recordAppliedChange(change, db: db, source: "local_auto", settings: settings)
            db.setMeta("last_geometry_adjustment_at", value: "0")
            var observed = baseline
            observed.totalChars = 400
            observed.backspaceRate = 0.25
            db.recordTypingObservation(.init(charsCommitted: 200, backspaceCount: 60))
            let review = AIAutopilotController.reviewGeometryTrials(settings: settings, db: db)
            let rollback = try XCTUnwrap(review.first)
            XCTAssertTrue(rollback.isTrialRollback)
            XCTAssertEqual(rollback.targetValue, "0.0")
            let outcome = AIAutopilotController.evaluateAndApplyLocal(settings: &settings, db: db,
                habitProfile: observed, touchProfile: .init())
            XCTAssertGreaterThan(outcome.appliedCount, 0)
            XCTAssertEqual(settings.keyboardHeightOffset, 0)
            XCTAssertTrue(settings.aiAutopilotPausedKeys.contains("keyboardHeightOffset"))
            XCTAssertFalse(AIAutopilotController.canAdjust("keyboardHeightOffset", settings: settings, db: db))
        }
    }

    func testSizingTrialWaitsForNewSamplesAndDiscardsChangedLayouts() throws {
        try withDatabase { db in
            var settings = LingxiSettings()
            settings.keyboardHeightOffset = 4
            var baseline = UserTypingHabitProfile()
            baseline.totalChars = 200
            baseline.backspaceRate = 0.2
            db.recordTypingObservation(.init(charsCommitted: 200, backspaceCount: 40))
            let change = AutopilotProposedChange(settingKey: "keyboardHeightOffset", settingTitle: "高度",
                currentValue: "0.0", targetValue: "4.0", reason: "试调", evidence: "触点", confidence: 0.8)
            AIAutopilotController.recordAppliedChange(change, db: db, source: "local_auto", settings: settings)
            db.setMeta("last_geometry_adjustment_at", value: "0")
            db.recordTypingObservation(.init(charsCommitted: 199, backspaceCount: 90))
            XCTAssertTrue(AIAutopilotController.reviewGeometryTrials(settings: settings, db: db).isEmpty)
            var touch = TouchCalibrationProfile()
            touch.perKey["a"] = .init(count: 120, avgDX: 4, avgDY: 4)
            var habit = baseline
            habit.totalSessions = 3
            XCTAssertTrue(AIAutopilotController.geometryProposals(settings: settings, habit: habit, touch: touch, db: db).isEmpty)
            settings.handedness = .left
            db.recordTypingObservation(.init(charsCommitted: 1))
            XCTAssertTrue(AIAutopilotController.reviewGeometryTrials(settings: settings, db: db).isEmpty)
            XCTAssertEqual(db.getMeta("geometry_trial_keyboardHeightOffset"), "")
        }
    }

    func testSizingReviewUsesNewDatabaseEventsNotRollingHabitTotals() throws {
        try withDatabase { db in
            var settings = LingxiSettings()
            settings.keyboardHeightOffset = 4
            db.recordTypingObservation(.init(charsCommitted: 200, backspaceCount: 40))
            let change = AutopilotProposedChange(settingKey: "keyboardHeightOffset", settingTitle: "高度",
                currentValue: "0.0", targetValue: "4.0", reason: "试调", evidence: "触点", confidence: 0.8)
            AIAutopilotController.recordAppliedChange(change, db: db, source: "local_auto", settings: settings)
            db.setMeta("last_geometry_adjustment_at", value: "0")
            db.recordTypingObservation(.init(charsCommitted: 200, backspaceCount: 60))
            var rollingHabit = UserTypingHabitProfile()
            rollingHabit.totalChars = 8
            rollingHabit.backspaceRate = 0
            let outcome = AIAutopilotController.evaluateAndApplyLocal(settings: &settings, db: db,
                habitProfile: rollingHabit, touchProfile: .init(), applyChanges: false)
            XCTAssertTrue(outcome.suggestedChanges.contains { $0.isTrialRollback })
        }
    }

    func testTypingObservationWindowKeepsExactPostCursorCounts() throws {
        try withDatabase { db in
            db.recordTypingObservation(.init(charsCommitted: 200, backspaceCount: 40))
            let baseline = try XCTUnwrap(db.typingObservationWindow())
            XCTAssertEqual(baseline.chars, 200)
            db.recordTypingObservation(.init(charsCommitted: 125, backspaceCount: 17))
            db.recordTypingObservation(.init(charsCommitted: 75, backspaceCount: 3))
            let recent = try XCTUnwrap(db.typingObservationWindow(afterID: baseline.lastID))
            XCTAssertEqual(recent.chars, 200)
            XCTAssertEqual(recent.backspaces, 20)
            XCTAssertEqual(try XCTUnwrap(db.typingObservationWindow(afterID: recent.lastID)).chars, 0)
        }
    }

    func testTouchSamplesDoNotMixDifferentKeyboardGeometry() {
        let profileURL = AppGroup.fileURL("lingxi_touch_calibration.json")
        let previousData = try? Data(contentsOf: profileURL)
        defer {
            if let previousData { try? previousData.write(to: profileURL, options: [.atomic]) }
            else { try? FileManager.default.removeItem(at: profileURL) }
        }
        let calibrator = TouchOffsetCalibrator()
        calibrator.reset()
        calibrator.setGeometryContext("portrait-full")
        calibrator.recordTouch(key: "a", dx: 3, dy: 4)
        calibrator.setGeometryContext("portrait-full")
        XCTAssertEqual(calibrator.currentProfile().perKey["a"]?.count, 1)
        calibrator.setApplied(false)
        calibrator.setGeometryContext("landscape-left")
        XCTAssertTrue(calibrator.currentProfile().perKey.isEmpty)
        XCTAssertFalse(calibrator.currentProfile().calibrationApplied)
        calibrator.recordTouch(key: "!", dx: 3, dy: 4)
        calibrator.recordTouch(key: "a", dx: .nan, dy: 4)
        XCTAssertTrue(calibrator.currentProfile().perKey.isEmpty)
    }

    func testTouchProgressRefreshesAfterAnotherInstanceWrites() {
        let profileURL = AppGroup.fileURL("lingxi_touch_calibration.json")
        let previousData = try? Data(contentsOf: profileURL)
        defer {
            if let previousData { try? previousData.write(to: profileURL, options: [.atomic]) }
            else { try? FileManager.default.removeItem(at: profileURL) }
        }
        let reader = TouchOffsetCalibrator()
        reader.reset()
        let writer = TouchOffsetCalibrator()
        writer.setGeometryContext("writer-context")
        writer.recordTouch(key: "a", dx: 3, dy: 4)
        writer.flush()
        XCTAssertEqual(reader.currentProfile(), writer.currentProfile())
    }

    func testPausedAndPrivateLearningDoesNotAcceptModelWrites() throws {
        try withDatabase { db in
            let json = #"{"persona_digest":"不应写入","memories":[{"key":"x","content":"不应写入"}],"setting_changes":[{"key":"autoCapitalizeEnglish","value":false}]}"#
            var settings = LingxiSettings()
            settings.aiAutopilotMode = .off
            _ = AIAutopilotController.applyParsedLLMJSON(json, settings: &settings, db: db)
            XCTAssertNil(db.getMeta("persona_digest"))
            XCTAssertTrue(db.fetchMemories(limit: 10).isEmpty)
            settings.aiAutopilotMode = .fullAutopilot
            settings.incognitoModeEnabled = true
            _ = AIAutopilotController.evaluateAndApplyLocal(settings: &settings, db: db)
            _ = AIAutopilotController.applyParsedLLMJSON(json, settings: &settings, db: db)
            XCTAssertTrue(db.fetchDecisions(limit: 10).isEmpty)
            XCTAssertNil(db.getMeta("last_autopilot_run_at"))
        }
    }

    func testModelCannotUseNumbersAsBooleansOrResizeWithoutEvidence() throws {
        try withDatabase { db in
            var settings = LingxiSettings()
            settings.aiAutopilotMode = .fullAutopilot
            settings.autoCapitalizeEnglish = true
            let json = #"{"setting_changes":[{"key":"autoCapitalizeEnglish","value":0},{"key":"keyboardHeightOffset","value":24},{"key":"keySpacingScale","value":0.1},{"key":"incognitoModeEnabled","value":true}]}"#
            let before = settings
            _ = AIAutopilotController.applyParsedLLMJSON(json, settings: &settings, db: db,
                habitProfile: .init(), touchProfile: .init())
            _ = ObsidianMemoryVaultEngine.applyConsolidationJSON(json, settings: &settings, db: db)
            XCTAssertTrue(settings.autoCapitalizeEnglish)
            XCTAssertEqual(settings.keySpacingScale, 1)
            XCTAssertFalse(settings.incognitoModeEnabled)
            // A missing habit/touch profile must not authorize arbitrary model geometry.
            XCTAssertEqual(settings.keyboardHeightOffset, before.keyboardHeightOffset)
        }
    }

    func testPersonalPronunciationsRequireValidSyllablesAndDoNotGuess() {
        XCTAssertEqual(LexiconTSVParser.normalizedPersonalPinyin(word: "昱", pinyin: "yu"), "yu")
        XCTAssertEqual(LexiconTSVParser.normalizedPersonalPinyin(word: "重庆", pinyin: "chong qing"), "chong'qing")
        XCTAssertEqual(LexiconTSVParser.normalizedPersonalPinyin(word: "吕", pinyin: "lü"), "lv")
        XCTAssertNil(LexiconTSVParser.normalizedPersonalPinyin(word: "重庆", pinyin: "chong"))
        XCTAssertNil(LexiconTSVParser.normalizedPersonalPinyin(word: "昱", pinyin: "xyz"))
        XCTAssertNil(LexiconTSVParser.normalizedPersonalPinyin(word: "a", pinyin: "a"))
        XCTAssertTrue(LexiconTSVParser.isHanWord("𠮷"))
    }

    func testConfirmedPronunciationTransferIsIdempotentAndRejectsInvalidReadings() throws {
        let lexicon = UserLexicon()
        let word = "昱昱昱"
        let py = "yu'yu'yu"
        lexicon.forget(word: word, py: py)
        defer { lexicon.forget(word: word, py: py) }
        let oldState = try? Data(contentsOf: AppGroup.fileURL("lingxi_sideload_bridge.json"))
        defer {
            if let oldState { try? oldState.write(to: AppGroup.fileURL("lingxi_sideload_bridge.json"), options: [.atomic]) }
            else { try? FileManager.default.removeItem(at: AppGroup.fileURL("lingxi_sideload_bridge.json")) }
        }
        func token(_ reading: String) throws -> String {
            let payload = SideloadConfigBridge.PairingPayload(serverBaseURL: "", userID: "", username: "",
                email: "", apiKey: "", e2eeSalt: "",
                confirmedPronunciationsJSON: try JSONEncoder().encode([ConfirmedPronunciation(word: word, pinyin: reading)]))
            return SideloadConfigBridge.tokenPrefix + (try JSONEncoder().encode(payload)).base64EncodedString()
        }
        XCTAssertFalse(SideloadConfigBridge.importPairingToken(try token("xyz")))
        XCTAssertFalse(lexicon.contains(word: word, py: "xyz"))
        let valid = try token(py)
        XCTAssertTrue(SideloadConfigBridge.importPairingToken(valid))
        XCTAssertTrue(SideloadConfigBridge.importPairingToken(valid))
        let entry = lexicon.allEntries(limit: 5000).first { $0.word == word && $0.py == py }
        XCTAssertEqual(entry?.freq, 1)
        XCTAssertEqual(entry?.isPinned, true)
    }

    func testPinnedRareCharacterIsAvailableInBothKeyboardLayouts() throws {
        let fallback = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Keyboard/Resources/pinyin.sqlite")
        let databaseURL = Bundle(for: PinyinEngine.self).url(forResource: "pinyin", withExtension: "sqlite") ?? fallback
        XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))
        let lexicon = UserLexicon()
        let word = "𠮷"
        lexicon.forget(word: word, py: "ji")
        defer { lexicon.forget(word: word, py: "ji") }
        XCTAssertTrue(lexicon.savePersonalPronunciation(word: word, py: "ji"))
        let engine = PinyinEngine(databaseURL: databaseURL, userLexicon: lexicon)
        var settings = LingxiSettings()
        settings.autoLearnThreshold = 5
        XCTAssertTrue(engine.query(raw: "ji", settings: settings).candidates.contains { $0.word == word && $0.py == "ji" })
        settings.layoutMode = .t9Nine
        XCTAssertTrue(engine.queryT9(digits: "54", lockedSyllables: [], settings: settings).candidates.contains { $0.word == word && $0.py == "ji" })
    }

    func testCorrectedSelectionsAndForgetDoNotRemainInVocabCounts() throws {
        try withDatabase { db in
            db.recordVocabLearning(word: "昱", pinyin: "yu")
            db.recordVocabLearning(word: "昱", pinyin: "yu")
            db.undoVocabLearning(word: "昱")
            XCTAssertEqual(db.fetchTopVocab(limit: 10).first?.learnCount, 1)
            db.undoVocabLearning(word: "昱")
            XCTAssertTrue(db.fetchTopVocab(limit: 10).isEmpty)
            db.recordVocabLearning(word: "昱", pinyin: "yu")
            db.forgetVocab(word: "昱")
            XCTAssertTrue(db.fetchTopVocab(limit: 10).isEmpty)
            db.recordVocabLearning(word: "a", pinyin: "a")
            XCTAssertTrue(db.fetchTopVocab(limit: 10).isEmpty)
        }
    }
}
