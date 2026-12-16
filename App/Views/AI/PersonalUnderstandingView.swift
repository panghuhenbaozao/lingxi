import SwiftUI

/// 个人理解（batch 1）：本机、用户手动维护的理解补充。
///
/// 边界与约束：
/// - 这是可选的本地用户录入补充，不替代认知数据库，也不会自动学习或猜测事实，更不上传。
/// - 每一项都需要显式保存才会写盘；保存仅在 store 返回 true 时才提示成功，失败时保留草稿。
/// - 无痕模式下不能新增保存；对已落盘条目的删除/清空仍可直接作用于磁盘，但不会顺手保留未保存的草稿。
/// - 单个删除 / 清空都是显式二次确认，操作后从磁盘重载，避免把未保存草稿写回。
/// - 只使用既有 Design 令牌与 LX 组件，保持中性克制的版式。
struct PersonalUnderstandingView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    // 已落盘快照与编辑中草稿
    @State private var profile: PersonalUnderstandingProfile = PersonalUnderstandingProfile()
    @State private var working: PersonalUnderstandingProfile = PersonalUnderstandingProfile()

    @State private var searchText = ""
    @State private var incognitoMode: Bool = false

    // 条目编辑
    @State private var editingItemID: String?
    @State private var draftItem: PersonalMemoryItem?
    @State private var editingBaseItem: PersonalMemoryItem?
    @State private var draftExpiryOn: Bool = false
    @State private var draftExpiryDate: Date = Date()

    @State private var confirmClear = false
    @State private var warnDiscard = false
    @State private var warnClearDiscard = false
    @State private var warnDismiss = false
    @State private var pendingDeleteID: String?
    @State private var toast: String?
    @State private var saveError: String?

    // MARK: - 派生状态

    private var hasUncommittedItemChanges: Bool {
        PersonalUnderstandingDraftPolicy.hasChanges(
            draft: draftItem,
            baseline: editingBaseItem,
            expiryEnabled: draftExpiryOn,
            expiryDate: draftExpiryDate
        )
    }

    private var hasUnsavedChanges: Bool { working != profile || hasUncommittedItemChanges }

    private var canSave: Bool {
        !incognitoMode && working != profile && draftItem == nil
    }

    private var filteredItems: [PersonalMemoryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty { return working.items }
        return working.items.filter { item in
            item.title.lowercased().contains(query)
                || item.content.lowercased().contains(query)
                || item.source.lowercased().contains(query)
        }
    }

    private var confirmedCount: Int { working.items.filter(\.confirmed).count }

    /// 真正会进入上下文的条目：已确认、已含入、非假设、未过期（与 store 的筛选规则一致）。
    private var includedCount: Int {
        let now = Date()
        return working.items.filter { item in
            item.confirmed && item.includeInAI && item.kind != .hypothesis &&
                item.expiresAt.map({ $0 > now }) ?? true
        }.count
    }

    // MARK: - 生命周期

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    profileSection
                    itemsSection
                    summaryNote
                }
                .lxReadableWidth()
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 36)
            }
            .background(Color(Design.Palette.page))
            .navigationTitle("个人理解")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        if hasUnsavedChanges { warnDismiss = true } else { dismiss() }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .interactiveDismissDisabled(hasUnsavedChanges)
            .onAppear {
                reloadFromDisk(reason: nil)
                incognitoMode = LingxiSettings.load(force: true).incognitoModeEnabled
            }
            .onChange(of: appState.settings.incognitoModeEnabled) { newValue in
                incognitoMode = newValue
            }
            .alert("有未保存的修改", isPresented: $warnDismiss) {
                Button("继续编辑", role: .cancel) {}
                Button("仍然离开", role: .destructive) { dismiss() }
            } message: {
                Text("离开后当前未保存的个人理解草稿会被丢弃；先保存可保留到本机。")
            }
            .confirmationDialog(
                "清空所有个人理解",
                isPresented: $confirmClear,
                titleVisibility: .visible
            ) {
                Button("全部清空", role: .destructive) { clearAll() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("将删除本机已保存的全部个人理解条目，且不会同步到其它设备。此操作不可撤销。")
            }
            .alert("删除个人理解条目？", isPresented: $warnDiscard) {
                Button("删除", role: .destructive) { confirmPendingDelete() }
                Button("取消", role: .cancel) { pendingDeleteID = nil }
            } message: {
                Text(hasUnsavedChanges
                     ? "删除后会从磁盘重载，未保存的草稿不会保留。"
                     : "此操作将删除本机已保存条目，且无法撤销。")
            }
            .alert(
                "清空前有未保存的修改",
                isPresented: $warnClearDiscard
            ) {
                Button("仍然清空", role: .destructive) { clearAll() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("清空会从磁盘重载，当前未保存的草稿不会被保留。")
            }
            .lxToast($toast)
        }
    }

    // MARK: - 顶部档案区

    @ViewBuilder
    private var profileSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if incognitoMode {
                incognitoBanner
            }
            LXCard {
                VStack(alignment: .leading, spacing: 14) {
                    LXSectionLabel("基本理解")
                    fieldRow("称呼（可选）", text: $working.preferredName, placeholder: "例如你习惯的称呼")
                    fieldRow("风格偏好（可选）", text: $working.preferredStyle, placeholder: "例如简洁、直白、口语化")
                    fieldRow("避免用语（可选）", text: $working.avoidPhrases, placeholder: "不希望出现的词或表达，逗号分隔")

                    LXToggleRow(
                        "开启个性化理解",
                        subtitle: "开启后，你可以在任务助手中显式选择附带已确认的本地理解；默认关闭。",
                        isOn: $working.personalizationEnabled
                    )

                    saveBar
                }
            }
        }
    }

    private func fieldRow(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(Design.Palette.charcoal))
            TextField(placeholder, text: text)
                .font(.subheadline)
                .accessibilityLabel(title)
        }
    }

    @ViewBuilder
    private var saveBar: some View {
        HStack(spacing: 10) {
            Button {
                save()
            } label: {
                Text("保存")
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(LXCapsuleButtonStyle())
            .disabled(!canSave)
            .accessibilityLabel("显式保存个人理解")

            if hasUnsavedChanges {
                Text("有未保存修改")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color(Design.Palette.warning))
            }
        }
        if draftItem != nil {
            Text("请先点「加入」或「更新条目」，再保存；也可取消当前编辑。")
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.stone))
        }
        if let error = saveError {
            Text(error)
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.error))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var incognitoBanner: some View {
        LXCard {
            HStack(alignment: .top, spacing: 10) {
                LXIconTile(icon: "eye.slash", tint: Color(Design.Palette.warning), size: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text("无痕模式：只读边界")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                    Text("不能新增或保存个人理解；已落盘的条目仍可显式删除或清空，操作直接作用于本机磁盘，不会保留未保存草稿。")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 条目区

    @ViewBuilder
    private var itemsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LXSectionLabel("理解条目")
                Spacer(minLength: 8)
                Button {
                    requestClearAll()
                } label: {
                    Text("清空全部")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.error))
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .accessibilityLabel("清空全部个人理解条目")
            }

            searchBar

            if draftItem != nil {
                editorCard
            }

            if filteredItems.isEmpty {
                LXCard {
                    LXEmptyState(
                        icon: searchText.isEmpty ? "brain.head.profile" : "magnifyingglass",
                        title: searchText.isEmpty ? "还没有条目" : "没有匹配的条目",
                        message: searchText.isEmpty
                            ? "手动添加你希望被理解的偏好、事实、项目或假设；不会自动学习或猜测。"
                            : "换个关键词试试。"
                    )
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(filteredItems) { item in
                        itemCard(item)
                    }
                }
            }

            // 始终可见：无痕模式下禁用新增，避免出现永远无法保存的草稿
            addItemButton
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(Design.Palette.stone))
            TextField("搜索标题、内容或来源", text: $searchText)
                .font(.subheadline)
                .accessibilityLabel("搜索个人理解条目")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color(Design.Palette.muted))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(10)
        .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input))
    }

    private var addItemButton: some View {
        Button {
            startEditingNew()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                Text("新增理解条目")
            }
            .font(.footnote.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(Color(Design.Palette.accent))
            .background(Color(Design.Palette.accentSoft), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(incognitoMode || draftItem != nil)
        .accessibilityLabel("新增一条个人理解")
    }

    // MARK: - 单条卡片

    private func itemCard(_ item: PersonalMemoryItem) -> some View {
        LXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    LXTag(text: item.kind.title, tint: kindTint(item.kind), filled: true)
                    Text(item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名" : item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    LXTag(text: item.confirmed ? "已确认" : "待确认", icon: item.confirmed ? "checkmark.circle.fill" : "clock", tint: item.confirmed ? Color(Design.Palette.success) : Color(Design.Palette.stone))
                }

                Text(item.content)
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.charcoal))
                    .fixedSize(horizontal: false, vertical: true)

                sourceAndExpiryRow(item)

                HStack(spacing: 8) {
                    Toggle("确认", isOn: bindingForConfirmed(item))
                        .tint(Color(Design.Palette.success))
                        .labelsHidden()
                        .disabled(incognitoMode || draftItem != nil)
                    Toggle("含入", isOn: bindingForInclude(item))
                        .tint(Color(Design.Palette.accent))
                        .labelsHidden()
                        .disabled(incognitoMode || draftItem != nil || includeBlockedReason(item) != nil)
                    Spacer(minLength: 8)
                    Button {
                        startEditingExisting(item)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(Design.Palette.stone))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑 \(item.title)")
                    .disabled(draftItem != nil)
                    Button {
                        deleteOne(item)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(Design.Palette.error))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除 \(item.title)")
                }

                // 未确认 / 假设 / 已到期的条目不会被包含，明确说明避免被误当成「含入即生效」
                if item.includeInAI, let reason = includeBlockedReason(item) {
                    Text("含入状态不会生效：\(reason)的条目不会被包含进上下文。")
                        .font(.caption2)
                        .foregroundStyle(Color(Design.Palette.warning))
                }
            }
        }
    }

    /// 条目不满足「已确认、非假设、未过期」时的说明；满足则返回 nil。
    private func includeBlockedReason(_ item: PersonalMemoryItem) -> String? {
        if !item.confirmed { return "未确认" }
        if item.kind == .hypothesis { return "属于假设" }
        if let expiry = item.expiresAt, expiry <= Date() { return "已到期" }
        return nil
    }

    private func sourceAndExpiryRow(_ item: PersonalMemoryItem) -> some View {
        HStack(spacing: 10) {
            Text("来源：\(item.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "手动录入" : item.source)")
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.stone))
                .lineLimit(1)
            if let expiry = item.expiresAt {
                Text("到期：\(expiry, format: .dateTime.month().day().year())")
                    .font(.caption)
                    .foregroundStyle(Color(Design.Palette.stone))
            }
        }
    }

    private func kindTint(_ kind: PersonalMemoryKind) -> Color {
        switch kind {
        case .preference: return Color(Design.Palette.accent)
        case .fact: return Color(Design.Palette.success)
        case .project: return Color(Design.Palette.warning)
        case .hypothesis: return Color(Design.Palette.slate)
        }
    }

    // MARK: - 条目编辑卡（同页内联，不使用多层弹窗）

    @ViewBuilder
    private var editorCard: some View {
        if let item = draftItem {
            LXCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        LXIconTile(icon: "pencil.and.ellipsis", tint: Color(Design.Palette.accent), size: 28)
                        Text(editingItemID == nil ? "新增理解条目" : "编辑条目")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Spacer(minLength: 8)
                        Button {
                            cancelEditing()
                        } label: {
                            Image(systemName: "xmark")
                                .foregroundStyle(Color(Design.Palette.stone))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消编辑，丢弃草稿")
                    }

                    kindPicker()
                    fieldRow("标题", text: binding(for: \.title, item: item), placeholder: "简短标题")
                    TextField("内容", text: binding(for: \.content, item: item))
                        .font(.subheadline)
                        .accessibilityLabel("条目内容")
                    fieldRow("来源", text: binding(for: \.source, item: item), placeholder: "例如：手动录入 / 2026-12 记录")

                    expiryRow(item)

                    HStack(spacing: 10) {
                        Button {
                            commitItem()
                        } label: {
                            Text(editingItemID == nil ? "加入" : "更新条目")
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(LXCapsuleButtonStyle())
                        .disabled(incognitoMode)
                        .accessibilityLabel("将条目加入待保存草稿")

                        Button {
                            cancelEditing()
                        } label: {
                            Text("取消")
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                    }
                    if incognitoMode {
                        Text("无痕模式下新增的条目无法保存到磁盘。")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                    }
                }
            }
        }
    }

    private func kindPicker() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LXSectionLabel("类型")
            LXFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(PersonalMemoryKind.allCases) { kind in
                    Button {
                        draftItem?.kind = kind
                    } label: {
                        Text(kind.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(draftItem?.kind == kind ? Color(Design.Palette.accent) : Color(Design.Palette.slate))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .frame(minHeight: 44)
                            .background(draftItem?.kind == kind ? Color(Design.Palette.accentSoft) : Color(Design.Palette.surface), in: Capsule())
                            .overlay(
                                Capsule().stroke(
                                    draftItem?.kind == kind ? Color(Design.Palette.accent) : Color(Design.Palette.hairline),
                                    lineWidth: draftItem?.kind == kind ? 1 : 0.5
                                )
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("类型 \(kind.title)")
                    .accessibilityAddTraits(draftItem?.kind == kind ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder
    private func expiryRow(_ item: PersonalMemoryItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LXSectionLabel("到期时间（可选）")
            Toggle("设置到期时间", isOn: $draftExpiryOn)
                .tint(Color(Design.Palette.accent))
                .disabled(incognitoMode)
            if draftExpiryOn {
                DatePicker(
                    "到期日期",
                    selection: $draftExpiryDate,
                    displayedComponents: [.date]
                )
                .datePickerStyle(.compact)
                .accessibilityLabel("条目到期日期")
            }
        }
    }

    // MARK: - 绑定辅助

    private func binding(for key: WritableKeyPath<PersonalMemoryItem, String>, item: PersonalMemoryItem) -> Binding<String> {
        Binding(
            get: { item[keyPath: key] },
            set: { newValue in
                guard var current = draftItem else { return }
                current[keyPath: key] = newValue
                draftItem = current
            }
        )
    }

    private func bindingForConfirmed(_ item: PersonalMemoryItem) -> Binding<Bool> {
        Binding(
            get: { item.confirmed },
            set: { setItemField(id: item.id, keyPath: \.confirmed, value: $0) }
        )
    }

    private func bindingForInclude(_ item: PersonalMemoryItem) -> Binding<Bool> {
        Binding(
            get: { item.includeInAI },
            set: { setItemField(id: item.id, keyPath: \.includeInAI, value: $0) }
        )
    }

    private func setItemField<Value>(id: String, keyPath: WritableKeyPath<PersonalMemoryItem, Value>, value: Value) {
        guard let index = working.items.firstIndex(where: { $0.id == id }) else { return }
        working.items[index][keyPath: keyPath] = value
    }

    // MARK: - 编辑流程

    private func startEditingNew() {
        guard draftItem == nil else { return }
        let item = PersonalMemoryItem(kind: .preference, title: "", content: "", source: "手动录入")
        editingItemID = nil
        editingBaseItem = item
        draftItem = item
        draftExpiryOn = false
        draftExpiryDate = Date()
    }

    private func startEditingExisting(_ item: PersonalMemoryItem) {
        guard draftItem == nil else { return }
        editingItemID = item.id
        editingBaseItem = item
        draftItem = item
        draftExpiryOn = item.expiresAt != nil
        draftExpiryDate = item.expiresAt ?? Date()
    }

    private func commitItem() {
        guard let draft = draftItem else { return }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = draft.content.trimmingCharacters(in: .whitespacesAndNewlines)
        // 标题与内容为必填：不通过校验就保留草稿并明确说明，绝不写入空条目
        guard !title.isEmpty, !content.isEmpty else {
            saveError = "标题与内容都不能为空，条目未加入草稿，可继续修改后重试。"
            return
        }
        let item = PersonalMemoryItem(
            id: draft.id,
            kind: draft.kind,
            title: title,
            content: content,
            source: draft.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "手动录入" : draft.source,
            confirmed: draft.confirmed,
            includeInAI: draft.includeInAI,
            updatedAt: Date(),
            expiresAt: draftExpiryOn ? draftExpiryDate : nil
        )
        if let id = editingItemID, let index = working.items.firstIndex(where: { $0.id == id }) {
            working.items[index] = item
        } else {
            working.items.insert(item, at: 0)
        }
        cancelEditing()
        toast = "已加入待保存草稿，记得点「保存」写盘"
    }

    private func cancelEditing() {
        editingItemID = nil
        editingBaseItem = nil
        draftItem = nil
        draftExpiryOn = false
    }

    // MARK: - 保存与删除

    private func save() {
        guard !incognitoMode else {
            saveError = "无痕模式下不能保存个人理解。"
            return
        }
        guard draftItem == nil else {
            saveError = "请先加入或更新当前条目，再保存。"
            return
        }
        let payload = working
        guard PersonalUnderstandingStore.save(payload) else {
            // 保存失败：保留草稿，明确报错，不谎报成功
            saveError = "保存失败：可能是存储不可写或配置版本不兼容，草稿已保留，请重试或先导出备份。"
            return
        }
        saveError = nil
        profile = payload
        toast = "个人理解已保存到本机"
    }

    private func deleteOne(_ item: PersonalMemoryItem) {
        pendingDeleteID = item.id
        warnDiscard = true
    }

    private func confirmPendingDelete() {
        guard let id = pendingDeleteID else { return }
        guard PersonalUnderstandingStore.deleteItem(id: id) else {
            toast = "删除失败，本机资料已保留"
            pendingDeleteID = nil
            return
        }
        pendingDeleteID = nil
        cancelEditing()
        reloadFromDisk(reason: "已删除，未保存草稿不会保留")
    }

    /// 清空入口：有未保存草稿时先确认丢弃，避免误删后无法恢复。
    private func requestClearAll() {
        if hasUnsavedChanges {
            warnClearDiscard = true
        } else {
            confirmClear = true
        }
    }

    private func clearAll() {
        guard PersonalUnderstandingStore.clear() else {
            toast = "清空失败，本机资料已保留"
            return
        }
        warnClearDiscard = false
        confirmClear = false
        cancelEditing()
        reloadFromDisk(reason: "已清空全部个人理解")
    }

    private func reloadFromDisk(reason: String?) {
        let loaded = PersonalUnderstandingStore.load()
        profile = loaded
        working = loaded
        searchText = ""
        saveError = nil
        if let reason { toast = reason }
    }

    // MARK: - 说明

    private var summaryNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已确认 \(confirmedCount) 条 · 含入 \(includedCount) 条")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(Design.Palette.slate))
            Text("个人理解是你手动维护的本地补充：偏好、事实、项目、假设四种类型彼此区分，只在任务助手中显式勾选时附带，且只包含已确认、已含入、非假设、未过期的条目；未确认、假设与已到期条目即使勾选含入也不会进入上下文。改动需点「保存」才会写盘，系统不会自动学习、猜测或上传任何内容。")
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.stone))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
