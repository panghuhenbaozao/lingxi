import SwiftUI

/// 键盘首页围绕试打与调整；账号、统计和后台语音不再挡在基础输入之前。
struct HomeTestView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    var onSelectTab: ((Int) -> Void)? = nil

    @State private var sandboxText = ""
    @State private var clearedText: String?
    @State private var pendingSample: String?
    @State private var showSampleChoice = false
    @State private var showGuide = false
    @State private var signingProfile: ProvisioningProfileInfo?
    @FocusState private var isTestingFocused: Bool

    private var presetName: String {
        appState.theme.activePreset(isSystemDark: colorScheme == .dark).name
    }

    /// 隔离沙盒下这是最近一次带回的数据，不能写成实时数字
    private var weeklyStatsValue: String {
        let chars = appState.typingStatsSummary.weekChars
        if chars == 0 { return AppGroup.isAvailable ? "本周还没打字" : "等待键盘带回" }
        return "本周 \(chars.formatted()) 字"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Design.Spacing.xl) {
                    if appState.isSettingsReadOnlySafeMode {
                        settingsSafeModeBanner
                    } else if let profile = signingProfile,
                       profile.healthLevel() == .expiringSoon || profile.healthLevel() == .expired {
                        signingExpiryBanner(profile)
                    } else if let voiceNotice = appState.voiceEngineBannerMessage, !voiceNotice.isEmpty {
                        voiceWarmupBanner(voiceNotice)
                    }
                    introduction
                    if !appState.isKeyboardEnabled { setupCard }
                    sandboxCard
                    ConfigurationDeliveryCard()
                    // 任务助手是非阻断入口：排在试打与配置之后，试打主路径始终在前
                    taskAssistantCard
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
            .background(Color(Design.Palette.page))
            .navigationTitle("灵犀")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        appState.showPermissionsCenter = true
                    } label: {
                        Image(systemName: "checkmark.shield")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("权限与可用功能")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    AccountToolbarButton()
                }
            }
            .sheet(isPresented: $showGuide) { OnboardingGuideView() }
            .confirmationDialog("示例会替换或追加到当前试打内容", isPresented: $showSampleChoice,
                               titleVisibility: .visible, presenting: pendingSample) { sample in
                Button("替换当前内容") { applySample(sample, appending: false) }
                Button("追加示例") { applySample(sample, appending: true) }
                Button("取消", role: .cancel) { pendingSample = nil }
            } message: { _ in
                Text("替换后可以撤销；也可以把示例接在现有内容后面。")
            }
            .onChange(of: showSampleChoice) { showing in
                if !showing { pendingSample = nil }
            }
            .onAppear {
                appState.reloadSharedThemeAndSettingsIfNeeded()
                let profile = AppGroup.currentProvisioningProfile()
                signingProfile = profile
                Task { await SigningReminderService.refreshScheduledRemindersIfEnabled(profile: profile) }
            }
        }
    }

    private var settingsSafeModeBanner: some View {
        let tint = Color(Design.Palette.warning)
        return LXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    LXIconTile(icon: "lock.shield.fill", tint: tint, size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("设置已进入只读安全保护模式")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("检测到异常或新版配置文件，已暂停自动覆盖写盘以防覆盖旧配置。建议先备份资料，再前往「本机诊断」解除只读保护。")
                            .font(.footnote)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 10) {
                    NavigationLink {
                        BackupSettingsView()
                    } label: {
                        Text("先去备份")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(tint.opacity(0.14), in: Capsule())
                            .foregroundStyle(tint)
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        LocalDiagnosticsView()
                    } label: {
                        Text("管理保护模式")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(Design.Palette.surface), in: Capsule())
                            .foregroundStyle(Color(Design.Palette.ink))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func signingExpiryBanner(_ profile: ProvisioningProfileInfo) -> some View {
        let isExpired = profile.healthLevel() == .expired
        let tint = isExpired ? Color(Design.Palette.error) : Color(Design.Palette.warning)
        return LXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    LXIconTile(
                        icon: isExpired ? "xmark.seal.fill" : "exclamationmark.triangle.fill",
                        tint: tint,
                        size: 32
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(isExpired ? "个人签名已过期" : "个人签名即将到期")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("\(profile.remainingSummary()) · 建议先备份资料，续签时保留原 Bundle ID")
                            .font(.footnote)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 10) {
                    NavigationLink {
                        BackupSettingsView()
                    } label: {
                        Text("立即备份")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(tint.opacity(0.14), in: Capsule())
                            .foregroundStyle(tint)
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        LocalDiagnosticsView()
                    } label: {
                        Text("查看签名详情")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(Design.Palette.surface), in: Capsule())
                            .foregroundStyle(Color(Design.Palette.ink))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func voiceWarmupBanner(_ message: String) -> some View {
        LXCard {
            HStack(alignment: .top, spacing: 12) {
                LXIconTile(icon: "waveform.circle.fill", tint: Color(Design.Palette.success), size: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text("后台语音引擎状态")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button {
                    appState.voiceEngineBannerMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.stone))
                        .frame(minWidth: Design.HitTarget.minimum, minHeight: Design.HitTarget.minimum)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭语音引擎状态提示")
            }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.sm) {
            Text("让每一次输入，都顺手。")
                .font(.title2.weight(.bold))
                .foregroundStyle(Color(Design.Palette.ink))
            Text("先试打，再把键盘调整成你习惯的样子，需要时再用任务助手处理一段内容。")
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

    /// 旗舰任务助手的非阻断入口：一个任务输入 → 六种工作流，保持试打页主路径不被遮挡。
    private var taskAssistantCard: some View {
        NavigationLink {
            FlagshipAssistantView()
        } label: {
            LXCard {
                VStack(alignment: .leading, spacing: Design.Spacing.sm) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        LXIconTile(icon: "sparkles", tint: Color(Design.Palette.accent), size: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("任务助手")
                                .font(.headline)
                                .foregroundStyle(Color(Design.Palette.ink))
                            Text("回复、润色、翻译、整理、写代码、做分析，一次给到结论与草稿")
                                .font(.footnote)
                                .foregroundStyle(Color(Design.Palette.stone))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(Design.Palette.muted))
                    }
                    LXFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach([
                            ("回复", "arrowshape.turn.up.left"),
                            ("润色", "pencil"),
                            ("翻译", "character.bubble"),
                            ("整理", "list.bullet"),
                            ("代码", "chevron.forward.2"),
                            ("分析", "chart.bar.xaxis")
                        ], id: \.0) { title, icon in
                            LXTag(text: title, icon: icon)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .accessibilityLabel("打开任务助手，处理一段内容")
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
                            replaceSandboxText("", preserving: sandboxText)
                        }
                        .frame(minHeight: Design.HitTarget.minimum)
                        .accessibilityLabel("清空试打内容，可撤销")
                    }
                    if let previous = clearedText {
                        Button("撤销") {
                            sandboxText = previous
                            clearedText = nil
                        }
                        .frame(minHeight: Design.HitTarget.minimum)
                        .accessibilityLabel("撤销上次清空或示例替换")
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
                    TextEditor(text: Binding(
                        get: { sandboxText },
                        set: { sandboxText = $0; clearedText = nil }
                    ))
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
                VStack(alignment: .leading, spacing: 8) {
                    Text("点一条试打场景，或体验长按空格移光标、左滑退格清整句：")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .fixedSize(horizontal: false, vertical: true)
                    LXFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach([
                            ("中英混输", "今天下班去 Apple Store 看看 MacBook，顺便喝杯咖啡"),
                            ("AI 润色试炼", "老板这个方案我明天发你一下哈"),
                            ("中译英例句", "麻烦帮我把这份报价单发到我邮箱，谢谢！"),
                            ("标点与数字", "2026年Q4预算：￥12,800（含税）")
                        ], id: \.0) { label, sample in
                            Button(label) {
                                if sandboxText.isEmpty {
                                    replaceSandboxText(sample)
                                    isTestingFocused = true
                                } else {
                                    pendingSample = sample
                                    showSampleChoice = true
                                }
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color(Design.Palette.accent))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(Design.Palette.accentSoft), in: Capsule())
                            .frame(minHeight: Design.HitTarget.minimum)
                            .contentShape(Rectangle())
                            .buttonStyle(.plain)
                        }
                    }
                }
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
                Divider().padding(.leading, 58)
                NavigationLink { LingxiRecipePackView() } label: {
                    LXCleanRow(icon: "shippingbox", title: "全套配方包", value: "一键套用 / 分享")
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
                    LXCleanRow(icon: "chart.bar", title: "打字统计", value: weeklyStatsValue)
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

    private func replaceSandboxText(_ text: String, preserving previous: String? = nil) {
        clearedText = previous?.isEmpty == false ? previous : nil
        sandboxText = text
    }

    private func applySample(_ sample: String, appending: Bool) {
        let text = appending && !sandboxText.isEmpty ? sandboxText + "\n" + sample : sample
        replaceSandboxText(text, preserving: sandboxText)
        pendingSample = nil
        isTestingFocused = true
    }

    private func selectTab(_ index: Int) {
        isTestingFocused = false
        if let onSelectTab { onSelectTab(index) }
        else { appState.requestedTab = index }
    }
}
