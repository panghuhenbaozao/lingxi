import UIKit

/// 键盘动态震动：触摸反馈、上屏、删除、方向、空格跟踪器滑动动态敲击。
/// 尊重用户「按键震动」设置（hapticStrength），关闭时全部静默；系统级振动开关由 iOS 兜底。
final class KeyboardVibrator {
    static let shared = KeyboardVibrator()

    private lazy var selectionGenerator = UISelectionFeedbackGenerator()
    private lazy var notificationGenerator = UINotificationFeedbackGenerator()
    private lazy var lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private lazy var mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private lazy var heavyGenerator = UIImpactFeedbackGenerator(style: .heavy)

    /// Settings are cached by LingxiSettings; throttle reads while honoring all feedback levels.
    private var cachedHapticStrength: HapticStrength = .light
    private var lastSettingsCheck: CFTimeInterval = 0

    private var hapticStrength: HapticStrength {
        let now = CACurrentMediaTime()
        if now - lastSettingsCheck > 0.4 {
            lastSettingsCheck = now
            cachedHapticStrength = LingxiSettings.load().hapticStrength
        }
        return cachedHapticStrength
    }

    private func selectionFeedback() {
        selectionGenerator.selectionChanged()
    }

    private func impactFeedback() {
        switch hapticStrength {
        case .off:
            break
        case .light:
            lightGenerator.impactOccurred()
            lightGenerator.prepare()
        case .medium:
            mediumGenerator.impactOccurred()
            mediumGenerator.prepare()
        case .strong:
            heavyGenerator.impactOccurred()
            heavyGenerator.prepare()
        }
    }

    private func notificationFeedback() {
        switch hapticStrength {
        case .off:
            break
        case .light:
            selectionFeedback()
        case .medium:
            notificationGenerator.notificationOccurred(.success)
            notificationGenerator.prepare()
        case .strong:
            heavyGenerator.impactOccurred()
            heavyGenerator.prepare()
        }
    }

    /// 普通按压：按设置使用轻微/适中/清脆反馈。
    func lightTap() {
        switch hapticStrength {
        case .off: break
        case .light: selectionFeedback()
        case .medium, .strong: impactFeedback()
        }
        selectionGenerator.prepare()
    }

    /// 上屏 / 语言切换 / 方向：按设置提升反馈层级。
    func mediumTap() {
        notificationFeedback()
    }

    /// 退格：使用设置中的最强反馈档位。
    func heavyTap() {
        impactFeedback()
    }

    /// 空格触控板滑动：根据设置调整反馈强度。
    func softTap() {
        switch hapticStrength {
        case .off: break
        case .light: selectionFeedback()
        case .medium, .strong: impactFeedback()
        }
    }

    /// 空格跟踪器动态敲击：每一步都按当前设置反馈。
    func spaceTick() {
        switch hapticStrength {
        case .off: break
        case .light: selectionFeedback()
        case .medium, .strong: impactFeedback()
        }
        selectionGenerator.prepare()
    }

    /// 候选词高亮移动/选中：按设置反馈。
    func candidateTick() {
        switch hapticStrength {
        case .off: break
        case .light: selectionFeedback()
        case .medium, .strong: impactFeedback()
        }
    }

    private init() {}
}
