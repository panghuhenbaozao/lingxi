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
            switch sheet {
            case .permissionsCenter:
                PermissionsCenterSheet()
                    .environmentObject(appState)
            case .configurationTransfer:
                KeyboardConfigurationTransferView()
                    .environmentObject(appState)
            case .voiceTranslator:
                VoiceLiveTranslatorView()
                    .environmentObject(appState)
            case .screenshotVision:
                ScreenshotVisionView()
                    .environmentObject(appState)
            case .keyboardDataImport:
                KeyboardDataImportView()
                    .environmentObject(appState)
            case .typingStats:
                NavigationStack {
                    TypingStatsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { appState.activeModalSheet = nil }
                            }
                        }
                }
                .environmentObject(appState)
            case .account:
                NavigationStack {
                    CloudAccountView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { appState.activeModalSheet = nil }
                            }
                        }
                }
                .environmentObject(appState)
            }
        }
        .alert("键盘正在使用另一个 AI 服务", isPresented: Binding(
            get: { appState.keyboardServiceSuggestion != nil && !hasBlockingModalSheet },
            set: { if !$0 { appState.keyboardServiceSuggestion = nil } }
        ), presenting: appState.keyboardServiceSuggestion) { suggestion in
            Button("App 也切换到「" + suggestion.serviceName + "」") { appState.acceptKeyboardServiceSuggestion(suggestion) }
            Button("保持不变", role: .cancel) {}
        } message: { suggestion in
            Text("键盘用的是「" + suggestion.serviceName + "」，App 当前用的是「" + appState.aiConfig.activeServiceName + "」。不切换也没关系，两边可以各用各的。")
        }
    }
}
