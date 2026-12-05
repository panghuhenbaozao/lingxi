import SwiftUI
import UIKit

/// 可在分享前检查的本机诊断：不包含输入正文、剪贴板、API 地址、密钥或账号标识。
struct LocalDiagnosticsView: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage("lastBackupExportAt") private var lastBackupExportAt: Double = 0
    @State private var report = ""
    @State private var signingProfile: ProvisioningProfileInfo?
    @State private var reminderEnabled = SigningReminderService.isEnabled
    @State private var reminderStatusMessage: String?
    @State private var isUpdatingReminder = false
    @State private var memoryMB: Double = 0
    @State private var perfSummaries: [PerfSummary] = []
    @State private var auditDenials: [PrivacyAuditEntry] = []
    @State private var networkSnapshot = NetworkAuditSnapshot(totalExternalCount: 0, countsByCategory: [:])

    private var signingHealth: ProvisioningProfileInfo.HealthLevel {
        signingProfile?.healthLevel() ?? .unknown
    }

    private var signingTint: Color {
        switch signingHealth {
        case .healthy: return Color(Design.Palette.success)
        case .expiringSoon: return Color(Design.Palette.warning)
        case .expired: return Color(Design.Palette.error)
        case .unknown: return Color(Design.Palette.stone)
        }
    }

    private var lastBackupLabel: String {
        guard lastBackupExportAt > 0 else { return "从未备份" }
        return Date(timeIntervalSince1970: lastBackupExportAt).formatted(.relative(presentation: .named))
    }

    var body: some View {
        List {
            Section {
                Text("先检查状态，再决定是否分享")
                    .font(.headline)
                Text("以下诊断只包含版本、系统、共享目录和功能状态，不读取你的输入内容或密钥。点击刷新只检查本机，不会发送网络请求。")
                    .font(.subheadline)
                    .foregroundStyle(Color(Design.Palette.stone))
            }
            Section {
                HStack(spacing: 12) {
                    LXIconTile(
                        icon: signingHealth == .healthy ? "checkmark.seal.fill" : (signingHealth == .unknown ? "doc.badge.gearshape" : "exclamationmark.triangle.fill"),
                        tint: signingTint,
                        size: 34
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(signingHealth.badgeTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(Design.Palette.ink))
                            if signingProfile?.isLikelyFreePersonalSigning == true {
                                LXTag(text: "7 天个人签名", tint: Color(Design.Palette.accent), filled: true)
                            }
                        }
                        Text(signingProfile?.remainingSummary() ?? "未检出 embedded.mobileprovision（模拟器或未签名 IPA）")
                            .font(.footnote)
                            .foregroundStyle(signingHealth == .healthy || signingHealth == .unknown ? Color(Design.Palette.stone) : signingTint)
                    }
                }
                .padding(.vertical, 2)

                if let expires = signingProfile?.expirationDate {
                    LabeledContent("证书到期时间", value: expires.formatted(date: .abbreviated, time: .shortened))
                }
                if let profileName = signingProfile?.profileName {
                    LabeledContent("描述文件", value: profileName)
                }
                if let teamName = signingProfile?.teamName {
                    LabeledContent("签名团队", value: teamName)
                }
                LabeledContent("最近备份", value: lastBackupLabel)
                    .foregroundStyle(lastBackupExportAt > 0 ? Color(Design.Palette.ink) : Color(Design.Palette.warning))

                Toggle("到期前提醒我续签", isOn: Binding(
                    get: { reminderEnabled },
                    set: { newValue in
                        guard !isUpdatingReminder else { return }
                        isUpdatingReminder = true
                        Task { @MainActor in
                            let result = await SigningReminderService.setEnabled(newValue, profile: signingProfile)
                            reminderEnabled = result.enabled
                            reminderStatusMessage = result.message
                            isUpdatingReminder = false
                        }
                    }
                ))
                .disabled(isUpdatingReminder)

                if let msg = reminderStatusMessage {
                    Text(msg)
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                }
            } header: {
                Text("个人签名健康")
            } footer: {
                Text("到期时间与团队信息仅在本机从 embedded.mobileprovision 解析，不会写入下方可分享诊断文本，也不会上传网络。")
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
            Section {
                LabeledContent("当前内存占用", value: String(format: "%.1f MB", memoryMB))
                LabeledContent("本次会话外网请求", value: "\(networkSnapshot.totalExternalCount) 次")
                    .accessibilityIdentifier("diagnostics.externalRequests")
                ForEach(NetworkAuditCategory.allCases.filter { networkSnapshot.count(for: $0) > 0 }) { cat in
                    LabeledContent("· \(cat.displayName)", value: "\(networkSnapshot.count(for: cat)) 次")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                }
                if perfSummaries.isEmpty {
                    Text("暂无本次会话耗时采样")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                } else {
                    ForEach(perfSummaries) { item in
                        LabeledContent(item.metric, value: String(format: "P50 %.1fms · P95 %.1fms (%d)", item.p50Ms, item.p95Ms, item.count))
                    }
                }
                if auditDenials.isEmpty {
                    Text("最近无隐私门禁拦截记录")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                } else {
                    ForEach(auditDenials) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.action.displayName)
                                .font(.footnote.weight(.medium))
                            Text(PrivacyGate.message(for: entry.reason))
                                .font(.caption)
                                .foregroundStyle(Color(Design.Palette.stone))
                        }
                    }
                    Button("清空门禁记录") {
                        PrivacyGate.clearAudit()
                        auditDenials = []
                    }
                }
            } header: {
                Text("性能与隐私门禁")
            } footer: {
                Text("仅统计本机内存与耗时摘要，门禁记录不含任何输入内容。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("本机诊断与支持")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            refreshReport()
            Task { await SigningReminderService.refreshScheduledRemindersIfEnabled() }
        }
    }

    private func refreshReport() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let heartbeat = KeyboardPermissionHeartbeat.load()
        let permission = heartbeat.map { $0.hasFullAccess ? "reported-enabled" : "reported-disabled" } ?? "unknown"
        let profile = AppGroup.currentProvisioningProfile()
        signingProfile = profile
        reminderEnabled = SigningReminderService.isEnabled
        let signingSummary: String
        if let profile {
            let days = profile.remainingDays().map { "\($0)d" } ?? "unknown"
            signingSummary = "\(profile.healthLevel().rawValue) (remaining: \(days), free7d: \(profile.isLikelyFreePersonalSigning))"
        } else {
            signingSummary = "no-embedded-mobileprovision"
        }
        let netSnap = NetworkAuditTracker.snapshot()
        let rawReport = """
        Lingxi local diagnostics
        Version: \(version) (\(build))
        System: \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)
        Device family: \(UIDevice.current.model)
        Storage mode: \(AppGroup.isAvailable ? "shared-container" : "isolated-sandbox")
        Container resolution: \(AppGroup.resolutionSource)
        Signing health: \(signingSummary)
        Keyboard full access: \(permission)
        Configuration transfer: \(appState.configTransferStatus.title)
        AI configured in app: \(appState.aiConfig.isConfigured)
        Input scheme: \(appState.settings.inputScheme.rawValue)
        Layout: \(appState.settings.layoutMode.rawValue)
        Incognito: \(appState.settings.incognitoModeEnabled)
        Session external requests: \(netSnap.totalExternalCount)
        No input text, clipboard content, credentials, team name, endpoint or account ID included.
        """
        report = Redactor.redact(rawReport)
        memoryMB = Perf.currentMemoryMB()
        perfSummaries = Perf.allSummaries()
        auditDenials = PrivacyGate.recentDenials(limit: 10)
        networkSnapshot = netSnap
    }
}
