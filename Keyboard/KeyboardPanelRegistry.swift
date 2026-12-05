import UIKit

/// 键盘扩展懒创建与懒挂载面板注册表：统一追踪已实例化/已挂载面板，并协调遵守 Reduce Motion 的显隐过渡。
final class KeyboardPanelRegistry {
    enum Slot: Hashable {
        case t9Canvas
        case numberPad
        case expandedCandidates
        case emojiPanel
        case clipboardPanel
        case aiPanel
        case voicePanel
        case screenshotPanel
        case quickSettingsPanel
        case editPadPanel
    }

    private var createdSlots = Set<Slot>()
    private var mountedViewIDs = Set<ObjectIdentifier>()

    func markCreated(_ slot: Slot) {
        createdSlots.insert(slot)
    }

    func isCreated(_ slot: Slot) -> Bool {
        createdSlots.contains(slot)
    }

    func mountIfNeeded(_ panel: UIView, inside container: UIView) {
        let oid = ObjectIdentifier(panel)
        guard mountedViewIDs.insert(oid).inserted else { return }
        panel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            panel.topAnchor.constraint(equalTo: container.topAnchor),
            panel.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    func applyVisibility(_ panel: UIView, visible: Bool, animated: Bool = false) {
        if !visible {
            panel.layer.removeAllAnimations()
            panel.alpha = 1
            panel.isHidden = true
            return
        }

        let wasHidden = panel.isHidden
        panel.isHidden = false
        guard animated && !UIAccessibility.isReduceMotionEnabled else {
            // Preserve any in-flight fade-in triggered by a panel transition.
            if wasHidden || panel.layer.animationKeys()?.isEmpty != false {
                panel.alpha = 1
            }
            return
        }

        if wasHidden {
            panel.alpha = 0
            UIView.animate(
                withDuration: 0.12,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                panel.alpha = 1
            }
        } else if panel.layer.animationKeys()?.isEmpty != false {
            panel.alpha = 1
        }
    }
}
