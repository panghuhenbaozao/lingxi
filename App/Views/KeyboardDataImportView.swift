import SwiftUI

/// 隔离沙盒下，较大的回执放在本机剪贴板，由用户点系统粘贴按钮交给 App；App 不会自己读取剪贴板。
struct KeyboardDataImportView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var resultMessage: String?
    @State private var resultOK = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("从键盘带回统计", systemImage: "arrow.down.doc")
                            .font(.headline)
                        Text("键盘已把字数、时长、时段和 AI 用量复制到本机剪贴板，10 分钟内有效。点下面的「粘贴」交给 App。")
                            .fixedSize(horizontal: false, vertical: true)
                        Text("回执里没有输入内容、密钥和剪贴板原文。同一份回执粘贴多次不会重复计数。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                    PasteButton(payloadType: String.self) { values in
                        guard let text = values.first else { return }
                        let outcome = appState.importKeyboardText(text)
                        resultOK = outcome.ok
                        resultMessage = outcome.message
                    }
                    .accessibilityLabel("粘贴键盘带回的数据")
                }

                if let resultMessage {
                    Section {
                        Label(resultMessage, systemImage: resultOK ? "checkmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(resultOK ? Color(Design.Palette.success) : Color(Design.Palette.error))
                            .fixedSize(horizontal: false, vertical: true)
                        if resultOK {
                            NavigationLink {
                                TypingStatsView()
                            } label: {
                                Label("查看打字统计", systemImage: "chart.bar")
                            }
                        }
                    }
                }

                if let suggestion = appState.keyboardServiceSuggestion {
                    Section("键盘 AI 服务不一致") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("键盘正在使用「\(suggestion.serviceName)」，App 当前使用的是「\(appState.aiConfig.activeServiceName)」。不切换也没关系，两边可以各用各的。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 10) {
                                Button("App 也切换过去") {
                                    appState.acceptKeyboardServiceSuggestion(suggestion)
                                    resultOK = true
                                    resultMessage = "已将 App 切换到「\(suggestion.serviceName)」。"
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: true))
                                Button("保持不变") {
                                    appState.keyboardServiceSuggestion = nil
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("怎么带回") {
                    Text("1. 在任意输入框切到灵犀键盘，打开快捷设置。")
                    Text("2. 点最上面「今天 … 字 · 本周 … 字」那一行。")
                    Text("3. 回到这里点「粘贴」。键盘复制需要「允许完全访问」，没开时先到系统设置里打开。")
                }
                .font(.subheadline)
            }
            .navigationTitle("带回键盘数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
