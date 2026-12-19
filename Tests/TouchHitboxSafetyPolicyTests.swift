import XCTest
import UIKit

/// 26 键动态热区的安全边界。每条用例对应一种「不能制造新误触」的真实场景。
final class TouchHitboxSafetyPolicyTests: XCTestCase {

    // MARK: - resolve：键缝归属仲裁

    private func contender(
        _ id: String,
        raw: CGFloat,
        biasedValidNext: Bool = false
    ) -> TouchHitboxSafetyPolicy.Contender<String> {
        TouchHitboxSafetyPolicy.Contender(
            candidate: id,
            rawDist: raw,
            biasedDist: biasedValidNext ? raw * TouchHitboxSafetyPolicy.validNextLetterBias : raw,
            isBiasedValidNext: biasedValidNext
        )
    }

    func testResolveReturnsNilForEmptyInput() {
        XCTAssertNil(TouchHitboxSafetyPolicy.resolve([TouchHitboxSafetyPolicy.Contender<String>]()) { $0 })
    }

    func testNearestKeyWinsWhenNoBiasApplies() {
        let n = contender("n", raw: 10)
        let m = contender("m", raw: 14)
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([m, n]) { $0 }, "n", "无偏置时几何最近者胜，与入参顺序无关")
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([n, m]) { $0 }, "n")
    }

    func testValidNextLetterWinsNarrowGapInKeySeam() {
        // 落点略靠近 m（原始 10），但 n 是合法续键（原始 11）：键缝里应改判 n。
        let m = contender("m", raw: 10)
        let n = contender("n", raw: 11, biasedValidNext: true)
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([m, n]) { $0 }, "n")
    }

    func testClearNeighborTapIsNeverStolenByValidNextLetter() {
        // 用户瞄准 m（原始 10），n 是合法续键但明显更远（原始 16）。
        // 16 / 10 = 1.6 > maxBiasOverturnRatio：偏置不得翻盘。
        let m = contender("m", raw: 10)
        let n = contender("n", raw: 16, biasedValidNext: true)
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([m, n]) { $0 }, "m", "瞄准明显是邻键时，合法续键偏置必须让位")
    }

    func testOverturnBoundaryIsInclusiveAtTheCap() {
        // 边界必须取在「偏置后能胜出」的可达区间内：d < r / bias ≈ 1.163·r。
        // 以 m = 10 为基准，n = 11.0 恰为 1.10 倍上限。
        let m = contender("m", raw: 10)
        let atLimit = contender("n", raw: 10 * TouchHitboxSafetyPolicy.maxBiasOverturnRatio, biasedValidNext: true)
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([m, atLimit]) { $0 }, "n", "恰好等于上限：允许翻盘（判定为 > 才拒绝）")
        let justOver = contender("n", raw: 10 * TouchHitboxSafetyPolicy.maxBiasOverturnRatio + 0.01, biasedValidNext: true)
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([m, justOver]) { $0 }, "m", "刚超过上限：拒绝翻盘")
    }

    func testSafetyCapIsActuallyReachable() {
        // 回归守卫：上限若 ≥ 1 / bias 就永远不触发，安全边界会悄悄失效。
        // （曾误设为 1.25，而合法续键最远只到 1.163·r，边界形同虚设。）
        XCTAssertLessThan(
            TouchHitboxSafetyPolicy.maxBiasOverturnRatio,
            1 / TouchHitboxSafetyPolicy.validNextLetterBias,
            "翻盘上限必须小于 1/折扣，否则永远无法触发"
        )
        // 并用一组真实数值证明边界确实会拦截：
        let m = contender("m", raw: 10)
        let beyondBiasReachButUnderOldCap = contender("n", raw: 11.2, biasedValidNext: true) // 1.12 倍，旧上限 1.25 放行
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([m, beyondBiasReachButUnderOldCap]) { $0 }, "m")
    }

    func testBiasedKeyThatIsAlsoNearestWins() {
        // 合法续键本身就是最近者：不涉及翻盘，直接胜出。
        let m = contender("m", raw: 12)
        let n = contender("n", raw: 8, biasedValidNext: true)
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([m, n]) { $0 }, "n")
    }

    func testExactTieIsBrokenDeterministicallyByID() {
        let a = contender("a", raw: 10)
        let b = contender("b", raw: 10)
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([b, a]) { $0 }, "a", "平手按 id 决胜，结果与遍历顺序无关")
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([a, b]) { $0 }, "a")
    }

    func testZeroDistanceNeverDividesByZero() {
        let hit = contender("hit", raw: 0)
        let other = contender("other", raw: 5, biasedValidNext: true)
        XCTAssertEqual(TouchHitboxSafetyPolicy.resolve([hit, other]) { $0 }, "hit", "落点恰在键框上时不得因除零崩溃或误判")
    }

    // MARK: - 核心命中区：落点在内圈里就忠实命中，不进入任何仲裁

    private let keyRect = CGRect(x: 100, y: 200, width: 36, height: 44)

    func testCoreHitRectIsInsetOnAllFourSides() {
        let core = TouchHitboxSafetyPolicy.coreHitRect(for: keyRect)
        XCTAssertEqual(core.minX, keyRect.minX + TouchHitboxSafetyPolicy.coreHitInset, accuracy: 1e-9)
        XCTAssertEqual(core.maxX, keyRect.maxX - TouchHitboxSafetyPolicy.coreHitInset, accuracy: 1e-9)
        XCTAssertEqual(core.minY, keyRect.minY + TouchHitboxSafetyPolicy.coreHitInset, accuracy: 1e-9)
        XCTAssertEqual(core.maxY, keyRect.maxY - TouchHitboxSafetyPolicy.coreHitInset, accuracy: 1e-9)
    }

    func testCenterOfTheKeyIsAlwaysACoreHit() {
        XCTAssertTrue(TouchHitboxSafetyPolicy.coreHitRect(for: keyRect).contains(CGPoint(x: keyRect.midX, y: keyRect.midY)))
    }

    func testPointJustInsideTheEdgeIsNotACoreHit() {
        // 落点贴着键框（距边 1pt < 2pt 缩进）：属于键缝，交给仲裁，不被直接判给这个键。
        let core = TouchHitboxSafetyPolicy.coreHitRect(for: keyRect)
        XCTAssertFalse(core.contains(CGPoint(x: keyRect.minX + 1, y: keyRect.midY)), "左边缘")
        XCTAssertFalse(core.contains(CGPoint(x: keyRect.maxX - 1, y: keyRect.midY)), "右边缘")
        XCTAssertFalse(core.contains(CGPoint(x: keyRect.midX, y: keyRect.minY + 1)), "上边缘")
        XCTAssertFalse(core.contains(CGPoint(x: keyRect.midX, y: keyRect.maxY - 1)), "下边缘")
    }

    func testPointJustInsideTheCoreCountsAsCoreHit() {
        let core = TouchHitboxSafetyPolicy.coreHitRect(for: keyRect)
        XCTAssertTrue(core.contains(CGPoint(x: keyRect.minX + TouchHitboxSafetyPolicy.coreHitInset + 0.01, y: keyRect.midY)))
        XCTAssertTrue(core.contains(CGPoint(x: keyRect.maxX - TouchHitboxSafetyPolicy.coreHitInset - 0.01, y: keyRect.midY)))
    }

    func testCoreHitNeverExtendsBeyondTheVisibleKey() {
        // 校准与偏置只能缩小可直接命中的范围，绝不能让核心区跑到视觉键框之外去抢邻键的落点。
        let core = TouchHitboxSafetyPolicy.coreHitRect(for: keyRect)
        XCTAssertTrue(keyRect.contains(core))
    }

    func testCoreHitInsetIsPositiveButSmall() {
        XCTAssertGreaterThan(TouchHitboxSafetyPolicy.coreHitInset, 0, "没有缩进就没有给校准留缓冲")
        XCTAssertLessThan(TouchHitboxSafetyPolicy.coreHitInset, 6, "缩进过大会让核心区过小、忠实命中的范围被侵蚀")
    }

    func testProtectedKeyCannotBeClaimedByNearestFallbackOutsideItsVisibleRect() {
        XCTAssertFalse(TouchHitboxSafetyPolicy.shouldAllowNearestFallback(
            isProtectedKey: true,
            pointInsideVisibleRect: false
        ))
        XCTAssertTrue(TouchHitboxSafetyPolicy.shouldAllowNearestFallback(
            isProtectedKey: true,
            pointInsideVisibleRect: true
        ))
        XCTAssertTrue(TouchHitboxSafetyPolicy.shouldAllowNearestFallback(
            isProtectedKey: false,
            pointInsideVisibleRect: false
        ))
    }

    // MARK: - 连打期间冻结快照

    func testSnapshotIsFrozenDuringRolloverWindow() {
        XCTAssertTrue(TouchHitboxSafetyPolicy.shouldFreezeSnapshot(
            lastCommitAt: 100, now: 100 + TouchHitboxSafetyPolicy.rolloverFreezeWindow - 0.01))
        XCTAssertFalse(TouchHitboxSafetyPolicy.shouldFreezeSnapshot(
            lastCommitAt: 100, now: 100 + TouchHitboxSafetyPolicy.rolloverFreezeWindow))
    }

    func testSnapshotIsNotFrozenWithoutPriorCommit() {
        XCTAssertFalse(TouchHitboxSafetyPolicy.shouldFreezeSnapshot(lastCommitAt: nil, now: 100), "首次击键前没有可冻结的参照")
    }

    func testClockGoingBackwardsDoesNotFreezeForever() {
        XCTAssertFalse(TouchHitboxSafetyPolicy.shouldFreezeSnapshot(lastCommitAt: 200, now: 100),
                       "时钟回拨（now < lastCommitAt）不得导致永久冻结")
    }

    // MARK: - 采样排除规则

    func testPlainLetterTapIsRecorded() {
        XCTAssertTrue(TouchHitboxSafetyPolicy.shouldRecordLetterSample(
            isLetterKey: true, isSecureField: false, isIncognito: false, learningEnabled: true,
            longPressTriggered: false, flicked: false, glideActive: false, wasRolloverCommit: false))
    }

    func testEveryDisqualifyingConditionExcludesTheSample() {
        let base: (Bool, Bool, Bool, Bool, Bool, Bool, Bool) -> Bool = { secure, incog, learning, longPress, flick, glide, rollover in
            TouchHitboxSafetyPolicy.shouldRecordLetterSample(
                isLetterKey: true, isSecureField: secure, isIncognito: incog, learningEnabled: learning,
                longPressTriggered: longPress, flicked: flick, glideActive: glide, wasRolloverCommit: rollover)
        }
        XCTAssertFalse(base(true, false, true, false, false, false, false), "密码框：隐私")
        XCTAssertFalse(base(false, true, true, false, false, false, false), "无痕模式：隐私")
        XCTAssertFalse(base(false, false, false, false, false, false, false), "学习已关闭")
        XCTAssertFalse(base(false, false, true, true, false, false, false), "长按选字：落点不代表手型")
        XCTAssertFalse(base(false, false, true, false, true, false, false), "上下滑取副字符：落点不代表手型")
        XCTAssertFalse(base(false, false, true, false, false, true, false), "滑行输入：无单键落点")
        XCTAssertFalse(base(false, false, true, false, false, false, true), "被抢先提交：抬起不代表该键意图结束")
    }

    func testNonLetterKeyIsNeverRecorded() {
        XCTAssertFalse(TouchHitboxSafetyPolicy.shouldRecordLetterSample(
            isLetterKey: false, isSecureField: false, isIncognito: false, learningEnabled: true,
            longPressTriggered: false, flicked: false, glideActive: false, wasRolloverCommit: false))
    }

    // MARK: - 常量合理性

    func testBiasConstantsAreSane() {
        XCTAssertGreaterThan(TouchHitboxSafetyPolicy.validNextLetterBias, 0)
        XCTAssertLessThan(TouchHitboxSafetyPolicy.validNextLetterBias, 1, "折扣必须 < 1 才是偏置")
        XCTAssertGreaterThan(TouchHitboxSafetyPolicy.maxBiasOverturnRatio, 1, "翻盘上限必须 > 1，否则合法续键永远无法在键缝里胜出")    }
}
