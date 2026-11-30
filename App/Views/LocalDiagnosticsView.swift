import SwiftUI
import UIKit

/// 可在分享前检查的本机诊断：不包含输入正文、剪贴板、API 地址、密钥或账号标识。
struct LocalDiagnosticsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var report = ""

    var body: some View {
        List {
            Section {
                Text("先检查状态，再决定是否分享")
                    .font(.headline)
                Text("以下诊断只包含版本、系统、共享目录和功能状态，不读取你的输入内容或密钥。点击刷新只检查本机，不会发送网络请求。")
                    .font(.subheadline)
                    .foregroundStyle(Color(Design.Palette.stone))
            }
            Section("当前环境") {
                LabeledContent("配置路径", value: AppGroup.isAvailable ? "共享目录" : "独立沙盒 · 本机交接")
                LabeledContent("键盘报告", value: appState.keyboardHeartbeat == nil ? "未收到共享报告" : "已收到共享报告")
                LabeledContent("本机交接", value: appState.configTransferStatus.title)
                LabeledContent("AI 配置", value: appState.aiConfig.isConfigured ? "已填写，连接需实测" : "未填写，不影响打字")
            }
            Section("恢复路径") {
                Button("打开配置交接") { appState.showConfigurationTransfer = true }
                NavigationLink("备份或恢复本机资料") { BackupSettingsView() }
                Text("个人签名续签请尽量保留原 Bundle ID。卸载、改签名标识或更换签名工具前先备份；沙盒隔离时，App 的备份不等于键盘私有资料的备份。")
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.stone))
            }
            Section {
                Text(report)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("diagnostics.report")
                Button("刷新本机诊断") { refreshReport() }
                if !report.isEmpty {
                    ShareLink(item: report) {
                        Label("检查后分享诊断", systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text("可分享的内容")
            } footer: {
                Text("截图或描述问题时，请先遮挡输入原文、口令与个人资料。语音和截图能力受系统、权限及后台状态影响，需要在实际设备验证。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("本机诊断与支持")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshReport() }
    }

    private func refreshReport() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let heartbeat = KeyboardPermissionHeartbeat.load()
        let permission = heartbeat.map { $0.hasFullAccess ? "reported-enabled" : "reported-disabled" } ?? "unknown"
        report = """
        Lingxi local diagnostics
        Version: \(version) (\(build))
        System: \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)
        Device family: \(UIDevice.current.model)
        Storage mode: \(AppGroup.isAvailable ? "shared-container" : "isolated-sandbox")
        Container resolution: \(AppGroup.resolutionSource)
        Keyboard full access: \(permission)
        Configuration transfer: \(appState.configTransferStatus.title)
        AI configured in app: \(appState.aiConfig.isConfigured)
        Input scheme: \(appState.settings.inputScheme.rawValue)
        Layout: \(appState.settings.layoutMode.rawValue)
        Incognito: \(appState.settings.incognitoModeEnabled)
        No input text, clipboard content, credentials, endpoint or account ID included.
        """
    }
}
