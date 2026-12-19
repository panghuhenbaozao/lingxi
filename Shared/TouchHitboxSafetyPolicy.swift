import Foundation
import UIKit

/// 26 键动态热区的安全边界与键缝归属规则。全部是纯函数，便于单元测试。
///
/// 设计约束（与 `KeyboardCanvasView.nearestKey` 的视觉约定一致）：
/// - 视觉键位永远不移动；校准与拼音偏置只影响「键缝」里的归属。
/// - 落点位于某键的核心内圈时 100% 忠实命中手指下的那个键，任何偏置都不得抢占。
///   这条由 `nearestKey` 开头的核心命中提前返回来保证——落点在内圈就直接返回，
///   根本不会进入本文件的仲裁。这里不提供「是否允许校准」之类的判定函数，避免出现无人调用的规则。
/// - 拼音合法续键偏置只作为键缝里的平手仲裁，不允许凭偏置大幅翻盘，避免制造新的误触。
enum TouchHitboxSafetyPolicy {
    /// 连打保护窗口：上一键刚提交的这段时间内不刷新校准快照，避免键位归属在快速击键中途漂移。
    static let rolloverFreezeWindow: TimeInterval = 0.12

    /// 拼音合法续键在键缝竞争中的距离折扣。数值越小偏置越强；0.86 为保守起点。
    static let validNextLetterBias: CGFloat = 0.86

    /// 核心命中内圈相对视觉键框的四边缩进量（pt）。落点在内圈里就 100% 忠实命中，不进入任何仲裁。
    static let coreHitInset: CGFloat = 2.0

    /// 一个按键的「核心命中区」。`nearestKey` 用它做第一步判定：落点在任一键的核心区内时直接命中该键。
    ///
    /// 这里的缩进是给手型校准留出的边缘缓冲——落点贴着键的边框时，归属交给键缝仲裁；
    /// 而落在内圈里的，是用户明确按向这个键，校准与拼音偏置都无权改变。
    static func coreHitRect(for keyRect: CGRect) -> CGRect {
        keyRect.insetBy(dx: coreHitInset, dy: coreHitInset)
    }

    /// 偏置翻盘上限：胜者若依赖偏置，其原始距离最多允许比原始最近者远这么多倍。
    ///
    /// 注意该上限必须小于 `1 / validNextLetterBias`（≈1.163），否则永远不会触发：
    /// 合法续键只有在 0.86·d < r 即 d < 1.163·r 时才可能在偏置后胜出，上限比这更宽就形同虚设。
    /// 取 1.10 表示：键缝里合法续键最多只允许比用户实际按向的键远 10%，再远就判定用户瞄准的是邻键。
    static let maxBiasOverturnRatio: CGFloat = 1.10

    static func shouldFreezeSnapshot(lastCommitAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastCommitAt else { return false }
        let elapsed = now - lastCommitAt
        return elapsed >= 0 && elapsed < rolloverFreezeWindow
    }

    /// 是否应把这次击键记入校准样本。以下情形的落点不代表用户的稳定手型，必须排除：
    /// 密码框 / 无痕模式（隐私）、学习关闭、长按选字、上/下滑取副字符、滑行、以及被连打抢先提交的键。
    static func shouldRecordLetterSample(
        isLetterKey: Bool,
        isSecureField: Bool,
        isIncognito: Bool,
        learningEnabled: Bool,
        longPressTriggered: Bool,
        flicked: Bool,
        glideActive: Bool,
        wasRolloverCommit: Bool
    ) -> Bool {
        isLetterKey && !isSecureField && !isIncognito && learningEnabled
            && !longPressTriggered && !flicked && !glideActive && !wasRolloverCommit
    }

    /// 危险按键（如系统键盘切换键）不应在视觉键框外参与最近邻补全，避免键缝误触触发不可逆动作。
    static func shouldAllowNearestFallback(
        isProtectedKey: Bool,
        pointInsideVisibleRect: Bool
    ) -> Bool {
        !isProtectedKey || pointInsideVisibleRect
    }

    // MARK: - 键缝归属仲裁

    struct Contender<T> {
        let candidate: T
        /// 不含任何偏置的几何距离。
        let rawDist: CGFloat
        /// 含拼音合法续键折扣后的距离。
        let biasedDist: CGFloat
        let isBiasedValidNext: Bool
    }

    /// 键缝里的落点归属仲裁：输入每个候选键的原始距离与偏置后距离，输出应命中的键。
    ///
    /// 1. 偏置后距离最小者胜（合法续键在键缝里优先）。
    /// 2. 安全边界：若胜者依赖偏置才赢，且其原始距离比原始最近者差超过 `maxBiasOverturnRatio` 倍，
    ///    则不翻盘，改判原始距离最小者。
    /// 3. 距离完全相同时按 `id` 字典序决胜，保证结果与候选遍历顺序无关。
    static func resolve<T>(_ contenders: [Contender<T>], id: (T) -> String) -> T? {
        guard !contenders.isEmpty else { return nil }
        let rawBest = contenders.min { a, b in
            a.rawDist != b.rawDist ? a.rawDist < b.rawDist : id(a.candidate) < id(b.candidate)
        }
        let biasedBest = contenders.min { a, b in
            a.biasedDist != b.biasedDist ? a.biasedDist < b.biasedDist : id(a.candidate) < id(b.candidate)
        }
        guard let rawBest, let biasedBest else { return nil }
        // 胜者没有依赖偏置（或恰好也是原始最近者）：直接采纳。
        guard biasedBest.isBiasedValidNext, biasedBest.rawDist > rawBest.rawDist else {
            return biasedBest.candidate
        }
        // 依赖偏置翻盘：原始距离远得超出上限就放弃，宁可保持几何最近。
        let overturn = biasedBest.rawDist / max(rawBest.rawDist, .leastNonzeroMagnitude)
        return overturn > maxBiasOverturnRatio ? rawBest.candidate : biasedBest.candidate
    }
}
