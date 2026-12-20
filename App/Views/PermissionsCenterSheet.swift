import AVFoundation
import CoreLocation
import Photos
import Speech
import SwiftUI
import UIKit

/// 权限按功能管理；未知状态不等于未授权，基础输入不依赖 AI 或可选权限。
struct PermissionsCenterSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var locationService = LiveLocationLexiconService.shared
    @State private var speechStatus = SFSpeechRecognizer.authorizationStatus()
    @State private var micPermission = AVAudioSession.sharedInstance().recordPermission
    @State private var photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var toast: String?
    @State private var requestingPermission: String?

    private var locationGranted: Bool {
        locationService.authorizationStatus == .authorizedWhenInUse || locationService.authorizationStatus == .authorizedAlways
    }

    private var photoAccessState: PermissionAccessState {
        switch photoStatus {
        case .authorized: return .authorized
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        default: return .notDetermined
        }
    }

    private var microphoneAccessState: PermissionAccessState {
        switch micPermission {
        case .granted: return .authorized
        case .denied: return .denied
        default: return .notDetermined
        }
    }

    private var speechAccessState: PermissionAccessState {
        switch speechStatus {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        default: return .notDetermined
        }
    }

    private var locationAccessState: PermissionAccessState {
        switch locationService.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        default: return .notDetermined
        }
    }

    private var fullAccessDescription: String {
        if let heartbeat = appState.keyboardHeartbeat {
            return heartbeat.hasFullAccess ? "最近一次键盘报告：已允许。更改系统设置后，请再打开键盘刷新。" : "最近一次键盘报告：未允许。基础离线输入仍可使用。"
        }
        if appState.configTransferState.receipt != nil {
            return "键盘接收配置时已允许。若之后修改过权限，请重新接收配置验证。"
        }
        return "App 尚未收到键盘报告，不能直接判断。请在系统设置检查，需要时再开启。"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("基础打字，不必全部授权", systemImage: "lock.shield")
                            .font(.title3.weight(.semibold))
                        Text("添加并切换到灵犀即可使用内置离线词库。下面的权限分别对应不同功能，可以随时跳过。")
                            .font(.subheadline)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 8)
                }
                Section("基础输入") {
                    permissionRow(icon: "keyboard", title: "灵犀键盘",
                                  detail: appState.isKeyboardEnabled ? "已检测到启用记录；可以返回首页试打。" : "系统设置 → 通用 → 键盘 → 添加新键盘。部分签名环境下 App 无法直接检测。",
                                  status: appState.isKeyboardEnabled ? "已检测" : "待验证",
                                  actionTitle: "去设置", action: openSystemSettings)
                    permissionRow(icon: "network", title: "完全访问（可选）",
                                  detail: fullAccessDescription,
                                  status: appState.isKeyboardFullAccessConfirmed ? "已报告" : "待验证",
                                  actionTitle: "去设置", action: openSystemSettings)
                }
                Section {
                    permissionRow(icon: "sparkles", title: "模型连接",
                                  detail: appState.aiConfig.isConfigured ? "App 已填写模型配置；键盘是否接收、服务是否可达需分别验证。" : "使用 AI 时再填写自己的接口。无需为基础打字配置。",
                                  status: appState.aiConfig.isConfigured ? "已填写" : "未配置",
                                  actionTitle: "管理") {
                        appState.requestedTab = 2
                        dismiss()
                    }
                    if !AppGroup.isAvailable {
                        Button {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 350_000_000)
                                appState.showConfigurationTransfer = true
                            }
                        } label: {
                            LXNavRow(icon: "arrow.left.arrow.right", title: "个人签名配置交接",
                                     subtitle: appState.configTransferStatus.title)
                        }
                    }
                } header: {
                    Text("AI 与配置交接")
                } footer: {
                    Text("没有共享目录时，App 无法直接读取键盘的权限与配置。只在收到匹配回执后显示已接收，不以复制成功代替生效。")
                }
                Section {
                    permissionRow(icon: "photo.on.rectangle", title: "照片",
                                  detail: "选择键盘背景或提供截图识别；有限访问时只能读取获准的图片。",
                                  presentation: PermissionsCenterStatus.presentation(for: photoAccessState, serviceName: "照片"),
                                  action: handlePhotoAction)
                    permissionRow(icon: "mic", title: "麦克风",
                                  detail: "在你主动使用语音功能时录音。",
                                  presentation: PermissionsCenterStatus.presentation(for: microphoneAccessState, serviceName: "麦克风"),
                                  action: handleMicrophoneAction)
                    permissionRow(icon: "waveform", title: "语音识别",
                                  detail: "将语音转为文字。键盘内录制还受 iOS、签名和后台状态限制。",
                                  presentation: PermissionsCenterStatus.presentation(for: speechAccessState, serviceName: "语音识别"),
                                  action: handleSpeechAction)
                    permissionRow(icon: "location", title: "位置",
                                  detail: "为本机词库补充附近地名。关闭后仍可使用内置地名。",
                                  presentation: PermissionsCenterStatus.presentation(for: locationAccessState, serviceName: "位置"),
                                  action: handleLocationAction)
                } header: {
                    Text("按功能开启")
                } footer: {
                    Text("每次只请求你点选的一项。已拒绝的权限需要在系统设置中修改。这里的授权状态只代表当前 App，不能保证键盘扩展获得相同能力。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("权限与可用功能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .lxToast($toast)
            .onAppear { refresh() }
            .onChange(of: scenePhase) { phase in if phase == .active { refresh() } }
        }
    }

    private func permissionRow(icon: String, title: String, detail: String, status: String,
                               actionTitle: String, action: @escaping () -> Void) -> some View {
        permissionRow(
            icon: icon,
            title: title,
            detail: detail,
            presentation: PermissionStatusPresentation(
                statusText: status,
                actionTitle: actionTitle,
                canRequestInApp: true,
                accessibilityStatus: "\(title)\(status)"
            ),
            action: action
        )
    }

    private func permissionRow(icon: String, title: String, detail: String,
                               presentation: PermissionStatusPresentation,
                               action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                LXIconTile(icon: icon)
                Text(title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Text(presentation.statusText).font(.caption).foregroundStyle(Color(Design.Palette.stone))
            }
            Text(detail)
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.stone))
                .fixedSize(horizontal: false, vertical: true)
            Button(presentation.actionTitle, action: action)
                .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                .disabled(requestingPermission != nil)
                .accessibilityLabel("\(title)：\(presentation.actionTitle)")
                .accessibilityHint(presentation.accessibilityStatus)
                .accessibilityValue(presentation.statusText)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    private func handlePhotoAction() {
        guard PermissionsCenterStatus.shouldRequestInApp(for: photoAccessState) else {
            if photoAccessState == .limited { toast = "当前为部分照片访问，请在系统设置中调整" }
            openSystemSettings()
            return
        }
        requestPhotos()
    }

    private func handleMicrophoneAction() {
        if PermissionsCenterStatus.shouldRequestInApp(for: microphoneAccessState) { requestMicrophone() } else { openSystemSettings() }
    }

    private func handleSpeechAction() {
        if PermissionsCenterStatus.shouldRequestInApp(for: speechAccessState) { requestSpeech() } else { openSystemSettings() }
    }

    private func handleLocationAction() {
        if PermissionsCenterStatus.shouldRequestInApp(for: locationAccessState) { requestLocation() } else { openSystemSettings() }
    }

    private func refresh() {
        appState.refreshAll()
        speechStatus = SFSpeechRecognizer.authorizationStatus()
        micPermission = AVAudioSession.sharedInstance().recordPermission
        photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func requestPhotos() {
        guard photoStatus == .notDetermined else { openSystemSettings(); return }
        requestingPermission = "photos"
        Task { @MainActor in
            photoStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            requestingPermission = nil
            toast = photoStatus == .authorized ? "已允许照片访问" : "已更新照片权限，可随时在系统设置修改。"
        }
    }

    private func requestMicrophone() {
        guard micPermission == .undetermined else { openSystemSettings(); return }
        requestingPermission = "microphone"
        AVAudioSession.sharedInstance().requestRecordPermission { _ in
            Task { @MainActor in
                micPermission = AVAudioSession.sharedInstance().recordPermission
                requestingPermission = nil
                toast = micPermission == .granted ? "已允许麦克风" : "麦克风未开启，离线打字不受影响。"
            }
        }
    }

    private func requestSpeech() {
        guard speechStatus == .notDetermined else { openSystemSettings(); return }
        requestingPermission = "speech"
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                speechStatus = status
                requestingPermission = nil
                toast = status == .authorized ? "已允许语音识别" : "语音识别未开启，离线打字不受影响。"
            }
        }
    }

    private func requestLocation() {
        guard locationService.authorizationStatus == .notDetermined else { openSystemSettings(); return }
        requestingPermission = "location"
        Task { @MainActor in
            await locationService.refreshLiveGPSAndNearbyPOIs()
            requestingPermission = nil
            toast = locationService.statusMessage
        }
    }
}
