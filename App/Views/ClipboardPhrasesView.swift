import SwiftUI
import UIKit

private struct ClipboardRowAnalysis {
    let text: String
    let parsedInfo: SmartInfoParseResult?
    let scamReport: ScamGuardReport
    let linkReport: LinkCleanResult
}

struct ClipboardPhrasesView: View {
    @EnvironmentObject private var appState: AppState
    @State private var segment = 0 // 0=剪贴板, 1=快捷短语, 2=工具
    @State private var phraseSearch = ""
    @State private var editingPhraseID: UUID?
    @State private var phraseSaveError: String?
    @State private var deletedPhrase: QuickPhrase?
    @State private var showAddPhrase = false
    @State private var newPhraseTitle = ""
    @State private var newPhraseContent = ""
    @State private var newPhraseCategory = "常用"
    @State private var historySearchQuery = ""
    @State private var historyCategoryFilter = 0 // 0=全部, 1=验证码, 2=链接, 3=置顶
    @State private var toolboxToast: String?
    @State private var showClearConfirm = false
    @State private var recentlyClearedClipboard: [ClipboardItem] = []
    @State private var undoClearTask: Task<Void, Never>?
    @State private var relaySSETask: Task<Void, Never>?
    @State private var rowAnalysisCache: [UUID: ClipboardRowAnalysis] = [:]

    // BigBang 炸词提取 Sheet（按索引有序记录，避免同词重复时无法独立多选）
    @State private var bigBangSourceText: String?
    @State private var selectedBigBangIndices: [Int] = []
    @State private var bigBangCustomCode: String = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("内容类型", selection: $segment) {
                    Text("剪贴板").tag(0)
                    Text("常用短语").tag(1)
                    Text("工具").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Design.Spacing.md)
                .padding(.top, 6)
                .padding(.bottom, 10)

                if segment == 0 {
                    clipboardList
                } else if segment == 1 {
                    phrasesList
                } else {
                    toolsList
                }
            }
            .background(Color(Design.Palette.page))
            .navigationTitle("常用")
            .lxToast($toolboxToast)
            .onAppear {
                refreshRowAnalysisCache(for: appState.clipboardItems)
                let relayConfig = ClipboardRelayConfig.load()
                if relayConfig.autoRelayEnabled, relayConfig.hasValidChannelSecret {
                    relaySSETask?.cancel()
                    relaySSETask = ClipboardRelayService.shared.subscribeRealtimeStream(channelSecret: relayConfig.channelSecret) { items in
                        appState.reloadClipboard()
                        if let first = items.first {
                            if first.senderDevice == ReverseKeyboardEnvelope.deviceLabel {
                                toolboxToast = "⌨️ 电脑反向键盘已送达：「\(first.contentText.prefix(24))」"
                            } else {
                                toolboxToast = "跨屏内容已加入记录：「\(first.contentText.prefix(24))」"
                            }
                        }
                    }
                }
            }
            .onChange(of: appState.clipboardItems) { items in
                refreshRowAnalysisCache(for: items)
            }
            .onDisappear {
                relaySSETask?.cancel()
                relaySSETask = nil
                undoClearTask?.cancel()
                undoClearTask = nil
            }
            .safeAreaInset(edge: .bottom) {
                if !recentlyClearedClipboard.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.body)
                            .foregroundStyle(Color(Design.Palette.accent))
                        Text("已清空 \(recentlyClearedClipboard.count) 条未置顶记录")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Color(Design.Palette.ink))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button("撤销") {
                            undoClearTask?.cancel()
                            undoClearTask = nil
                            let itemsToRestore = recentlyClearedClipboard
                            recentlyClearedClipboard = []
                            appState.restoreClipboardItems(itemsToRestore)
                            toolboxToast = "已恢复 \(itemsToRestore.count) 条剪贴板记录"
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.accent))
                        .frame(minHeight: 44)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Design.Radius.cardSmall, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Design.Radius.cardSmall, style: .continuous)
                            .stroke(Color(Design.Palette.hairline), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    NavigationLink {
                        WritingLibraryView()
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("统一搜索与文稿资料")
                    .help("统一搜索与文稿资料")
                    if segment == 0 {
                        Menu {
                            Button {
                                importSystemClipboard()
                            } label: {
                                Label("导入系统剪贴板当前内容", systemImage: "square.and.arrow.down")
                            }
                            Button(role: .destructive) {
                                showClearConfirm = true
                            } label: {
                                Label("清空未置顶记录", systemImage: "trash")
                            }
                            .disabled(!appState.clipboardItems.contains(where: { !$0.isPinned }))
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("剪贴板操作")
                    } else if segment == 1 {
                        Button {
                            editingPhraseID = nil
                            newPhraseTitle = ""
                            newPhraseContent = ""
                            newPhraseCategory = "常用"
                            showAddPhrase = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("新建快捷短语")
                    }
                    AccountToolbarButton()
                }
            }
            .confirmationDialog("清空未置顶的剪贴板记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    let removed = appState.clearUnpinnedClipboardReturningRemoved()
                    guard !removed.isEmpty else {
                        toolboxToast = "没有可清空的未置顶记录"
                        return
                    }
                    recentlyClearedClipboard = removed
                    undoClearTask?.cancel()
                    undoClearTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        if !Task.isCancelled {
                            recentlyClearedClipboard = []
                        }
                    }
                }
            } message: {
                Text("置顶的记录会保留，清空后 5 秒内可撤销。")
            }
            .sheet(isPresented: $showAddPhrase) {
                addPhraseSheet
            }
            .sheet(
                isPresented: Binding(
                    get: { bigBangSourceText != nil },
                    set: { if !$0 { bigBangSourceText = nil; selectedBigBangIndices = [] } }
                )
            ) {
                bigBangSheet
            }
        }
    }

    private func importSystemClipboard() {
        if let text = ConcealedPasteboard.readNonConcealedStringForUserPaste() {
            toolboxToast = appState.addClipboardEntry(text)
                ? "已导入当前剪贴板内容"
                : "未导入：无痕模式、敏感内容或存储状态不允许保存。"
        } else {
            toolboxToast = ConcealedPasteboard.isConcealed() ? "当前剪贴板为保险箱受保护内容，已拒绝记入明文历史" : "系统剪贴板是空的"
        }
    }

    private func copyToPasteboard(_ text: String, message: String) {
        UIPasteboard.general.string = text
        toolboxToast = message
    }

    private func openBigBang(_ text: String) {
        selectedBigBangIndices = []
        bigBangCustomCode = ""
        bigBangSourceText = text
    }

    // MARK: - 1. 剪贴板历史（L1 主列表）+ 效率工具箱 L2 入口

    private var filteredClipboardItems: [ClipboardItem] {
        let q = historySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.clipboardItems.filter { item in
            guard matchesFilter(item, historyCategoryFilter) else { return false }
            if q.isEmpty { return true }
            return item.text.lowercased().contains(q) || (item.extractedCode?.contains(q) ?? false)
        }
    }

    private func matchesFilter(_ item: ClipboardItem, _ filter: Int) -> Bool {
        switch filter {
        case 1: return item.category == .code || item.extractedCode != nil
        case 2: return item.category == .url
        case 3: return item.isPinned
        default: return true
        }
    }

    private var clipboardList: some View {
        List {
            if appState.clipboardItems.isEmpty {
                Section {
                    VStack(spacing: 12) {
                        LXEmptyState(
                            icon: "doc.on.clipboard",
                            title: "还没有剪贴板记录",
                            message: "复制任意内容后切到灵犀键盘，或点下面的按钮导入。会自动识别验证码和链接。"
                        )
                        Button {
                            importSystemClipboard()
                        } label: {
                            Label("导入当前剪贴板", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: true))
                        .padding(.bottom, 10)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                let filtered = filteredClipboardItems
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.subheadline)
                            .foregroundStyle(Color(Design.Palette.muted))
                        TextField("搜索历史或验证码", text: $historySearchQuery)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !historySearchQuery.isEmpty {
                            Button {
                                historySearchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(Color(Design.Palette.muted))
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除搜索")
                        }
                    }
                    .frame(minHeight: 36)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            filterChip("全部", tag: 0)
                            filterChip("验证码", tag: 1)
                            filterChip("链接", tag: 2)
                            filterChip("置顶", tag: 3)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }

                Section {
                    if filtered.isEmpty {
                        LXEmptyState(
                            icon: "magnifyingglass",
                            title: "没有匹配的记录",
                            message: "换个关键词，或切回「全部」。"
                        )
                    } else {
                        ForEach(filtered) { item in
                            clipboardRow(item)
                        }
                    }
                } header: {
                    Text("最近记录（\(filtered.count)）")
                }
            }

            if !AppGroup.isAvailable {
                Section {
                    Text("这里是 App 的剪贴板历史。个人签名下键盘可能使用独立沙盒，两边历史不会自动合并。短语和名片可通过配置交接传递。")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                    ConfigurationDeliveryCard()
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var toolsList: some View {
        List {
            toolsSection
            Section("更多离线工具") {
                NavigationLink { SocialScriptBankSubView() } label: {
                    compactToolRow(icon: "bubble.left.and.bubble.right", title: "场景话术", value: "离线模板")
                }
                NavigationLink { EmojiKaomojiCatalogSubView() } label: {
                    compactToolRow(icon: "face.smiling", title: "表情与符号", value: "搜索与复制")
                }
            }
            if !AppGroup.isAvailable {
                Section {
                    Text("个人签名下 App 与键盘的草稿可能分别保存。找键盘草稿时，请先到键盘的草稿页面查看。")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func filterChip(_ title: String, tag: Int) -> some View {
        let active = historyCategoryFilter == tag
        let count = appState.clipboardItems.filter { matchesFilter($0, tag) }.count
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { historyCategoryFilter = tag }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Text("\(count)")
                    .monospacedDigit()
                    .opacity(0.7)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(height: 32)
            .foregroundStyle(active ? Color.white : Color(Design.Palette.ink))
            .background(active ? Color(Design.Palette.accent) : Color(Design.Palette.surface), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func makeRowAnalysis(for text: String) -> ClipboardRowAnalysis {
        ClipboardRowAnalysis(
            text: text,
            parsedInfo: SmartInfoParser.parse(text),
            scamReport: CommunicationGuardEngine.analyzeScam(text),
            linkReport: LinkPrivacyCleaner.clean(text)
        )
    }

    private func refreshRowAnalysisCache(for items: [ClipboardItem]) {
        var next: [UUID: ClipboardRowAnalysis] = [:]
        next.reserveCapacity(items.count)
        for item in items {
            if let existing = rowAnalysisCache[item.id], existing.text == item.text {
                next[item.id] = existing
            } else {
                next[item.id] = makeRowAnalysis(for: item.text)
            }
        }
        rowAnalysisCache = next
    }

    private func clipboardRow(_ item: ClipboardItem) -> some View {
        let analysis = (rowAnalysisCache[item.id]?.text == item.text ? rowAnalysisCache[item.id] : nil) ?? makeRowAnalysis(for: item.text)
        let parsedInfo = analysis.parsedInfo
        let scamReport = analysis.scamReport
        let linkReport = analysis.linkReport
        return VStack(alignment: .leading, spacing: 8) {
            Text(item.text)
                .font(.subheadline)
                .foregroundStyle(Color(Design.Palette.ink))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let parsedInfo, !parsedInfo.fields.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        LXTag(text: parsedInfo.kind.badgeLabel, tint: Color(Design.Palette.slate))
                        ForEach(parsedInfo.fields) { field in
                            Button {
                                copyToPasteboard(field.value, message: "已复制\(field.label)：\(field.value.prefix(24))")
                            } label: {
                                LXTag(
                                    text: "填\(field.label)",
                                    icon: "doc.on.doc",
                                    tint: Color(Design.Palette.accent),
                                    filled: true
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("仅复制\(field.label)")
                        }
                        Button {
                            if let card = PersonalFillCardStore.buildCardFromRawText(item.text) {
                                PersonalFillCardStore.upsert(card)
                                appState.refreshConfigurationDeliveryStatus()
                                toolboxToast = "已存入个人速填名片夹「\(card.title)」"
                            }
                        } label: {
                            LXTag(text: "+存名片", icon: "plus.circle", tint: Color(Design.Palette.success), filled: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 6) {
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(Color(Design.Palette.accent))
                        .accessibilityLabel("已置顶")
                }
                LXTag(text: item.category.badgeText, icon: item.category.systemIconName)
                if scamReport.isRisky {
                    LXTag(
                        text: scamReport.level == .highRisk ? "高危防诈" : "风险提醒",
                        icon: "exclamationmark.shield.fill",
                        tint: scamReport.level == .highRisk ? Color(Design.Palette.error) : Color(Design.Palette.warning),
                        filled: true
                    )
                }
                if linkReport.hasChanges, let cleanTarget = linkReport.extractedCleanURL ?? (linkReport.cleanedText.isEmpty ? nil : linkReport.cleanedText) {
                    Button {
                        copyToPasteboard(cleanTarget, message: linkReport.summaryBadge)
                    } label: {
                        LXTag(
                            text: linkReport.hasIdentityLeakRisk ? "去追踪净链" : "纯净链接",
                            icon: "sparkles",
                            tint: linkReport.hasIdentityLeakRisk ? Color(Design.Palette.warning) : Color(Design.Palette.accent),
                            filled: true
                        )
                    }
                    .buttonStyle(.plain)
                }
                if let code = item.extractedCode {
                    Button {
                        copyToPasteboard(code, message: "已复制验证码 \(code)")
                    } label: {
                        LXTag(text: "验证码 \(code)", icon: "doc.on.doc", tint: Color(Design.Palette.accent), filled: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制验证码 \(code)")
                }
                Spacer(minLength: 4)
                Text(item.createdAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            copyToPasteboard(item.text, message: "已复制「\(item.text.prefix(20))」")
        }
        .swipeActions(edge: .leading) {
            Button {
                appState.togglePinClipboard(id: item.id)
            } label: {
                Label(item.isPinned ? "取消置顶" : "置顶", systemImage: item.isPinned ? "pin.slash" : "pin")
            }
            .tint(Color(Design.Palette.accent))
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                appState.deleteClipboard(id: item.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                openBigBang(item.text)
            } label: {
                Label("炸词", systemImage: "scissors")
            }
            .tint(Color(Design.Palette.slate))
        }
        .contextMenu {
            Button {
                copyToPasteboard(item.text, message: "已复制原文")
            } label: {
                Label("复制原文", systemImage: "doc.on.doc")
            }
            Button {
                copyToPasteboard(TextFormatterToolbox.addPanguSpaces(item.text), message: "已加盘古空格并复制")
            } label: {
                Label("加盘古空格并复制", systemImage: "textformat.abc")
            }
            Button {
                copyToPasteboard(TextFormatterToolbox.collapseBlankLines(item.text), message: "已去除多余空行并复制")
            } label: {
                Label("去多余空行并复制", systemImage: "text.justify")
            }
            Button {
                copyToPasteboard(TextFormatterToolbox.toNumberedList(item.text), message: "已整理为编号清单并复制")
            } label: {
                Label("整理为编号清单并复制", systemImage: "list.number")
            }
            Button {
                openBigBang(item.text)
            } label: {
                Label("BigBang 炸词提取", systemImage: "scissors")
            }
            Divider()
            Button {
                appState.togglePinClipboard(id: item.id)
            } label: {
                Label(item.isPinned ? "取消置顶" : "置顶", systemImage: item.isPinned ? "pin.slash" : "pin")
            }
            Button(role: .destructive) {
                appState.deleteClipboard(id: item.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // 精简核心效率工具（撤除冗余表情库/话术库/6 宫格噪声）
    private var toolsSection: some View {
        Section("效率工具") {
            NavigationLink {
                PersonalFillCardsSubView()
            } label: {
                compactToolRow(icon: "person.text.rectangle", title: "速填名片夹", value: "地址 / 开票")
            }

            NavigationLink {
                DraftRecoverySubView()
            } label: {
                compactToolRow(icon: "clock.arrow.circlepath", title: "草稿防丢", value: "24 小时留底")
            }

            NavigationLink {
                CrossDeviceRelaySubView()
            } label: {
                compactToolRow(icon: "laptopcomputer.and.iphone", title: "跨屏接力", value: "手机 ⇄ 电脑")
            }

            HStack(spacing: 10) {
                formatButton("链接去追踪", icon: "link") {
                    let r = LinkPrivacyCleaner.clean($0)
                    return r.extractedCleanURL ?? r.cleanedText
                }
                formatButton("盘古空格", icon: "textformat.abc") { TextFormatterToolbox.addPanguSpaces($0) }
            }
            .padding(.vertical, 4)
        }
    }

    private func compactToolRow(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            LXIconTile(icon: icon, size: 30)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(Design.Palette.ink))
            Spacer(minLength: 8)
            Text(value)
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.stone))
        }
        .padding(.vertical, 3)
    }

    // MARK: - 2. 动态变量快捷短语（支持 {{日期}} / {{时间}} / {{剪贴板}} / {{随机问候}} 实时渲染）

    private var filteredPhrases: [QuickPhrase] {
        let query = phraseSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return appState.quickPhrases }
        return appState.quickPhrases.filter {
            "\($0.title) \($0.content) \($0.category)".localizedCaseInsensitiveContains(query)
        }
    }

    private var phrasesList: some View {
        List {
            Section {
                TextField("搜索标题、内容或分类", text: $phraseSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("phrases.search")
                ConfigurationDeliveryCard()
                if let deletedPhrase {
                    Button("撤销删除「\(deletedPhrase.title)」") {
                        if appState.saveQuickPhrase(deletedPhrase) { self.deletedPhrase = nil }
                    }
                }
            }
            Section {
                Button {
                    editingPhraseID = nil
                    newPhraseTitle = "今日汇报头"
                    newPhraseCategory = "动态模板"
                    newPhraseContent = "{{随机问候}}！今日（{{日期}} {{星期}} {{时间}}）进展同步如下："
                    showAddPhrase = true
                } label: {
                    HStack(spacing: 12) {
                        LXIconTile(icon: "wand.and.stars")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("新建动态模板")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(Design.Palette.ink))
                            Text("日期、时间、问候语插入时自动更新")
                                .font(.caption)
                                .foregroundStyle(Color(Design.Palette.stone))
                        }
                        Spacer(minLength: 6)
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Color(Design.Palette.accent))
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } footer: {
                Text("可用变量：{{日期}}、{{时间}}、{{星期}}、{{剪贴板}}、{{随机问候}}")
            }

            Section {
                if appState.quickPhrases.isEmpty {
                    LXEmptyState(
                        icon: "text.bubble",
                        title: "还没有快捷短语",
                        message: "点右上角 + 新建，常用的话在键盘里一点就能发。"
                    )
                } else if filteredPhrases.isEmpty {
                    LXEmptyState(icon: "magnifyingglass", title: "没有找到短语", message: "换个关键词，也可以搜索分类名称。")
                } else {
                    ForEach(filteredPhrases) { phrase in
                        phraseRow(phrase)
                    }
                }
            } header: {
                Text("快捷短语 · \(appState.quickPhrases.count)")
            } footer: {
                if !appState.quickPhrases.isEmpty {
                    Text("点按复制（动态模板会先替换成实时内容）；左滑编辑或删除。")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func phraseRow(_ phrase: QuickPhrase) -> some View {
        let hasVars = DynamicTemplateEngine.containsVariables(phrase.content)
        let rendered = hasVars ? DynamicTemplateEngine.render(phrase.content) : phrase.content
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(phrase.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.ink))
                    .lineLimit(1)
                if hasVars {
                    LXTag(text: "动态", icon: "wand.and.stars", tint: Color(Design.Palette.accent), filled: true)
                }
                Spacer(minLength: 4)
                if !phrase.category.isEmpty {
                    LXTag(text: phrase.category)
                }
            }
            Text(phrase.content)
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.stone))
                .lineLimit(3)
            if hasVars {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "eye")
                        .font(.caption2)
                        .foregroundStyle(Color(Design.Palette.accent))
                        .padding(.top, 2)
                    Text(rendered)
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.charcoal))
                        .lineLimit(3)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(Design.Palette.accentSoft), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            UIPasteboard.general.string = rendered
            appState.addClipboardEntry(rendered)
            toolboxToast = "已复制「\(rendered.prefix(20))」"
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deletePhrase(phrase)
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                editingPhraseID = phrase.id
                newPhraseTitle = phrase.title
                newPhraseContent = phrase.content
                newPhraseCategory = phrase.category
                showAddPhrase = true
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(Color(Design.Palette.accent))
        }
        .contextMenu {
            Button {
                editingPhraseID = phrase.id
                newPhraseTitle = phrase.title
                newPhraseContent = phrase.content
                newPhraseCategory = phrase.category
                showAddPhrase = true
            } label: {
                Label("编辑短语", systemImage: "pencil")
            }
            Button {
                UIPasteboard.general.string = rendered
                appState.addClipboardEntry(rendered)
                toolboxToast = "已复制"
            } label: {
                Label(hasVars ? "复制渲染结果" : "复制", systemImage: "doc.on.doc")
            }
            if hasVars {
                Button {
                    UIPasteboard.general.string = phrase.content
                    toolboxToast = "已复制模板原文"
                } label: {
                    Label("复制模板原文", systemImage: "curlybraces")
                }
            }
            Button(role: .destructive) {
                deletePhrase(phrase)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func deletePhrase(_ phrase: QuickPhrase) {
        if appState.deleteQuickPhrase(id: phrase.id) {
            deletedPhrase = phrase
            toolboxToast = "已删除「\(phrase.title)」，可在短语列表顶部撤销。"
        }
    }

    private func formatButton(_ title: String, icon: String, transform: @escaping (String) -> String) -> some View {
        Button {
            guard let raw = ConcealedPasteboard.readNonConcealedStringForUserPaste() else {
                toolboxToast = ConcealedPasteboard.isConcealed()
                    ? "受保护的保险箱机密不参与快捷排版"
                    : "系统剪贴板是空的，先复制一段文字"
                return
            }
            let out = transform(raw)
            UIPasteboard.general.string = out
            appState.addClipboardEntry(out)
            toolboxToast = "已完成「\(title)」并写回剪贴板"
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(Design.Palette.accent))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.ink))
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - BigBang 炸词提取 Sheet

    private var bigBangSheet: some View {
        let source = bigBangSourceText ?? ""
        let tokens = BigBangTokenizer.tokenize(source)
        let combined = selectedBigBangIndices.compactMap { tokens.indices.contains($0) ? tokens[$0] : nil }.joined()
        let trimmedCode = bigBangCustomCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCodeValid = LexiconTSVParser.isValidCode(trimmedCode)

        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("点按下方分词块自由拼接提取，一键复制或存为自定义编码短语：")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 8)], spacing: 8) {
                        ForEach(Array(tokens.enumerated()), id: \.offset) { offset, token in
                            let isChosen = selectedBigBangIndices.contains(offset)
                            Button {
                                if let pos = selectedBigBangIndices.firstIndex(of: offset) {
                                    selectedBigBangIndices.remove(at: pos)
                                } else {
                                    selectedBigBangIndices.append(offset)
                                }
                            } label: {
                                Text(token)
                                    .font(.footnote.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity)
                                    .background(isChosen ? Color(Design.Palette.accent) : Color(Design.Palette.surface))
                                    .foregroundStyle(isChosen ? Color.white : Color(Design.Palette.ink))
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isChosen ? .isSelected : [])
                        }
                    }

                    if !combined.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("已拼接内容：\(combined)").font(.subheadline.bold())
                            HStack(spacing: 10) {
                                Button {
                                    UIPasteboard.general.string = combined
                                    appState.addClipboardEntry(combined)
                                    bigBangSourceText = nil
                                } label: {
                                    Label("复制选中词", systemImage: "doc.on.doc")
                                        .font(.caption.bold())
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                        .background(Color(Design.Palette.accent))
                                        .foregroundStyle(Color.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                                .buttonStyle(.plain)

                                Button("重选") { selectedBigBangIndices = [] }
                                    .font(.caption.bold())
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 36)
                                    .background(Color(Design.Palette.surface))
                                    .foregroundStyle(Color(Design.Palette.ink))
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .buttonStyle(.plain)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    TextField("输入纯英文字母编码 (如 dz)", text: $bigBangCustomCode)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .padding(8)
                                        .background(Color(Design.Palette.surface))
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    Button("存入短语") {
                                        if isCodeValid {
                                            appState.addCustomWord(code: trimmedCode, word: combined)
                                            toolboxToast = "已存入自定义编码「\(trimmedCode)」"
                                            bigBangSourceText = nil
                                        }
                                    }
                                    .font(.caption.bold())
                                    .disabled(!isCodeValid)
                                }
                                if !trimmedCode.isEmpty && !isCodeValid {
                                    Text("快捷编码仅支持纯英文字母（如 dz、kp）")
                                        .font(.caption2)
                                        .foregroundStyle(Color(Design.Palette.error))
                                }
                            }
                        }
                        .padding(12)
                        .background(Color(Design.Palette.canvas))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .lxReadableWidth()
                .padding()
            }
            .navigationTitle("BigBang 炸词提取")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { bigBangSourceText = nil } }
            }
        }
    }

    // MARK: - 新增动态快捷短语 Sheet

    private var addPhraseSheet: some View {
        NavigationStack {
            Form {
                TextField("标题（如：收货地址 / 日报头）", text: $newPhraseTitle)
                TextField("分类（如：生活、职场、动态模板）", text: $newPhraseCategory)

                Section("插入动态变量（点按追加到正文）") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(DynamicTemplateEngine.availableTokens, id: \.token) { item in
                                Button("\(item.label)") {
                                    newPhraseContent += item.token
                                }
                                .font(.caption.bold())
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color(Design.Palette.accentSoft))
                                .foregroundStyle(Color(Design.Palette.accent))
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section("短语正文") {
                    TextField("输入正文（可包含 {{日期}} 等变量）", text: $newPhraseContent, axis: .vertical)
                        .lineLimit(3...6)
                    if DynamicTemplateEngine.containsVariables(newPhraseContent) {
                        Text("实时预览：\(DynamicTemplateEngine.render(newPhraseContent))")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.accent))
                    }
                }
            }
            .navigationTitle(editingPhraseID == nil ? "新建短语" : "编辑短语")
            .lxToast($phraseSaveError, isError: true)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("取消") { showAddPhrase = false } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        let t = newPhraseTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let c = newPhraseContent.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cat = newPhraseCategory.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty && !c.isEmpty {
                            let phrase = QuickPhrase(id: editingPhraseID ?? UUID(), title: t, content: c, category: cat.isEmpty ? "常用" : cat)
                            if appState.saveQuickPhrase(phrase) {
                                newPhraseTitle = ""
                                newPhraseContent = ""
                                editingPhraseID = nil
                                showAddPhrase = false
                            } else {
                                phraseSaveError = "短语未保存。请检查内容和可用空间，配置口令不能存为短语。"
                            }
                        }
                    }
                    .disabled(newPhraseTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              newPhraseContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
