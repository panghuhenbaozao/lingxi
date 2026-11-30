import SwiftUI
import UIKit

/// 基础启用与可选能力分开：个人签名、离线使用不需要先登录或配置 AI。
struct OnboardingGuideView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private var hasKeyboardEvidence: Bool {
        appState.keyboardHeartbeat != nil || appState.configTransferState.receipt != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(Color(Design.Palette.accent))
                        Text("先打出第一句话")
                            .font(.largeTitle.weight(.bold))
                        Text("只需添加并切换键盘。其他权限留到需要时再开。")
                            .font(.subheadline)
                            .foregroundStyle(Color(Design.Palette.stone))
                    }
                    LXCard {
                        VStack(alignment: .leading, spacing: 24) {
                            step("1", title: "添加灵犀键盘", done: appState.isKeyboardEnabled,
                                 detail: "打开系统设置 → 通用 → 键盘 → 键盘 → 添加新键盘，选择「灵犀输入法」。")
                            Button {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            } label: {
                                Label("打开系统设置", systemImage: "arrow.up.forward.app")
                            }
                            .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
                            step("2", title: "切换并试打", done: hasKeyboardEvidence,
                                 detail: "返回这里的试打框，长按地球图标选择「灵犀输入法」，输入一句话。系统密码框可能不允许第三方键盘。")
                            Button("返回试打") {
                                appState.requestedTab = 0
                                dismiss()
                            }
                            .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("可选：完全访问")
                            .font(.headline)
                        Text("需要联网 AI、剪贴板或个人签名下的配置传递时，在灵犀键盘设置里允许完全访问。不开启也可以离线打字。照片、位置和麦克风另按功能授权。")
                            .font(.subheadline)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !AppGroup.isAvailable {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("你正在使用独立沙盒")
                                .font(.headline)
                            Text("这与当前签名和权限有关，不影响键盘使用内置词库。App 修改设置后，使用本机配置交接；也可以在键盘快捷设置中直接调整。未收到键盘确认时，App 不会把未知权限显示成已开启。")
                                .font(.subheadline)
                                .foregroundStyle(Color(Design.Palette.stone))
                                .fixedSize(horizontal: false, vertical: true)
                            Button("查看个人签名配置交接") {
                                dismiss()
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 350_000_000)
                                    appState.showConfigurationTransfer = true
                                }
                            }
                            .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                        }
                    }
                }
                .lxReadableWidth()
                .padding(20)
            }
            .background(Color(Design.Palette.surface))
            .navigationTitle("启用键盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onAppear { appState.refreshAll() }
            .onChange(of: scenePhase) { phase in
                if phase == .active { appState.refreshAll() }
            }
        }
    }

    private func step(_ number: String, title: String, done: Bool, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if done { Image(systemName: "checkmark") }
                else { Text(number) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(done ? Color(Design.Palette.success) : Color(Design.Palette.accent))
            .frame(width: 30, height: 30)
            .background(Color(Design.Palette.surface), in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
