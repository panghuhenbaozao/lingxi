import XCTest

/// P0-5 语音识别端侧隐私策略纯逻辑回归测试。
final class SpeechRecognitionPrivacyPolicyP0Tests: XCTestCase {
    private typealias Policy = SpeechRecognitionPrivacyPolicy

    // MARK: - 组合 1：支持离线模型 + 护盾开启 → 强制 on-device

    func testOnDeviceSupportedWithShieldEnabledForcesOnDevice() {
        let decision = Policy.decision(supportsOnDeviceRecognition: true, privacyShieldEnabled: true)
        XCTAssertEqual(decision, .allowed(requiresOnDeviceRecognition: true))
        XCTAssertEqual(decision.requiresOnDeviceRecognition, true)
        XCTAssertNil(decision.blockedReason)
    }

    // MARK: - 组合 2：支持离线模型 + 护盾关闭 → 仍强制 on-device（不回落在线）

    func testOnDeviceSupportedWithShieldDisabledStillForcesOnDevice() {
        let decision = Policy.decision(supportsOnDeviceRecognition: true, privacyShieldEnabled: false)
        XCTAssertEqual(decision, .allowed(requiresOnDeviceRecognition: true))
        XCTAssertEqual(decision.requiresOnDeviceRecognition, true)
        XCTAssertNil(decision.blockedReason)
    }

    // MARK: - 组合 3：无离线模型 + 护盾开启 → fail closed

    func testOnDeviceUnsupportedWithShieldEnabledBlocksWithReason() {
        let decision = Policy.decision(supportsOnDeviceRecognition: false, privacyShieldEnabled: true)
        guard case .blocked(let reason) = decision else {
            return XCTFail("隐私护盾开启且无离线模型时必须拦截，实际为 \(decision)")
        }
        XCTAssertNil(decision.requiresOnDeviceRecognition)
        XCTAssertEqual(decision.blockedReason, reason)
        XCTAssertFalse(reason.isEmpty)
        XCTAssertTrue(reason.contains("离线"))
        XCTAssertTrue(reason.contains("隐私护盾"))
        XCTAssertTrue(reason.contains("Apple"))
        XCTAssertTrue(reason.contains("发送"))
    }

    // MARK: - 组合 4：无离线模型 + 护盾关闭 → 允许在线但明确标注 false

    func testOnDeviceUnsupportedWithShieldDisabledAllowsOnlineFallback() {
        let decision = Policy.decision(supportsOnDeviceRecognition: false, privacyShieldEnabled: false)
        XCTAssertEqual(decision, .allowed(requiresOnDeviceRecognition: false))
        XCTAssertEqual(decision.requiresOnDeviceRecognition, false)
        XCTAssertNil(decision.blockedReason)
    }

    // MARK: - 穷举 4 种组合的决策矩阵

    func testDecisionMatrixAllFourCombinations() {
        let matrix: [(Bool, Bool, Policy.Decision)] = [
            (true, true, .allowed(requiresOnDeviceRecognition: true)),
            (true, false, .allowed(requiresOnDeviceRecognition: true)),
            (false, true, .blocked(reason: Policy.blockedReasonNoOnDeviceModel)),
            (false, false, .allowed(requiresOnDeviceRecognition: false))
        ]
        for (supports, shield, expected) in matrix {
            XCTAssertEqual(
                Policy.decision(supportsOnDeviceRecognition: supports, privacyShieldEnabled: shield),
                expected,
                "supports=\(supports) shield=\(shield)"
            )
        }
    }

    // MARK: - 仅在护盾开启且无离线模型时才会拦截

    func testBlockedOnlyWhenUnsupportedAndShieldOn() {
        for supports in [true, false] {
            for shield in [true, false] {
                let decision = Policy.decision(supportsOnDeviceRecognition: supports, privacyShieldEnabled: shield)
                let isBlocked: Bool
                if case .blocked = decision { isBlocked = true } else { isBlocked = false }
                XCTAssertEqual(isBlocked, !supports && shield, "supports=\(supports) shield=\(shield)")
            }
        }
    }

    // MARK: - 允许分支的 requiresOnDeviceRecognition 恒等于 supportsOnDeviceRecognition

    func testAllowedDecisionMatchesOnDeviceSupport() {
        for supports in [true, false] {
            for shield in [true, false] {
                let decision = Policy.decision(supportsOnDeviceRecognition: supports, privacyShieldEnabled: shield)
                if let value = decision.requiresOnDeviceRecognition {
                    XCTAssertEqual(value, supports, "supports=\(supports) shield=\(shield)")
                }
            }
        }
    }

    // MARK: - 在线兜底披露文案

    func testOnlineFallbackDisclosureIsNonEmptyAndAccurate() {
        let disclosure = Policy.onlineFallbackDisclosure
        XCTAssertFalse(disclosure.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertTrue(disclosure.contains("Apple"))
        XCTAssertTrue(disclosure.contains("在线"))
        XCTAssertTrue(disclosure.contains("音频"))
        XCTAssertTrue(disclosure.contains("隐私护盾"))
        XCTAssertNotEqual(disclosure, Policy.blockedReasonNoOnDeviceModel)
    }

    func testBlockedReasonDoesNotClaimOnlineRecognitionWillHappen() {
        let reason = Policy.blockedReasonNoOnDeviceModel
        XCTAssertTrue(reason.contains("不会"))
        XCTAssertTrue(reason.contains("下载"))
        XCTAssertTrue(reason.contains("关闭隐私护盾"))
    }
}
