import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 设置按任务分组，搜索与目录共用路由；账号为可选服务。
struct DictionarySettingsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var query = ""
    private let groups = ["输入与手感", "词库与个人习惯", "助手与模型", "数据与隐私", "帮助"]

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section {
                        NavigationLink { CloudAccountView() } label: {
                            AccountSummaryRow()
                        }
                    }
                    Section {
                        ConfigurationDeliveryCard()
                        Button {
                            appState.showPermissionsCenter = true
                        } label: {
                            LXNavRow(icon: "checkmark.shield", title: "权限与可用功能", subtitle: "基础打字不必全部授权")
                        }
                    }
                }
                ForEach(groups, id: \.self) { group in
                    let pages = KeyboardSettingsPage.allCases.filter { $0.group == group && $0.matches(query) }
                    if !pages.isEmpty {
                        Section(group) {
                            ForEach(pages) { page in
                                if page == .aiServices {
                                    Button {
                                        appState.revealAIServices = true
                                        appState.requestedTab = 2
                                    } label: {
                                        HStack(spacing: 12) {
                                            LXIconTile(icon: page.icon, size: 30)
                                            Text(page.title)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(Color(Design.Palette.ink))
                                            Spacer()
                                            Text("前往助手页")
                                                .font(.caption)
                                                .foregroundStyle(Color(Design.Palette.stone))
                                            Image(systemName: "arrow.up.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(Color(Design.Palette.muted))
                                        }
                                        .padding(.vertical, 5)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    NavigationLink { destination(page) } label: { settingsLabel(page) }
                                        .accessibilityIdentifier("settings.\(page.rawValue)")
                                }
                            }
                        }
                    }
                }
                if !KeyboardSettingsPage.allCases.contains(where: { $0.matches(query) }) {
                    LXEmptyState(icon: "magnifyingglass", title: "没有找到设置", message: "试试「声音」「九键」「备份」或「配置」。")
                }
                if query.isEmpty {
                    Section {
                        NavigationLink { LocalDiagnosticsView() } label: {
                            LXNavRow(icon: "stethoscope", title: "本机诊断与使用支持", subtitle: "签名、配置交接与无正文诊断")
                        }
                    } footer: {
                        Text("灵犀 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · 本地优先")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .searchable(text: $query, prompt: "搜索声音、九键、词库、备份…")
            .onAppear { appState.reloadSharedThemeAndSettingsIfNeeded() }
        }
    }

    private func settingsLabel(_ page: KeyboardSettingsPage) -> some View {
        HStack(spacing: 12) {
            LXIconTile(icon: page.icon, size: 30)
            Text(page.title).font(.subheadline.weight(.medium)).foregroundStyle(Color(Design.Palette.ink))
        }.padding(.vertical, 5)
    }

    @ViewBuilder
    private func destination(_ page: KeyboardSettingsPage) -> some View {
        switch page {
        case .aiServices: EmptyView()
        case .scheme: SchemeLayoutSettingsView()
        case .feel: KeyboardFeelSettingsView()
        case .toolbar: ToolbarSettingsView()
        case .smart: SmartInputSettingsView()
        case .fuzzy: FuzzyPinyinSettingsView()
        case .lexicon: LexiconAndLocationHubView()
        case .autopilot: AIAutopilotHubView()
        case .stats: TypingStatsView()
        case .sync: DataSyncAndBackupHubView()
        case .vault: SecureVaultSubView()
        case .guide: UsageGuideAndDiagnosticsView()
        }
    }
}

// MARK: - 输入方案与布局

struct SchemeLayoutSettingsView: View {
    @EnvironmentObject private var appState: AppState

    private var isWubi: Bool {
        appState.settings.inputScheme == .wubi86
    }

    var body: some View {
        Form {
            Section {
                Picker("键盘布局", selection: Binding(
                    get: { appState.settings.layoutMode },
                    set: { layout in
                        appState.settings.layoutMode = layout
                        if layout == .t9Nine && appState.settings.inputScheme.isWubi {
                            appState.settings.inputScheme = .quanpin
                        }
                    }
                )) {
                    ForEach(KeyboardLayoutMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                Picker("输入方案", selection: Binding(
                    get: { appState.settings.inputScheme },
                    set: { scheme in
                        appState.settings.inputScheme = scheme
                        if scheme.isWubi { appState.settings.layoutMode = .qwerty26 }
                    }
                )) {
                    ForEach(InputScheme.allCases) { s in
                        Text(s.displayName).tag(s)
                    }
                }
            } header: {
                Text("方案")
            } footer: {
                Text("支持全拼、7 种双拼、五笔 86；双拼会在键帽上显示对应助记。")
            }

            Section {
                NavigationLink {
                    LingxiRecipePackView()
                } label: {
                    LXNavRow(
                        icon: "shippingbox.fill",
                        title: "全套配方包 (.lingxipack)",
                        subtitle: "极客 / 创作者 / 跨境双语 / 长辈关怀，一键套用或零密钥分享"
                    )
                }
            }

            Section {
                Picker("中文标点样式", selection: $appState.settings.punctuationStyle) {
                    ForEach(PunctuationStyle.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                Picker("单手模式", selection: $appState.settings.handedness) {
                    ForEach(HandednessMode.allCases) { h in
                        Text(h.displayName).tag(h)
                    }
                }
                Picker("键盘高度", selection: $appState.settings.heightPreset) {
                    ForEach(KeyboardHeightPreset.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .disabled(appState.settings.elderCareModeEnabled)
            } header: {
                Text("布局")
            } footer: {
                Text(appState.settings.elderCareModeEnabled
                     ? "大字关怀模式已接管键盘高度；如需手动调节请先在「智能输入与隐私」中关闭大字关怀。"
                     : "自动标点会结合中英文模式与附近文字。中文句末用「。」，英文、网址、邮箱和小数用「.」。长按标点选定的符号会原样输入；无法判断时可直接长按选「。」或「.」。")
            }

            AdaptiveKeyboardSizeSection()

            Section {
                LXToggleRow("四码唯一自动上屏", subtitle: "打满 4 码且只有一个候选时直接上屏", isOn: $appState.settings.wubiAutoCommitUnique4)
                LXToggleRow("显示剩余编码提示", subtitle: "候选旁显示还差的编码，按 z 可临时用拼音反查", isOn: $appState.settings.wubiShowCodeHints)
            } header: {
                Text("五笔 86")
            } footer: {
                Text(isWubi
                     ? "内置 9.3 万条标准五笔 86 码表，固定词序不调频；第 5 码顶字上屏，空码重敲自动清空。"
                     : "把输入方案切换为「五笔86」后可调整。")
            }
            .disabled(!isWubi)
            KeyboardSettingsTryoutSection()
        }
        .navigationTitle("输入方案与布局")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 键盘手感

struct KeyboardFeelSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var previousComfort: KeyboardComfortSnapshot?

    var body: some View {
        Form {
            Section {
                ForEach(KeyboardComfortPreset.allCases) { preset in
                    Button {
                        previousComfort = KeyboardComfortSnapshot(settings: appState.settings)
                        preset.apply(to: &appState.settings)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(preset.title).font(.subheadline.weight(.semibold))
                            Text(preset.detail).font(.footnote).foregroundStyle(Color(Design.Palette.stone))
                        }
                        .padding(.vertical, 6)
                    }
                    .disabled(appState.settings.elderCareModeEnabled)
                }
                if let previousComfort {
                    Button("撤销本次手感预设") {
                        previousComfort.restore(to: &appState.settings)
                        self.previousComfort = nil
                    }
                }
            } header: {
                Text("从一个舒服的起点开始")
            } footer: {
                Text(appState.settings.elderCareModeEnabled ? "大字关怀模式开启时保留其尺寸与反馈，请先在智能输入中关闭后再使用手感预设。" : "只修改震动、声音、按键气泡和高度，不改方案、词库和隐私选择。")
            }
            Section("反馈") {
                Picker("震动反馈", selection: $appState.settings.hapticStrength) {
                    ForEach(HapticStrength.allCases) { h in
                        Text(h.displayName).tag(h)
                    }
                }
                LXToggleRow("按键音效", isOn: $appState.settings.keySoundEnabled)
                LXToggleRow("按键放大气泡", subtitle: "按下时在手指上方显示放大的字母", isOn: $appState.settings.keyPopupEnabled)
            }

            Section("键帽显示") {
                LXToggleRow("顶部副字符", subtitle: "键帽角标显示数字、符号或双拼助记", isOn: $appState.settings.showSecondaryHints)
                LXToggleRow("独立数字行", subtitle: "键盘最上方多一行 1–0", isOn: $appState.settings.showNumberRow)
                LXToggleRow("底部标点提示", subtitle: "键帽下方显示下划可输入的标点", isOn: $appState.settings.showDownwardHints)
            }

            Section {
                LXToggleRow("滑行输入", subtitle: "手指在 26 键上连续滑过即可打出中英文词", isOn: $appState.settings.glideTypingEnabled)
                LXToggleRow("智能防误触", subtitle: "根据下一个可能的字母动态放大按键热区", isOn: $appState.settings.dynamicKeyHitBoxEnabled)
                LXToggleRow("上滑输入副字符", isOn: $appState.settings.swipeUpForHint)
                LXToggleRow("下划输入标点", isOn: $appState.settings.swipeDownForPunctuation)
                LXToggleRow("空格键移动光标", subtitle: "按住空格左右拖动，像触控板一样移光标", isOn: $appState.settings.spacebarTrackpadEnabled)
                NavigationLink {
                    CustomSwipeKeymapEditorView()
                } label: {
                    let cnt = appState.settings.customSwipeUpMap.count + appState.settings.customSwipeDownMap.count
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自定义上下滑映射")
                            Text("给任意按键设置上滑、下划时输出的内容")
                                .font(.caption)
                                .foregroundStyle(Color(Design.Palette.stone))
                        }
                        Spacer(minLength: 6)
                        LXTag(
                            text: cnt > 0 ? "已改 \(cnt) 键" : "默认",
                            tint: cnt > 0 ? Color(Design.Palette.accent) : Color(Design.Palette.slate),
                            filled: cnt > 0
                        )
                    }
                }
            } header: {
                Text("手势与滑行")
            }

            Section {
                LXToggleRow("在输入框内显示拼音", isOn: $appState.settings.inlineComposingEnabled)
            } footer: {
                Text("开启后，打字中的拼音直接显示在当前 App 的输入框里；关闭则只在键盘候选栏显示。")
            }
            KeyboardSettingsTryoutSection()
        }
        .navigationTitle("手感与手势")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - L2 合并子页：词库与实时地标（零重复入口）

private struct LexiconAndLocationHubView: View {
    @EnvironmentObject private var appState: AppState
    @State private var cachedGeo = GeoLocationContext()

    var body: some View {
        List {
            Section {
                NavigationLink {
                    LexiconSettingsView()
                } label: {
                    let userWordLabel = appState.userWords.count >= 250 ? "250+" : "\(appState.userWords.count)"
                    LXNavRow(
                        icon: "book.closed",
                        title: "词库管理与社区词包",
                        subtitle: "自学习词 \(userWordLabel) 个 · 自定义短语 \(appState.customWords.count) 条"
                    )
                }
            } header: {
                Text("词库")
            } footer: {
                Text("搜索、删除自学习的词，导入导出 TSV，订阅社区词包。")
            }

            Section {
                NavigationLink {
                    LocationLexiconView()
                } label: {
                    LXNavRow(
                        icon: "location.fill",
                        title: "实时城市与周边地标",
                        subtitle: cachedGeo.isPopulated
                            ? "\(cachedGeo.compactLocationLabel) · 已学会 \(cachedGeo.pois.count) 个周边地名"
                            : "已内置全国 6,403 个省市区县",
                        badge: cachedGeo.isPopulated ? "已定位" : nil
                    )
                }
            } header: {
                Text("地名")
            } footer: {
                Text("开启定位后，会调用 Apple 系统服务（CoreLocation / CLGeocoder / MapKit）解析地址并学习附近 5 公里的路名、商圈和车站；解析结果只保存在本机，不上传到灵犀账号或服务器。默认不会把位置带进 AI 请求；仅当你手动开启「AI 写作参考所在城市和时段」后，城市/区县、附近地标词和时段才会随 AI 请求发送给你配置的 AI 服务商。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("个人词库与地名")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            cachedGeo = GeoLocationContext.load()
        }
    }
}

// MARK: - L2 合并子页：云同步、局域网与加密备份

private struct DataSyncAndBackupHubView: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage("lastBackupExportAt") private var lastBackupExportAt: Double = 0

    private var backupBadge: String {
        guard lastBackupExportAt > 0 else { return "从未备份" }
        return Date(timeIntervalSince1970: lastBackupExportAt).formatted(.relative(presentation: .named))
    }

    @State private var healthScore: Int?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    CloudAccountView()
                } label: {
                    LXNavRow(
                        icon: appState.isCloudAuthenticated ? "icloud.fill" : "icloud",
                        title: "灵犀云端账号",
                        subtitle: appState.isCloudAuthenticated ? "已登录 · 内容加密同步" : "未登录 · 国内直连，无需代理",
                        badge: appState.isCloudAuthenticated ? "在线" : nil,
                        tint: appState.isCloudAuthenticated ? Color(Design.Palette.success) : Color(Design.Palette.accent)
                    )
                }

                NavigationLink {
                    SustainabilityHubView()
                } label: {
                    LXNavRow(
                        icon: "arrow.triangle.2.circlepath",
                        title: "同步方式与词库维护",
                        subtitle: "本机 / 局域网 / 云端三种方式 · 词库清理",
                        badge: healthScore.map { "健康 \($0)" }
                    )
                }
            } header: {
                Text("云端与跨设备")
            }

            Section {
                NavigationLink {
                    BackupSettingsView()
                } label: {
                    LXNavRow(
                        icon: "lock.doc",
                        title: "加密备份与恢复",
                        subtitle: "用密码把词库、短语、主题打包成一个文件",
                        badge: backupBadge,
                        tint: lastBackupExportAt > 0 ? Color(Design.Palette.accent) : Color(Design.Palette.warning)
                    )
                }
            } header: {
                Text("本地备份")
            } footer: {
                Text("备份文件经 AES-GCM 加密，只存在你选择的位置，不经过任何服务器。")
            }
        }
        .listStyle(.insetGrouped)
        .task {
            let score = await Task.detached(priority: .utility) {
                EngineHealthAndSustainabilityService.shared.diagnose().healthScore
            }.value
            healthScore = score
        }
        .navigationTitle("云同步与加密备份")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - L2 子页：使用指南与 App↔键盘共享诊断（收纳原首页 8 条进阶玩法 + 侧载诊断）

private struct UsageGuideAndDiagnosticsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showOnboarding = false
    @State private var showDetails = false

    private struct Tip: Identifiable {
        let icon: String
        let title: String
        let desc: String
        var id: String { title }
    }

    private let tips: [Tip] = [
        Tip(icon: "bolt.circle.fill", title: "随打随问 AI", desc: "直接输入「@ai 帮我委婉拒绝加班」，顶栏出现一键直达，不用切出键盘。"),
        Tip(icon: "location.fill", title: "全国地名 + 周边地标", desc: "全国省市区县开箱即用，开启定位自动学习附近路名商圈；打 vwz / vdz 一键发当前位置。"),
        Tip(icon: "sparkles", title: "选中即改 · 翻译 · 记忆库", desc: "选中一段文字自动浮现润色与翻译；AI 回复自动召回你的 Obsidian 个人记忆库。"),
        Tip(icon: "character.textbox", title: "长句回改与声调筛字", desc: "打长句时点顶栏任意音节原地换字；展开候选切「只看单字」可按声调找生僻字。"),
        Tip(icon: "textformat.123", title: "中数英混输", desc: "连打 mingtian3dianjian 出「明天3点见」，fayigepdfgeiwo 出「发一个PDF给我」。"),
        Tip(icon: "arrow.up.and.down.and.arrow.left.and.right", title: "编辑台与自定义滑行", desc: "键盘快捷设置里打开「编辑台」可精准移光标；「手感与手势」里可自定义任意键的上下滑。"),
        Tip(icon: "function", title: "v 模式：大写金额与 AA", desc: "输入 v12800rmb 出「壹万贰仟捌佰元整」，输入 v1280/4 自动出「人均 ¥320」。"),
        Tip(icon: "lock.shield.fill", title: "Face ID 本地保险箱", desc: "身份证、银行卡、税号只存在本机受保护容器，不上云，也不进剪贴板历史。"),
    ]

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    LXIconTile(
                        icon: AppGroup.isAvailable ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                        tint: AppGroup.isAvailable ? Color(Design.Palette.success) : Color(Design.Palette.warning),
                        size: 42
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(AppGroup.isAvailable ? "App 与键盘已打通" : "App 与键盘处于隔离状态")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text(AppGroup.isAvailable
                             ? "设置、外观和词库会自动同步给键盘"
                             : "当前没有可用共享目录，可使用本机配置交接。")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)

                LabeledContent("键盘启用状态") {
                    LXTag(
                        text: appState.isKeyboardEnabled ? "已启用" : "未启用",
                        tint: appState.isKeyboardEnabled ? Color(Design.Palette.success) : Color(Design.Palette.warning),
                        filled: true
                    )
                }

                ConfigurationDeliveryCard()

                DisclosureGroup("技术详情", isExpanded: $showDetails) {
                    LabeledContent("App Group", value: AppGroup.isAvailable ? "已打通" : "沙盒隔离")
                    LabeledContent("解析标识") {
                        Text(AppGroup.identifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(Color(Design.Palette.stone))
                            .textSelection(.enabled)
                    }
                    LabeledContent("匹配来源", value: AppGroup.resolutionSource)
                }
                .font(.subheadline)

                Button {
                    showOnboarding = true
                } label: {
                    Label("查看启用与完全访问教程", systemImage: "book")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.accent))
                        .frame(minHeight: 36)
                }
            } header: {
                Text("共享状态诊断")
            } footer: {
                if !AppGroup.isAvailable {
                    Text("配置交接只在本机进行。复制后需在键盘快捷设置中接收，并返回回执；云端同步需要另行登录和启用。")
                }
            }

            Section {
                ForEach(tips) { tip in
                    HStack(alignment: .top, spacing: 12) {
                        LXIconTile(icon: tip.icon)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tip.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(Design.Palette.ink))
                            Text(tip.desc)
                                .font(.caption)
                                .foregroundStyle(Color(Design.Palette.stone))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("进阶玩法 · \(tips.count) 条")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("指南与共享诊断")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showOnboarding) {
            OnboardingGuideView()
        }
    }
}

// MARK: - 智能输入

private struct SmartInputSettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("纠错与转换") {
                LXToggleRow("智能拼写纠错", subtitle: "打错、漏打、前后颠倒也能出正确的词", isOn: $appState.settings.typoCorrectionEnabled)
                LXToggleRow("模糊音智能兜底", subtitle: "没开模糊音时也能认出 yingai→应该、zidao→知道", isOn: $appState.settings.fuzzyFallbackEnabled)
                LXToggleRow("输出繁体中文", subtitle: "OpenCC 词级转换，自动区分一简多繁与两岸惯用词", isOn: $appState.settings.traditionalChineseEnabled)
                if appState.settings.traditionalChineseEnabled {
                    Picker("繁体标准", selection: $appState.settings.traditionalVariant) {
                        ForEach(TraditionalChineseVariant.allCases) { v in
                            Text(v.displayName).tag(v)
                        }
                    }
                    .font(.subheadline)
                    let sample = ChineseScriptConverter.toTraditional("软件、内存、鼠标、服务器、以后、头发", variant: appState.settings.traditionalVariant)
                    Text("示例：\(sample)")
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.stone))
                }
            }

            Section {
                LXToggleRow("中文与英文间加空格", isOn: $appState.settings.panguSpaceLetters)
                LXToggleRow("中文与数字间加空格", isOn: $appState.settings.panguSpaceDigits)
                NavigationLink {
                    StylishFontSettingsView()
                } label: {
                    HStack {
                        Text("英文花样字体")
                            .foregroundStyle(Color(Design.Palette.ink))
                        Spacer()
                        Text((StylishFontStyle(rawValue: appState.settings.stylishFontID) ?? .normal).displayName)
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                    }
                }
            } header: {
                Text("排版与字体")
            } footer: {
                Text("例如「用 iPhone 拍了 3 张」。密码、邮箱、网址输入框会自动跳过。")
            }

            Section("学习与联想") {
                LXToggleRow("隐身无痕模式", subtitle: "开启后暂停词库自学习、剪贴板历史、打字统计与 AI 历史留痕", isOn: $appState.settings.incognitoModeEnabled)
                LXToggleRow("草稿防丢黑匣子", subtitle: "纯本机 24 小时滚动保存 ≥18 字长草稿，防 App 刷新闪退清空（永不上云）", isOn: $appState.settings.draftRecoveryEnabled)
                LXToggleRow("验证码 15 分钟阅后即焚", subtitle: "自动清理超 15 分钟的未置顶验证码，保持剪贴板历史清爽", isOn: $appState.settings.autoExpireOTPEnabled)
                LXToggleRow("学习我的用词", subtitle: "常用的词自动排到前面，久不用会慢慢回落", isOn: $appState.settings.userLearningEnabled)
                if appState.settings.userLearningEnabled {
                    Stepper(value: $appState.settings.autoLearnThreshold, in: 1...5) {
                        HStack {
                            Text("选几次后记住")
                            Spacer()
                            Text("\(appState.settings.autoLearnThreshold) 次")
                                .monospacedDigit()
                                .foregroundStyle(Color(Design.Palette.stone))
                        }
                    }
                }
                LXToggleRow("根据上文联想下一个词", isOn: $appState.settings.bigramPredictionEnabled)
                LXToggleRow("英文单词直出", subtitle: "github→GitHub、wechat→WeChat 直接排第一", isOn: $appState.settings.smartEnglishCandidate)
                LXToggleRow("英文按空格自动纠错", subtitle: "把 teh→the、recieve→receive 等明显拼错改成正确拼写，可在键盘顶栏点「撤销纠错」恢复；缩写与品牌词不改", isOn: $appState.settings.englishAutoCorrectOnSpace)
                LXToggleRow("Emoji 联想", subtitle: "打「开心」时候选里出现 😊", isOn: $appState.settings.emojiSuggestionEnabled)
            }

            Section {
                LXToggleRow(
                    "长辈 / 护眼大字关怀模式",
                    subtitle: "一键放大候选字号至 22pt、增高键盘与顶栏并加强震动，关闭时自动还原原设置",
                    isOn: Binding(
                        get: { appState.settings.elderCareModeEnabled },
                        set: { appState.settings.setElderCareMode($0) }
                    )
                )
                LXToggleRow(
                    "选词轻声语音播报",
                    subtitle: "点选候选词时轻声朗读核对，帮长辈防打错同音字",
                    isOn: $appState.settings.speakSelectedCandidateEnabled
                )
            } header: {
                Text("长辈关怀与无障碍")
            }

            Section("标点与英文") {
                LXToggleRow("自动配对括号", isOn: $appState.settings.autoPairPunctuation)
                LXToggleRow("中文引号自动配对", subtitle: "“” 与 ‘’ 自动交替", isOn: $appState.settings.smartQuotePairing)
                LXToggleRow("双击空格输入句号", isOn: $appState.settings.doubleSpacePeriod)
                LXToggleRow("英文句首自动大写", isOn: $appState.settings.autoCapitalizeEnglish)
            }

            Section {
                LXToggleRow("顶栏剪贴板快捷粘贴", subtitle: "复制内容后键盘顶栏出现一键粘贴", isOn: $appState.settings.clipboardBannerEnabled)
                LXToggleRow("自动识别短信验证码", isOn: $appState.settings.smartOTPExtraction)
                LXToggleRow("自动读取剪贴板预览", subtitle: "打开键盘时直接显示刚复制的正文与验证码", isOn: $appState.settings.autoReadClipboardPreview)
            } header: {
                Text("剪贴板")
            } footer: {
                Text("若不想每次弹出「允许粘贴」，可在 iPhone「设置 → 灵犀输入法 → 从其他 App 粘贴」中改为「允许」。关闭自动读取时，顶栏会显示「查看 / 粘贴」按钮，按需读取。")
            }

            Section {
                NavigationLink {
                    TypingStatsView()
                } label: {
                    HStack {
                        Text("打字统计")
                        Spacer()
                        Text(appState.typingStatsSummary.weekChars > 0 ? "本周 \(appState.typingStatsSummary.weekChars.formatted()) 字" : "趋势与回顾")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                    }
                }
            } footer: {
                Text("只在本机按天记录字数和打字时长，不记录任何输入内容；密码、邮箱、网址输入框自动跳过。")
            }
        }
        .navigationTitle("智能输入")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 模糊音

private struct FuzzyPinyinSettingsView: View {
    @EnvironmentObject private var appState: AppState

    private struct FuzzyItem: Identifiable {
        let pair: String
        let example: String
        let keyPath: WritableKeyPath<FuzzyPinyinOptions, Bool>
        var id: String { pair }
    }

    private let initials: [FuzzyItem] = [
        FuzzyItem(pair: "zh ↔ z", example: "知道 / 自道", keyPath: \.zhZ),
        FuzzyItem(pair: "ch ↔ c", example: "吃饭 / 词饭", keyPath: \.chC),
        FuzzyItem(pair: "sh ↔ s", example: "是 / 四", keyPath: \.shS),
        FuzzyItem(pair: "n ↔ l", example: "奶奶 / 来来", keyPath: \.nl),
        FuzzyItem(pair: "r ↔ l", example: "热 / 乐", keyPath: \.rl),
        FuzzyItem(pair: "f ↔ h", example: "福 / 胡", keyPath: \.fh),
        FuzzyItem(pair: "huang ↔ wang", example: "黄 / 王", keyPath: \.huangWang),
    ]

    private let finals: [FuzzyItem] = [
        FuzzyItem(pair: "an ↔ ang", example: "安 / 昂", keyPath: \.anAng),
        FuzzyItem(pair: "en ↔ eng", example: "根 / 耕", keyPath: \.enEng),
        FuzzyItem(pair: "in ↔ ing", example: "因 / 英", keyPath: \.inIng),
        FuzzyItem(pair: "ian ↔ iang", example: "先 / 香", keyPath: \.ianIang),
        FuzzyItem(pair: "uan ↔ uang", example: "关 / 光", keyPath: \.uanUang),
        FuzzyItem(pair: "un ↔ ong", example: "吨 / 东", keyPath: \.unOng),
        FuzzyItem(pair: "an ↔ ai", example: "看 / 开", keyPath: \.anAi),
        FuzzyItem(pair: "un ↔ iong", example: "军 / 窘", keyPath: \.unIong),
        FuzzyItem(pair: "eng ↔ ong", example: "等 / 懂", keyPath: \.engOng),
    ]

    private func enabledCount(_ items: [FuzzyItem]) -> Int {
        items.filter { appState.settings.fuzzy[keyPath: $0.keyPath] }.count
    }

    private func setAll(_ items: [FuzzyItem], to value: Bool) {
        for item in items {
            appState.settings.fuzzy[keyPath: item.keyPath] = value
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    LXIconTile(icon: "waveform", size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(appState.settings.fuzzy.enabledCount > 0
                             ? "已开启 \(appState.settings.fuzzy.enabledCount) / 16 组"
                             : "未开启模糊音")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("平翘舌、前后鼻音分不清时打开对应项，开得越多候选越杂。")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            } footer: {
                Text("不确定开哪些？在「AI 智脑 → 智能画像诊断」里可以根据你的打字习惯一键推荐。")
            }

            fuzzySection(title: "声母", items: initials)
            fuzzySection(title: "韵母", items: finals)
        }
        .navigationTitle("模糊音")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fuzzySection(title: String, items: [FuzzyItem]) -> some View {
        let count = enabledCount(items)
        return Section {
            ForEach(items) { item in
                Toggle(isOn: Binding(
                    get: { appState.settings.fuzzy[keyPath: item.keyPath] },
                    set: { appState.settings.fuzzy[keyPath: item.keyPath] = $0 }
                )) {
                    HStack(spacing: 10) {
                        Text(item.pair)
                            .font(.system(.body, design: .monospaced).weight(.medium))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text(item.example)
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                    }
                }
                .tint(Color(Design.Palette.accent))
            }
        } header: {
            HStack {
                Text("\(title) · \(count)/\(items.count)")
                Spacer()
                Button(count == items.count ? "全部关闭" : "全部开启") {
                    setAll(items, to: count != items.count)
                }
                .font(.caption.bold())
                .textCase(nil)
            }
        }
    }
}

// MARK: - 趣味字体

private struct StylishFontSettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section {
                ForEach(StylishFontStyle.allCases) { style in
                    let selected = appState.settings.stylishFontID == style.rawValue
                    Button {
                        appState.settings.stylishFontID = style.rawValue
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(style.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color(Design.Palette.ink))
                                Text(style.previewSample)
                                    .font(.body)
                                    .foregroundStyle(Color(Design.Palette.charcoal))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(selected ? Color(Design.Palette.accent) : Color(Design.Palette.hairline))
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            } header: {
                Text("英文花样字体")
            } footer: {
                Text("选好后，键盘里打出的英文字母会自动转换成对应字体，适合昵称、签名和朋友圈。")
            }
        }
        .navigationTitle("趣味字体")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 词库管理

/// 导入 / 导出用的纯文本文件（TSV）
private struct LexiconTextFile: FileDocument {
    static var readableContentTypes: [UTType] { [.tabSeparatedText, .plainText] }

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = String(data: configuration.file.regularFileContents ?? Data(), encoding: .utf8) ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct LexiconSettingsView: View {
    @EnvironmentObject private var appState: AppState

    private enum ImportTarget: String, Identifiable {
        case custom, user
        var id: String { rawValue }
        var title: String { self == .custom ? "导入自定义短语" : "导入个人词库" }
        var formatHint: String {
            self == .custom
                ? "每行一条：编码 + Tab + 短语，例如「mail<Tab>me@example.com」。也可以用逗号代替 Tab。短语里写 \\n 表示换行。"
                : "每行一条：拼音 + Tab + 词条，可选第 3 列频次、第 4 列置顶（1）。拼音用空格或撇号分隔，例如「ling xi<Tab>灵犀」。也可以用逗号代替 Tab。"
        }
        var example: String {
            self == .custom ? "mail,me@example.com\nzjtd,字节跳动" : "ling xi,灵犀\nshu ru fa,输入法"
        }
    }

    // 自定义短语
    @State private var newCustomCode = ""
    @State private var newCustomWord = ""
    /// 正在编辑的短语：保存时才替换旧条目，中途离开不会丢失
    @State private var editingEntryID: UUID?
    @FocusState private var focusedField: Field?
    private enum Field { case code, word }

    // 个人词库（本页自行读取更多条目：AppState 只缓存最近 250 条，搜索需要覆盖更多）
    @State private var words: [UserWordEntry] = []
    @State private var wordsLoaded = false
    @State private var personalWord = ""
    @State private var personalPinyin = ""
    @State private var singleCharactersOnly = false
    @State private var searchText = ""
    @State private var showClearConfirm = false
    private static let wordLoadLimit = 2000

    // 社区词包（读文件：出现时加载）
    @State private var packs: [CommunityLexiconPack] = []
    @State private var packsLoaded = false
    @State private var subscribedPacks: Set<String> = []
    @State private var importSheetNotice: String?

    // 导入 / 导出
    @State private var importTarget: ImportTarget?
    @State private var importDraft = ""
    @State private var importValidCount = 0
    @State private var showFileImporter = false
    @State private var fileImportTarget: ImportTarget = .custom
    @State private var exportDocument: LexiconTextFile?
    @State private var exportFilename = ""
    @State private var showFileExporter = false

    @State private var toast: String?
    @State private var errorToast: String?

    private var filteredWords: [UserWordEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let source = singleCharactersOnly ? words.filter { $0.word.count == 1 } : words
        guard !q.isEmpty else { return source }
        let qCompact = q.replacingOccurrences(of: " ", with: "")
        return source.filter {
            $0.word.lowercased().contains(q)
                || $0.py.replacingOccurrences(of: "'", with: "").contains(qCompact)
                || $0.abbr.lowercased().contains(qCompact)
        }
    }

    private var wordCountLabel: String {
        words.count >= Self.wordLoadLimit ? "\(Self.wordLoadLimit)+" : "\(words.count)"
    }

    private var trimmedCode: String { newCustomCode.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedWord: String { newCustomWord.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var codeHint: String? {
        guard !trimmedCode.isEmpty, !LexiconTSVParser.isValidCode(trimmedCode) else { return nil }
        return "编码只能用英文字母，键盘里打这串字母时就会出现这条短语"
    }

    private var canAddCustom: Bool {
        LexiconTSVParser.isValidCode(trimmedCode) && !trimmedWord.isEmpty
    }

    var body: some View {
        Form {
            pronunciationSection
            customPhraseSection
            personalLexiconSection
            communitySection
        }
        .navigationTitle("词库管理")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($toast)
        .lxToast($errorToast, isError: true)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focusedField = nil }
            }
        }
        .task {
            reloadWords()
            packs = CommunityLexiconService.shared.allAvailablePacks()
            subscribedPacks = CommunityLexiconService.shared.subscribedPackIDs()
            packsLoaded = true
        }
        .sheet(item: $importTarget) { target in
            importSheet(target)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.tabSeparatedText, .commaSeparatedText, .plainText, .text],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument,
            contentType: .tabSeparatedText,
            defaultFilename: exportFilename
        ) { result in
            exportDocument = nil
            switch result {
            case .success:
                toast = "已导出为文件"
            case .failure(let error):
                let ns = error as NSError
                if !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) {
                    errorToast = "导出失败：\(error.localizedDescription)"
                }
            }
        }
        .alert("清空个人词库？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                appState.clearUserLexicon()
                reloadWords()
                toast = "已清空个人词库"
            }
        } message: {
            Text("会删除你平时积累的 \(wordCountLabel) 个自学习词和上下文联想记录，无法恢复，建议先导出。内置的 39.6 万词库和五笔码表不受影响。")
        }
    }

    // MARK: 自定义短语

    private var pronunciationSection: some View {
        Section {
            TextField("生僻字、人名或词语，如 昱", text: $personalWord)
                .autocorrectionDisabled()
            TextField("逐字拼音，如 yu 或 zhong qing", text: $personalPinyin)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("保存读音并置顶") {
                let word = personalWord.trimmingCharacters(in: .whitespacesAndNewlines)
                if appState.savePersonalPronunciation(word: word, pinyin: personalPinyin) {
                    reloadWords()
                    personalWord = ""
                    personalPinyin = ""
                    toast = "已保存「\(word)」的读音；不会计为一次打字使用"
                } else {
                    errorToast = "请逐字填写有效拼音，每字一个音节，用空格分隔，不带声调"
                }
            }
            .disabled(LexiconTSVParser.normalizedPersonalPinyin(
                word: personalWord.trimmingCharacters(in: .whitespacesAndNewlines), pinyin: personalPinyin) == nil)
        } header: {
            Text("生僻字与专用读音")
        } footer: {
            Text("支持单字、人名和多音字。每字一个音节，ü 可写 v。同一词可保留多个读音，保存不会覆盖其他读音；旧读音可在下方左滑遗忘。AI 不会用笔记标题猜读音。")
        }
    }

    private var customPhraseSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                TextField("编码，如 mail", text: $newCustomCode)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .code)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .word }
                    .font(.system(.body, design: .monospaced))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 40)
                    .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input, style: .continuous))
                TextField("打出编码时要出现的内容", text: $newCustomWord, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focusedField, equals: .word)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input, style: .continuous))
                if let codeHint {
                    Text(codeHint)
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.error))
                }
                HStack(spacing: 8) {
                    Button {
                        addCustomPhrase()
                    } label: {
                        Label(editingEntryID == nil ? "添加" : "保存修改", systemImage: editingEntryID == nil ? "plus" : "checkmark")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
                    .disabled(!canAddCustom)

                    if editingEntryID != nil {
                        Button("取消编辑") {
                            editingEntryID = nil
                            newCustomCode = ""
                            newCustomWord = ""
                            focusedField = nil
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                    }
                }
            }
            .padding(.vertical, 6)

            if appState.customWords.isEmpty {
                LXEmptyState(icon: "text.badge.plus", title: "还没有自定义短语", message: "比如把「mail」设成你的邮箱，键盘里打 mail 就能一键上屏。")
            } else {
                ForEach(appState.customWords) { entry in
                    customRow(entry)
                }
            }

            HStack(spacing: 8) {
                Button {
                    openImport(.custom)
                } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))

                Button {
                    startExport(text: appState.exportCustomWordsTSV(), name: "灵犀自定义短语")
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                .disabled(appState.customWords.isEmpty)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        } header: {
            Text("自定义短语 · \(appState.customWords.count)")
        } footer: {
            Text("在键盘里打出编码时，这条短语会排在候选第一位。兼容 WowType 的 custom.tsv。左滑删除，长按可编辑。")
        }
    }

    private func customRow(_ entry: CustomWordEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(entry.compactCode)
                .font(.caption.monospaced().bold())
                .foregroundStyle(Color(Design.Palette.accent))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(Design.Palette.accentSoft), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(entry.word.replacingOccurrences(of: "\\n", with: " ↵ "))
                .font(.subheadline)
                .foregroundStyle(Color(Design.Palette.ink))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                appState.deleteCustomWord(id: entry.id)
                toast = "已删除「\(entry.compactCode)」"
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = entry.expandedWord
                toast = "已复制短语"
            } label: {
                Label("复制短语", systemImage: "doc.on.doc")
            }
            Button {
                newCustomCode = entry.code
                newCustomWord = entry.word
                editingEntryID = entry.id
                focusedField = .word
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button(role: .destructive) {
                if editingEntryID == entry.id { editingEntryID = nil }
                appState.deleteCustomWord(id: entry.id)
                toast = "已删除「\(entry.compactCode)」"
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func addCustomPhrase() {
        guard canAddCustom else { return }
        let code = trimmedCode
        let word = newCustomWord.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = code.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "'", with: "")
        let editing = editingEntryID
        let previousEntry = editing.flatMap { id in appState.customWords.first { $0.id == id } }
        let existed = editing == nil && appState.customWords.contains { $0.compactCode == compact && $0.word == word }
        // 先写入并校验新条目，确认落盘成功后再清理旧条目，避免写入失败时丢失原条目
        appState.addCustomWord(code: code, word: word)
        guard appState.customWords.contains(where: { $0.compactCode == compact && $0.word == word }) else {
            errorToast = "保存失败，请检查编码和内容"
            return
        }
        if let editing,
           previousEntry == nil || previousEntry?.compactCode != compact || previousEntry?.word != word {
            appState.deleteCustomWord(id: editing)
        }
        if editing != nil {
            toast = "已更新「\(compact)」"
        } else if existed {
            toast = "「\(compact)」已存在，已移到最前"
        } else {
            toast = "已添加「\(compact)」"
        }
        editingEntryID = nil
        newCustomCode = ""
        newCustomWord = ""
        focusedField = .code
    }

    // MARK: 个人词库

    private var personalLexiconSection: some View {
        Section {
            Toggle("只看单个汉字", isOn: $singleCharactersOnly)
            if !wordsLoaded {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 8)
            } else if words.isEmpty {
                LXEmptyState(
                    icon: "book.closed",
                    title: "还没有学到新词",
                    message: "平时打字选词、组词后会自动记在这里；选错后马上按删除键，会自动撤销这次学习。"
                )
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color(Design.Palette.stone))
                    TextField("搜索词、拼音或首字母", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color(Design.Palette.muted))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                        .help("清除搜索")
                    }
                }
                .frame(minHeight: 36)

                let results = filteredWords
                if results.isEmpty {
                    Text("没有找到「\(searchText)」")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                } else {
                    ForEach(results) { entry in
                        wordRow(entry)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    openImport(.user)
                } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))

                Button {
                    startExport(text: appState.exportUserLexiconTSV(), name: "灵犀个人词库")
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                .disabled(words.isEmpty)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

            if !words.isEmpty {
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Text("清空个人词库")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
            }
        } header: {
            Text("个人词库 · \(wordCountLabel)")
        } footer: {
            Text("右滑置顶（总排在候选最前），左滑遗忘。导出为 user.tsv 格式，可在其他设备导入。")
        }
    }

    private func wordRow(_ entry: UserWordEntry) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if entry.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(Color(Design.Palette.accent))
                            .accessibilityLabel("已置顶")
                    }
                    Text(entry.word)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                }
                Text(entry.py.replacingOccurrences(of: "'", with: " "))
                    .font(.caption.monospaced())
                    .foregroundStyle(Color(Design.Palette.stone))
            }
            Spacer(minLength: 6)
            Text("权重 \(entry.freq)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color(Design.Palette.stone))
        }
        .swipeActions(edge: .leading) {
            Button {
                appState.togglePinUserWord(entry)
                reloadWords()
                toast = entry.isPinned ? "已取消置顶「\(entry.word)」" : "已置顶「\(entry.word)」"
            } label: {
                Label(entry.isPinned ? "取消置顶" : "置顶", systemImage: entry.isPinned ? "pin.slash" : "pin")
            }
            .tint(Color(Design.Palette.accent))
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                appState.forgetUserWord(entry)
                reloadWords()
                toast = "已遗忘「\(entry.word)」"
            } label: {
                Label("遗忘", systemImage: "trash")
            }
        }
    }

    private func reloadWords() {
        words = appState.lexicon.allEntries(limit: Self.wordLoadLimit)
        wordsLoaded = true
    }

    // MARK: 社区词包

    private var communitySection: some View {
        Section {
            if !packsLoaded {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 8)
            } else if packs.isEmpty {
                LXEmptyState(
                    icon: "books.vertical",
                    title: "暂无社区词包",
                    message: "可在「设置 → 同步与备份 → 同步方式与词库维护」里在线获取更多或添加自定义词包。"
                )
            } else {
                ForEach(packs) { pack in
                    let subscribed = subscribedPacks.contains(pack.id)
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(pack.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color(Design.Palette.ink))
                                    .lineLimit(1)
                                if subscribed {
                                    LXTag(text: "已订阅", icon: "checkmark", tint: Color(Design.Palette.success), filled: true)
                                }
                            }
                            Text(pack.description)
                                .font(.caption)
                                .foregroundStyle(Color(Design.Palette.stone))
                                .lineLimit(2)
                            LXFlowLayout(spacing: 6, lineSpacing: 4) {
                                LXTag(text: pack.category)
                                LXTag(text: "\(pack.wordCount) 个词")
                            }
                        }
                        Spacer(minLength: 6)
                        Button(subscribed ? "更新" : "订阅") {
                            let added = CommunityLexiconService.shared.subscribe(pack: pack)
                            subscribedPacks = CommunityLexiconService.shared.subscribedPackIDs()
                            appState.refreshAll()
                            appState.refreshConfigurationDeliveryStatus()
                            reloadWords()
                            toast = subscribed ? "已更新「\(pack.name)」，\(added) 个词" : "已订阅「\(pack.name)」，导入 \(added) 个词"
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: !subscribed))
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            Text("社区词包 · 已订阅 \(subscribedPacks.count)")
        } footer: {
            Text("开源社区整理的专业领域词包，订阅后词条会加入个人词库，并随云同步到其他设备。")
        }
    }

    // MARK: 导入 / 导出

    private func openImport(_ target: ImportTarget) {
        importDraft = ""
        importTarget = target
    }

    private func startExport(text: String, name: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        exportFilename = "\(name)-\(fmt.string(from: Date()))"
        exportDocument = LexiconTextFile(text: text)
        showFileExporter = true
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let gotAccess = url.startAccessingSecurityScopedResource()
            defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                errorToast = "无法读取这个文件"
                return
            }
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            // 先放进预览框，确认后再导入
            importDraft = text
            importTarget = fileImportTarget
        case .failure(let error):
            let ns = error as NSError
            if !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) {
                errorToast = "无法打开文件：\(error.localizedDescription)"
            }
        }
    }

    private func recomputeImportValidCount(for target: ImportTarget, draft: String) {
        importValidCount = target == .custom
            ? LexiconTSVParser.validCustomCount(draft)
            : LexiconTSVParser.validUserCount(draft)
    }

    private func importSheet(_ target: ImportTarget) -> some View {
        let validCount = importValidCount
        return NavigationStack {
            Form {
                Section {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $importDraft)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 200)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if importDraft.isEmpty {
                            Text(target.example)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(Color(Design.Palette.muted))
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    HStack(spacing: 8) {
                        Button {
                            if let p = ConcealedPasteboard.readNonConcealedStringForUserPaste() {
                                importDraft = importDraft.isEmpty ? p : importDraft + "\n" + p
                                importSheetNotice = nil
                            } else {
                                importSheetNotice = ConcealedPasteboard.isConcealed()
                                    ? "剪贴板为保险箱受保护内容，已拒绝粘贴"
                                    : "系统剪贴板中没有可导入的文本"
                            }
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))

                        Button {
                            fileImportTarget = target
                            importTarget = nil
                            // 等导入弹窗收起后再打开文件选择器
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                showFileImporter = true
                            }
                        } label: {
                            Label("从文件选择", systemImage: "folder")
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))

                        Spacer(minLength: 0)

                        if !importDraft.isEmpty {
                            Button("清空") { importDraft = ""; importSheetNotice = nil }
                                .font(.caption.bold())
                                .foregroundStyle(Color(Design.Palette.stone))
                                .buttonStyle(.plain)
                                .frame(minHeight: 32)
                        }
                    }
                    if let importSheetNotice {
                        Text(importSheetNotice)
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.warning))
                    }
                } header: {
                    HStack {
                        Text("内容")
                        Spacer()
                        Text(importDraft.isEmpty ? "" : "可导入 \(validCount) 条")
                            .monospacedDigit()
                            .foregroundStyle(validCount > 0 ? Color(Design.Palette.success) : Color(Design.Palette.error))
                            .textCase(nil)
                    }
                } footer: {
                    Text(target.formatHint + " 已有的条目不会被删除，相同的会合并。")
                }
            }
            .onAppear {
                recomputeImportValidCount(for: target, draft: importDraft)
            }
            .onChange(of: importDraft) { newDraft in
                recomputeImportValidCount(for: target, draft: newDraft)
            }
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { importTarget = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        let normalized = LexiconTSVParser.normalize(importDraft)
                        let count: Int
                        if target == .custom {
                            count = appState.importCustomWordsTSV(normalized)
                        } else {
                            count = appState.importUserLexiconTSV(normalized)
                            reloadWords()
                        }
                        importTarget = nil
                        importDraft = ""
                        if count > 0 {
                            toast = "已导入 \(count) 条"
                        } else {
                            errorToast = "没有导入任何内容，请检查格式"
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(validCount == 0)
                }
            }
        }
    }
}
