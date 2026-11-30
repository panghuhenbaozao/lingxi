import SwiftUI

/// 同一个交接入口供首页、外观、助手和设置使用；共享与隔离沙盒均显示真实阶段。
struct ConfigurationDeliveryCard: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if !AppGroup.isAvailable {
            Button {
                appState.showConfigurationTransfer = true
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.title3)
                        .foregroundStyle(Color(Design.Palette.accent))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(appState.configTransferStatus.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("个人签名 · 本机传递，无需账号和云端")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.stone))
                }
                .padding(16)
                .background(Color(Design.Palette.accentSoft), in: RoundedRectangle(cornerRadius: Design.Radius.card))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看配置传递步骤与接收结果")
        }
    }
}

struct KeyboardConfigurationTransferView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var isPreparing = false
    @State private var message: String?
    @State private var testText = ""

    private var status: KeyboardConfigTransfer.Status { appState.configTransferStatus }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(AppGroup.isAvailable ? "配置在本机共享" : "把设置交给键盘")
                            .font(.largeTitle.weight(.bold))
                        Text(AppGroup.isAvailable
                             ? "当前签名提供共享目录。设置会保存到共享目录，切换到灵犀键盘后读取。"
                             : "你的签名没有可用的共享目录，App 与键盘各自保存资料。通过一次本机传递，让键盘收到这里的修改。")
                            .font(.subheadline)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !AppGroup.isAvailable {
                        LXCard {
                            VStack(alignment: .leading, spacing: 16) {
                                Label(status.title, systemImage: status == .confirmed ? "checkmark.circle" : "arrow.triangle.2.circlepath")
                                    .font(.headline)
                                transferStep("1", title: "复制当前配置", detail: "口令仅在本机保留 90 秒，可能包含 AI 密钥。请勿分享或粘贴到聊天。")
                                Button {
                                    Task { @MainActor in
                                        isPreparing = true
                                        defer { isPreparing = false }
                                        let result = await appState.copySideloadBridgeTokenAndSync()
                                        message = result.message
                                    }
                                } label: {
                                    HStack {
                                        if isPreparing { ProgressView().tint(.white) }
                                        Text(isPreparing ? "正在准备配置…" : "复制配置给键盘")
                                        Image(systemName: "doc.on.clipboard")
                                    }
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
                                .disabled(isPreparing)
                                .accessibilityIdentifier("transfer.copyConfiguration")

                                transferStep("2", title: "在键盘里接收", detail: "点下面的试打框，长按地球切到灵犀。在键盘的快捷设置中，点「接收 App 配置」旁的系统粘贴按钮。")
                                TextField("点此打开键盘，长按地球切换", text: $testText)
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityIdentifier("transfer.testField")
                                transferStep("3", title: "返回确认", detail: "键盘显示接收成功后，点「返回 App 确认」。若系统未允许跳转，复制接收回执，再在下方粘贴。")
                                PasteButton(payloadType: String.self) { values in
                                    guard let text = values.first,
                                          let receipt = KeyboardConfigTransfer.decodeReceipt(text),
                                          appState.acceptKeyboardReceipt(receipt) else {
                                        message = "没有收到有效回执，或回执不属于本批配置。请重新传递。"
                                        return
                                    }
                                    message = "本批配置已由键盘确认接收。你可以回到试打框检查手感。"
                                }
                                .accessibilityLabel("粘贴键盘接收回执")
                                .accessibilityIdentifier("transfer.pasteReceipt")
                            }
                        }
                    }

                    if let message {
                        Label(message, systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("transfer.result")
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("传递范围与限制")
                            .font(.headline)
                        Text("包含输入设置、外观和背景、AI 配置、自定义短语、常用语、速填名片与最多 512 条置顶专用读音；记忆笔记最多包含最近 40 篇。普通剪贴板历史和打字统计不通过此口令传递。资料采用合并导入，不会替你删除键盘本地已有资料。")
                        Text("每次在 App 修改后需要重新传递。也可以直接在键盘快捷设置中调整方案、手感和外观，立即作用于当前键盘。")
                        Text("基础离线打字无需登录或 AI 密钥。跨沙盒粘贴配置需要开启完全访问；这不代表你必须开启照片、位置或麦克风。")
                        Text("个人证书的有效期由签名工具与系统管理。续签请保留原 Bundle ID；卸载前先备份，卸载可能清除 App 和键盘各自的数据。")
                    }
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
                }
                .lxReadableWidth()
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(Design.Palette.surface))
            .navigationTitle("配置交接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { appState.configTransferState = KeyboardConfigTransfer.load() }
            .task(id: appState.configTransferState.pending?.id) {
                guard let expiry = appState.configTransferState.pending?.expiresAt else { return }
                let delay = min(95, max(0, expiry.timeIntervalSinceNow))
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                appState.refreshConfigurationDeliveryStatus()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { appState.configTransferState = KeyboardConfigTransfer.load() }
            }
        }
    }

    private func transferStep(_ number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.subheadline.weight(.semibold))
                .frame(width: 28, height: 28)
                .background(Color(Design.Palette.surface), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
