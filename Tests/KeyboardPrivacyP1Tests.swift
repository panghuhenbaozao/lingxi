import Foundation
import XCTest

/// P1-7 键盘输入隐私门控纯策略回归（不依赖 UIKit 宿主）。
final class KeyboardPrivacyP1Tests: XCTestCase {
    private func snapshot(
        document: UUID = UUID(),
        keyboardType: Int = 0,
        returnKeyType: Int = 0,
        secure: Bool = false,
        privateContext: Bool = false
    ) -> KeyboardHostFieldSnapshot {
        KeyboardHostFieldSnapshot(
            documentIdentifier: document,
            keyboardTypeRawValue: keyboardType,
            returnKeyTypeRawValue: returnKeyType,
            isSecureField: secure,
            isPrivateInputContext: privateContext
        )
    }

    // MARK: - 宿主输入框代际

    func testHostFieldTrackerAdvancesOnlyWhenIdentityOrSecurityChanges() {
        let document = UUID()
        var tracker = KeyboardHostFieldGenerationTracker()
        let first = snapshot(document: document)
        XCTAssertEqual(tracker.observe(first), 1)
        XCTAssertEqual(tracker.observe(first), 1, "同一输入框重复观察不应推进代际")

        XCTAssertEqual(tracker.observe(snapshot(document: UUID())), 2, "切换到另一输入框必须推进代际")
        XCTAssertEqual(tracker.observe(snapshot(document: document, keyboardType: 1)), 3)
        XCTAssertEqual(tracker.observe(snapshot(document: document, returnKeyType: 1)), 4)
        XCTAssertEqual(tracker.observe(snapshot(document: document, secure: true)), 5)
        XCTAssertEqual(tracker.observe(snapshot(document: document, secure: true, privateContext: true)), 6)
    }

    // MARK: - 异步候选发布

    func testAsyncCandidateComputationIsDisabledInPrivateContext() {
        XCTAssertTrue(KeyboardInputPrivacyPolicy.allowsAsyncCandidateComputation(isPrivateInputContext: false))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsAsyncCandidateComputation(isPrivateInputContext: true))
    }

    func testAsyncCandidatePublicationRequiresMatchingFieldGenerationAndSecurity() {
        let document = UUID()
        let expected = snapshot(document: document)
        let current = snapshot(document: document)

        XCTAssertTrue(KeyboardInputPrivacyPolicy.allowsAsyncCandidatePublication(
            expectedGeneration: 7,
            currentGeneration: 7,
            expectedHostFieldGeneration: 3,
            currentHostFieldGeneration: 3,
            expectedHostField: expected,
            currentHostField: current,
            currentIsSecureField: false,
            currentIsPrivateInputContext: false
        ))

        // 候选代际变化（继续输入/重算）
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsAsyncCandidatePublication(
            expectedGeneration: 7, currentGeneration: 8,
            expectedHostFieldGeneration: 3, currentHostFieldGeneration: 3,
            expectedHostField: expected, currentHostField: current,
            currentIsSecureField: false, currentIsPrivateInputContext: false
        ))

        // 宿主输入框代际变化（字段切换）
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsAsyncCandidatePublication(
            expectedGeneration: 7, currentGeneration: 7,
            expectedHostFieldGeneration: 3, currentHostFieldGeneration: 4,
            expectedHostField: expected, currentHostField: current,
            currentIsSecureField: false, currentIsPrivateInputContext: false
        ))

        // 快照本身变化（documentIdentifier / keyboardType / returnKeyType / secure）
        for changed in [
            snapshot(document: UUID()),
            snapshot(document: document, keyboardType: 1),
            snapshot(document: document, returnKeyType: 1),
            snapshot(document: document, secure: true)
        ] {
            XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsAsyncCandidatePublication(
                expectedGeneration: 7, currentGeneration: 7,
                expectedHostFieldGeneration: 3, currentHostFieldGeneration: 3,
                expectedHostField: expected, currentHostField: changed,
                currentIsSecureField: changed.isSecureField, currentIsPrivateInputContext: false
            ))
        }

        // 当前安全输入 / 私密上下文（即使快照相同也拒绝）
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsAsyncCandidatePublication(
            expectedGeneration: 7, currentGeneration: 7,
            expectedHostFieldGeneration: 3, currentHostFieldGeneration: 3,
            expectedHostField: expected, currentHostField: current,
            currentIsSecureField: true, currentIsPrivateInputContext: false
        ))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsAsyncCandidatePublication(
            expectedGeneration: 7, currentGeneration: 7,
            expectedHostFieldGeneration: 3, currentHostFieldGeneration: 3,
            expectedHostField: expected, currentHostField: current,
            currentIsSecureField: false, currentIsPrivateInputContext: true
        ))
    }

    // MARK: - 打字统计调用点门控

    func testTypingStatsPolicyDeniesSecureIncognitoAndDisabled() {
        XCTAssertTrue(KeyboardInputPrivacyPolicy.allowsTypingStatsRecording(
            isSecureField: false, isIncognito: false, isTypingStatsEnabled: true
        ))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsTypingStatsRecording(
            isSecureField: true, isIncognito: false, isTypingStatsEnabled: true
        ))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsTypingStatsRecording(
            isSecureField: false, isIncognito: true, isTypingStatsEnabled: true
        ))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsTypingStatsRecording(
            isSecureField: false, isIncognito: false, isTypingStatsEnabled: false
        ))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsTypingStatsRecording(
            isSecureField: true, isIncognito: true, isTypingStatsEnabled: true
        ))
    }

    func testTypingStatsPolicyMatchesStoreRecordingContext() {
        var settings = LingxiSettings()
        settings.typingStatsEnabled = true
        settings.incognitoModeEnabled = false
        for secure in [false, true] {
            for incognito in [false, true] {
                for stats in [false, true] {
                    settings.typingStatsEnabled = stats
                    settings.incognitoModeEnabled = incognito
                    let context = TypingStatsRecordingContext(settings: settings, isSecureField: secure)
                    XCTAssertEqual(
                        KeyboardInputPrivacyPolicy.allowsTypingStatsRecording(
                            isSecureField: secure, isIncognito: incognito, isTypingStatsEnabled: stats
                        ),
                        context.allowsRecording,
                        "call-site gate must match TypingStatsStore gate"
                    )
                }
            }
        }
    }

    // MARK: - 快速撤销与选择撤销

    func testSelectionUndoAndQuickUndoAreBlockedInPrivateContext() {
        XCTAssertTrue(KeyboardInputPrivacyPolicy.allowsSelectionUndoCreation(isPrivateInputContext: false))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsSelectionUndoCreation(isPrivateInputContext: true))
        XCTAssertTrue(KeyboardInputPrivacyPolicy.allowsQuickUndoExecution(isPrivateInputContext: false))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsQuickUndoExecution(isPrivateInputContext: true))
    }

    func testQuickUndoLearningRequiresBothNonPrivateAndLearningConsent() {
        XCTAssertTrue(KeyboardInputPrivacyPolicy.allowsQuickUndoLearning(
            isPrivateInputContext: false, allowsPersonalLearningMutation: true
        ))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsQuickUndoLearning(
            isPrivateInputContext: true, allowsPersonalLearningMutation: true
        ))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsQuickUndoLearning(
            isPrivateInputContext: false, allowsPersonalLearningMutation: false
        ))
        XCTAssertFalse(KeyboardInputPrivacyPolicy.allowsQuickUndoLearning(
            isPrivateInputContext: true, allowsPersonalLearningMutation: false
        ))
    }
}
