import SwiftUI

/// 在原生输入框验证真实扩展，而非把静态预览误称为键盘已生效。
struct KeyboardSettingsTryoutSection: View {
    @State private var text = ""

    var body: some View {
        Section {
            ConfigurationDeliveryCard()
            TextField("点此试打，长按地球切到灵犀", text: $text)
                .font(.body)
                .frame(minHeight: 44)
                .accessibilityIdentifier("keyboardSettingsTryout")
        } header: {
            Text("保存之后，试一试")
        } footer: {
            Text(AppGroup.isAvailable
                 ? "设置保存在共享目录。重新切到灵犀键盘，验证实际效果。"
                 : "这里保存的是 App 配置。先完成本机配置交接再试打；键盘快捷设置中的调整可直接生效。")
        }
    }
}
