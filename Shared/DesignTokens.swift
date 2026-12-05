import SwiftUI
import UIKit

extension UIColor {
    /// 解析 `#RRGGBB` 或 `#RRGGBBAA`。
    convenience init(hex: String) {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&value)
        switch clean.count {
        case 6:
            self.init(
                red: CGFloat((value >> 16) & 0xFF) / 255.0,
                green: CGFloat((value >> 8) & 0xFF) / 255.0,
                blue: CGFloat(value & 0xFF) / 255.0,
                alpha: 1.0
            )
        case 8:
            self.init(
                red: CGFloat((value >> 24) & 0xFF) / 255.0,
                green: CGFloat((value >> 16) & 0xFF) / 255.0,
                blue: CGFloat((value >> 8) & 0xFF) / 255.0,
                alpha: CGFloat(value & 0xFF) / 255.0
            )
        default:
            self.init(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
        }
    }
}

/// 灵犀 v2 统一设计系统——minimax 风格「极简白」与 Apple HIG 暗色三层高程。
/// `DESIGN.md` 是人读说明。
///
/// 色板全部是动态色：亮色为极简白（page #F4F5F7 → card/canvas #FFFFFF → inset surface #F4F5F7），
/// 暗色为标准三层深邃墨玉（page #000000 → card/canvas #1C1C1E → inset surface #2C2C2E）。
/// 键盘扩展不引用本枚举（只用 `KeyboardTheme`），所以暗色映射不会把键盘卡面变黑。
enum Design {
    enum Palette {
        /// 页面最底层分组底色（所有 5 个主 Tab 与分组滚动页统一使用）
        static let page = dynamic(light: "#F4F5F7", dark: "#000000")
        /// 一级悬浮卡片底色（LXCard / LXGroupCard）
        static let canvas = dynamic(light: "#FFFFFF", dark: "#1C1C1E")
        static let canvasTop = dynamic(light: "#FFFFFF", dark: "#1C1C1E")
        static let canvasBottom = dynamic(light: "#FFFFFF", dark: "#1C1C1E")
        /// 卡片内部次级控件 / 输入框 / 胶囊底色
        static let surface = dynamic(light: "#F4F5F7", dark: "#2C2C2E")
        static let surfaceSoft = dynamic(light: "#ECEEF2", dark: "#3A3A3C")
        static let hairline = dynamic(light: "#E6E8ED", dark: "#3A3A3E")
        static let hairlineSoft = dynamic(light: "#F0F1F4", dark: "#2C2C2E")
        static let ink = dynamic(light: "#111214", dark: "#F5F5F7")
        static let inkStrong = dynamic(light: "#000000", dark: "#FFFFFF")
        static let charcoal = dynamic(light: "#1F2328", dark: "#E5E5EA")
        static let slate = dynamic(light: "#4B5563", dark: "#C7C7CC")
        static let steel = dynamic(light: "#5F6672", dark: "#AEAEB2")
        static let stone = dynamic(light: "#6B7280", dark: "#9A9AA3")
        static let muted = dynamic(light: "#9CA3AF", dark: "#63636B")
        static let success = dynamic(light: "#15803D", dark: "#34D399")
        static let error = dynamic(light: "#DC2626", dark: "#F87171")
        static let warning = dynamic(light: "#D97706", dark: "#FBBF24")
        static let accent = dynamic(light: "#2F5BFF", dark: "#5B82FF")
        static let accentSoft = dynamic(light: "#EEF2FF", dark: "#1A2444")
        static let accentText = UIColor(hex: "#FFFFFF")
        static let keyPressed = dynamic(light: "#E5E7EB", dark: "#3A3A3C")

        /// 键盘卡面固定纯白：暗色系统下也保持白键盘（DESIGN.md §8）。
        static let keyboardCanvas = UIColor(hex: "#FFFFFF")

        /// 实底按钮不能固定白字：深色模式的 ink 为浅色，强调色也需要按对比度选择文字。
        static func actionText(on background: UIColor) -> UIColor {
            UIColor { traits in
                let resolved = background.resolvedColor(with: traits)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else { return .label }
                func linear(_ channel: CGFloat) -> Double {
                    let value = Double(channel)
                    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
                let whiteContrast = 1.05 / (luminance + 0.05)
                let blackContrast = (luminance + 0.05) / 0.05
                return whiteContrast >= blackContrast ? .white : .black
            }
        }

        private static func dynamic(light: String, dark: String) -> UIColor {
            UIColor { traits in
                traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
            }
        }
    }

    enum Radius {
        static let card: CGFloat = 18
        static let cardSmall: CGFloat = 12
        static let input: CGFloat = 10
        static let full: CGFloat = 9999
    }

    enum Spacing {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum TypeScale {
        static let display = Font.largeTitle.weight(.bold)
        static let title = Font.title2.weight(.bold)
        static let headline = Font.headline
        static let body = Font.body
        static let callout = Font.callout
        static let footnote = Font.footnote
        static let caption = Font.caption
        static let mono = Font.system(.body, design: .monospaced)
    }

    enum Motion {
        static let press = Animation.spring(response: 0.18, dampingFraction: 0.86)
        static let appear = Animation.spring(response: 0.32, dampingFraction: 0.88)
        static let toast = Animation.easeOut(duration: 0.22)
    }

    enum HitTarget {
        static let minimum: CGFloat = 44
    }
}
