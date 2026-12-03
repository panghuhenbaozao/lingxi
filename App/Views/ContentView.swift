import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedTab = 0

    private var hasBlockingModalSheet: Bool {
        appState.showPermissionsCenter
            || appState.showConfigurationTransfer
            || appState.showVoiceTranslator
            || appState.showScreenshotVision
            || appState.showKeyboardDataImport
            || appState.showTypingStats
            || appState.showAccountSheet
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
            appState.reloadSharedThemeAndSettingsIfNeeded()
        }
        .onChange(of: appState.requestedTab) { target in
            if let target {
                selectedTab = target
                appState.requestedTab = nil
            }
        }
        .sheet(isPresented: $appState.showPermissionsCenter) {
            PermissionsCenterSheet()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showConfigurationTransfer) {
            KeyboardConfigurationTransferView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showVoiceTranslator) {
            VoiceLiveTranslatorView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showScreenshotVision) {
            ScreenshotVisionView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showKeyboardDataImport) {
            KeyboardDataImportView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showTypingStats) {
            NavigationStack {
                TypingStatsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { appState.showTypingStats = false }
                        }
                    }
            }
            .environmentObject(appState)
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
        .sheet(isPresented: $appState.showAccountSheet) {
            NavigationStack {
                CloudAccountView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { appState.showAccountSheet = false }
                        }
                    }
            }
            .environmentObject(appState)
        }
    }
}
