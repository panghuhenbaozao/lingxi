import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedTab = 0

    private var hasBlockingModalSheet: Bool {
        appState.activeModalSheet != nil
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeTestView(onSelectTab: { selectedTab = $0 })
                .tabItem {
                    Label("键盘", systemImage: "keyboard")
                }
                .tag(0)

            ThemeStudioView()
                .tabItem {
                    Label("外观", systemImage: "paintbrush")
                }
                .tag(1)

            AISettingsView()
                .tabItem {
                    Label("助手", systemImage: "sparkles")
                }
                .tag(2)

            ClipboardPhrasesView()
                .tabItem {
                    Label("常用", systemImage: "doc.on.clipboard")
                }
                .tag(3)

            DictionarySettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(4)
        }
        .tint(Color(Design.Palette.accent))
        .lxToast(Binding(
            get: { appState.globalErrorMessage ?? appState.globalToastMessage },
            set: { newValue in
                if newValue == nil {
                    if appState.globalErrorMessage != nil { appState.globalErrorMessage = nil }
                    else { appState.globalToastMessage = nil }
                }
            }
        ), isError: appState.globalErrorMessage != nil)
        .onChange(of: selectedTab) { _ in
            appState.flushPendingSaves()
            appState.reloadSharedThemeAndSettingsIfNeeded()
        }
        .onChange(of: appState.requestedTab) { target in
            if let target {
                selectedTab = target
                appState.requestedTab = nil
            }
        }
        .sheet(item: $appState.activeModalSheet, onDismiss: {
            appState.notifyRootModalDidDismiss()
        }) { sheet in
            sheetContent(for: sheet)
                .environmentObject(appState)
                .deepLinkConfirmationAlert(appState: appState, coveredBySheet: true)
        }
        .alert("键盘正在使用另一个 AI 服务", isPresented: Binding(
            get: { appState.keyboardServiceSuggestion != nil && !hasBlockingModalSheet && appState.pendingDeepLinkConfirmation == nil },
            set: { if !$0 { appState.keyboardServiceSuggestion = nil } }
        ), presenting: appState.keyboardServiceSuggestion) { suggestion in
            Button("App 也切换到「" + suggestion.serviceName + "」") { appState.acceptKeyboardServiceSuggestion(suggestion) }
            Button("保持不变", role: .cancel) {}
        } message: { suggestion in
            Text("键盘用的是「" + suggestion.serviceName + "」，App 当前用的是「" + appState.aiConfig.activeServiceName + "」。不切换也没关系，两边可以各用各的。")
        }
        // P0-5：外部深链（录音/识图/删图/预热语音引擎）必须经应用内确认弹窗确认后才执行。
        // 没有弹窗时由根部弹出；已有模态弹窗时由该弹窗内容内的同名弹窗接管。
        .deepLinkConfirmationAlert(appState: appState)
    }

    @ViewBuilder
    private func sheetContent(for sheet: AppModalSheet) -> some View {
        switch sheet {
        case .permissionsCenter:
            PermissionsCenterSheet()
        case .configurationTransfer:
            KeyboardConfigurationTransferView()
        case .voiceTranslator:
            VoiceLiveTranslatorView()
        case .screenshotVision:
            ScreenshotVisionView()
        case .keyboardDataImport:
            KeyboardDataImportView()
        case .typingStats:
            NavigationStack {
                TypingStatsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { appState.activeModalSheet = nil }
                        }
                    }
            }
        case .account:
            NavigationStack {
                CloudAccountView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { appState.activeModalSheet = nil }
                        }
                    }
            }
        }
    }
}

/// 外部 deep link 的应用内确认弹窗：展示标题、将执行的动作用途与触发来源，
/// 确认后调用 `confirmPendingDeepLink()`，取消后调用 `cancelPendingDeepLink()`。
private struct DeepLinkConfirmationAlertModifier: ViewModifier {
    @ObservedObject var appState: AppState
    /// true 表示挂在模态弹窗内容上：只要有待确认请求就显示；
    /// false 表示挂在根视图上：仅在当前没有模态弹窗遮挡时显示，避免重复弹出。
    let coveredBySheet: Bool

    private var isPresented: Binding<Bool> {
        Binding(
            get: {
                appState.pendingDeepLinkConfirmation != nil && (coveredBySheet || appState.activeModalSheet == nil)
            },
            set: { _ in
                // 弹窗只能通过「确认」/「取消」按钮关闭，对应方法会清空 pending 状态；
                // 这里忽略 SwiftUI 自动回写，避免按钮动作执行前 pending 已被清空。
            }
        )
    }

    func body(content: Content) -> some View {
        content.alert(
            appState.pendingDeepLinkConfirmation?.confirmation.title ?? "外部链接请求确认",
            isPresented: isPresented,
            presenting: appState.pendingDeepLinkConfirmation
        ) { pending in
            Button(pending.confirmation.confirmButtonTitle) {
                appState.confirmPendingDeepLink()
            }
            Button("取消", role: .cancel) {
                appState.cancelPendingDeepLink()
            }
        } message: { pending in
            Text(pending.confirmation.message)
        }
    }
}

private extension View {
    func deepLinkConfirmationAlert(appState: AppState, coveredBySheet: Bool = false) -> some View {
        modifier(DeepLinkConfirmationAlertModifier(appState: appState, coveredBySheet: coveredBySheet))
    }
}
