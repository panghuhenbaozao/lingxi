import SwiftUI

/// 键盘首页围绕试打与调整；账号、统计和后台语音不再挡在基础输入之前。
struct HomeTestView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    var onSelectTab: ((Int) -> Void)? = nil

    @State private var sandboxText = ""
    @State private var clearedText: String?
    @State private var showGuide = false
    @FocusState private var isTestingFocused: Bool

    private var presetName: String {
        appState.theme.activePreset(isSystemDark: colorScheme == .dark).name
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    introduction
                    if !appState.isKeyboardEnabled { setupCard }
                    sandboxCard
                    ConfigurationDeliveryCard()
                    adjustments
                    dailyTools
                    privacyNote
                }
                .lxReadableWidth()
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(Design.Palette.surface))
            .navigationTitle("灵犀")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        appState.showPermissionsCenter = true
                    } label: {
                        Image(systemName: "checkmark.shield")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("权限与可用功能")
                }
            }
            .sheet(isPresented: $showGuide) { OnboardingGuideView() }
            .onAppear { appState.reloadSharedThemeAndSettingsIfNeeded() }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("让每一次输入，都顺手。")
                .font(.title2.weight(.bold))
                .foregroundStyle(Color(Design.Palette.ink))
            Text("先试打，再把键盘调整成你习惯的样子。")
                .font(.subheadline)
                .foregroundStyle(Color(Design.Palette.stone))
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                Text("\(appState.settings.inputScheme.displayName) · \(appState.settings.layoutMode.displayName)")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color(Design.Palette.slate))
            .padding(.top, 4)
        }
    }

    private var setupCard: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("第一次使用", systemImage: "hand.wave")
                    .font(.headline)
                Text("在系统设置中添加灵犀，然后长按地球图标切换。基础打字不需要登录、AI 密钥或完全访问。")
                    .font(.subheadline)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
                Button("查看启用步骤") { showGuide = true }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
                    .accessibilityIdentifier("keyboard.openSetup")
            }
        }
    }

    private var sandboxCard: some View {
        LXCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("在这里试打").font(.headline)
                    Spacer(minLength: 8)
                    if !sandboxText.isEmpty {
                        Button("清空") {
                            clearedText = sandboxText
                            sandboxText = ""
                        }
                        .frame(minHeight: 44)
                        .accessibilityLabel("清空试打内容，可撤销")
                    } else if let previous = clearedText {
                        Button("撤销清空") {
                            sandboxText = previous
                            clearedText = nil
                        }
                        .frame(minHeight: 44)
                    }
                    if isTestingFocused {
                        Button {
                            isTestingFocused = false
                        } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("收起键盘")
                    }
                }
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $sandboxText)
                        .focused($isTestingFocused)
                        .scrollContentBackground(.hidden)
                        .font(.body)
                        .frame(minHeight: 156)
                        .padding(10)
                        .accessibilityLabel("键盘试打区")
                        .accessibilityIdentifier("keyboard.testEditor")
                    if sandboxText.isEmpty {
                        Text("点这里开始输入\n长按地球图标，选择「灵犀输入法」")
                            .font(.body)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .padding(15)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(
                    isTestingFocused ? Color(Design.Palette.accent) : Color.clear, lineWidth: 1
                ))
                Text("试试「今天下班一起吃饭」或中英文混输，再体验退格和空格移光标。试打内容不由此页面保存。")
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var adjustments: some View {
        VStack(alignment: .leading, spacing: 10) {
            LXSectionLabel("调整你的键盘")
            LXGroupCard {
                NavigationLink { SchemeLayoutSettingsView() } label: {
                    LXCleanRow(icon: "keyboard", title: "输入方案与布局", value: appState.settings.inputScheme.shortBadge)
                }
                Divider().padding(.leading, 58)
                NavigationLink { KeyboardFeelSettingsView() } label: {
                    LXCleanRow(icon: "hand.tap", title: "手感与手势", value: appState.settings.hapticStrength.displayName)
                }
                Divider().padding(.leading, 58)
                Button { selectTab(1) } label: {
                    LXCleanRow(icon: "paintbrush", title: "键盘外观", value: presetName)
                }
                Divider().padding(.leading, 58)
                NavigationLink { ToolbarSettingsView() } label: {
                    LXCleanRow(icon: "slider.horizontal.3", title: "工具栏与候选")
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var dailyTools: some View {
        VStack(alignment: .leading, spacing: 10) {
            LXSectionLabel("需要时，少做几步")
            LXGroupCard {
                Button { selectTab(3) } label: {
                    LXCleanRow(icon: "text.badge.plus", title: "短语、剪贴板与速填", value: "常用资料")
                }
                Divider().padding(.leading, 58)
                Button { selectTab(2) } label: {
                    LXCleanRow(icon: "sparkles", title: "润色、翻译与回复", value: "按需使用")
                }
                Divider().padding(.leading, 58)
                Button { appState.showVoiceTranslator = true } label: {
                    LXCleanRow(icon: "mic", title: "语音与同传")
                }
                Divider().padding(.leading, 58)
                NavigationLink { TypingStatsView() } label: {
                    LXCleanRow(icon: "chart.bar", title: "打字统计")
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var privacyNote: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("离线也完整，权限按需开启", systemImage: "lock.shield")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(Design.Palette.slate))
            Text("账号用于可选的云端服务。AI、照片、位置和麦克风分别设置，不必为了打字全部开启。系统在密码框等场景可能切回系统键盘。")
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.stone))
                .fixedSize(horizontal: false, vertical: true)
            if appState.settings.incognitoModeEnabled {
                Label("无痕模式已开启", systemImage: "eye.slash")
                    .font(.footnote.weight(.medium))
            }
        }
    }

    private func selectTab(_ index: Int) {
        isTestingFocused = false
        if let onSelectTab { onSelectTab(index) }
        else { appState.requestedTab = index }
    }
}
