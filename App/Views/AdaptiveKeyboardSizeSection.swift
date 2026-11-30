import SwiftUI

struct AdaptiveKeyboardSizeSection: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("按键区高度", value: "\(Int(appState.settings.keyboardBodyHeight)) pt")
                Slider(value: $appState.settings.keyboardHeightOffset, in: -12...24, step: 1)
                    .accessibilityLabel("按键高度微调")
            }
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("按键间距", value: String(format: "%.0f%%", appState.settings.keySpacingScale * 100))
                Slider(value: $appState.settings.keySpacingScale, in: 0.75...1.25, step: 0.05)
                    .accessibilityLabel("按键间距比例")
                Text("同一宽度内，间距小一点，键面就宽一点。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("候选字大小", value: String(format: "%.1f pt", appState.settings.candidateFontSize))
                Slider(value: $appState.settings.candidateFontSize, in: 14...22, step: 0.5)
                    .accessibilityLabel("候选文字大小")
            }
            Button("恢复标准尺寸") {
                appState.settings.keyboardHeightOffset = 0
                appState.settings.keySpacingScale = 1
                appState.settings.candidateFontSize = 16.5
            }
        } header: {
            Text("按键尺寸")
        } footer: {
            Text(appState.settings.elderCareModeEnabled
                 ? "大字关怀模式保留固定尺寸，关闭后可微调。"
                 : "手动调整后，该项暂停 AI 自动修改。自动试调只在样本足够时小幅进行，可在 AI 托管页恢复。高度不含候选栏与独立数字行。")
        }
        .disabled(appState.settings.elderCareModeEnabled)
    }
}
