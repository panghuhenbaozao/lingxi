import CoreGraphics
import Foundation

/// 26 键与九键共用的水平单手布局；窄屏回退全宽时不保留侧栏偏移。
struct KeyboardHandednessLayout {
    /// 侧栏会从键盘网格中扣除 46/48pt；在较窄设备上启用它会让 QWERTY 首行键骤缩。
    /// 400pt 起，当前键间距公式仍可保留约 28pt 的首行键宽；更窄时优先保证按键舒适度。
    static let minimumOneHandedWidth: CGFloat = 400

    let gridX: CGFloat
    let gridWidth: CGFloat
    let railX: CGFloat
    let railWidth: CGFloat

    var isOneHanded: Bool { railWidth > 0 }

    init(width: CGFloat, handedness: HandednessMode, sideRailWidth: CGFloat) {
        guard handedness != .full, width >= Self.minimumOneHandedWidth else {
            gridX = 0
            gridWidth = width
            railX = 0
            railWidth = 0
            return
        }
        railWidth = sideRailWidth
        gridWidth = width - sideRailWidth - 8
        switch handedness {
        case .full:
            gridX = 0
            railX = 0
        case .left:
            gridX = 0
            railX = gridWidth + 4
        case .right:
            gridX = sideRailWidth + 8
            railX = 4
        }
    }
}
