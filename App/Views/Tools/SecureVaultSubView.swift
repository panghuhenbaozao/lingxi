import SwiftUI

// MARK: - L2 工具子页 3：Face ID 本地敏感信息保险箱（永不上云）

struct SecureVaultSubView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVaultUnlocked = false
    @State private var isUnlocking = false
    @State private var revealedIDs: Set<String> = []
    @State private var showAddVaultItem = false
    @State private var editingVaultItem: SecureVaultItem?
    @State private var pendingDelete: SecureVaultItem?
    @State private var toast: String?

    var body: some View {
        List {
            if !isVaultUnlocked {
                lockedSection
            } else {
                unlockedSections
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("本地保险箱")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($toast)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if isVaultUnlocked {
                    Button {
                        lock()
                    } label: {
                        Label("上锁", systemImage: "lock.fill")
                    }
                }
            }
        }
        .onDisappear { lock() }
        .onChange(of: scenePhase) { phase in
            // 切到后台或多任务界面时立即上锁，避免内容出现在 App 切换器截图里。
            // Face ID / 密码验证弹框本身也会让 App 暂时变为 inactive，验证进行中不能上锁。
            if phase != .active && !isUnlocking { lock() }
        }
        .confirmationDialog(
            "删除「\(pendingDelete?.title ?? "")」？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let item = pendingDelete {
                    appState.deleteVaultItem(id: item.id)
                    revealedIDs.remove(item.id)
                    toast = "已删除「\(item.title)」"
                }
                pendingDelete = nil
            }
        } message: {
            Text("保险箱内容不参与备份，删除后无法恢复。")
        }
        .sheet(isPresented: $showAddVaultItem) {
            VaultItemEditorSheet(initial: nil) { created in
                appState.upsertVaultItem(created)
                toast = "已存入保险箱"
            }
        }
        .sheet(item: $editingVaultItem) { item in
            VaultItemEditorSheet(initial: item) { updated in
                appState.upsertVaultItem(updated)
                toast = "已更新「\(updated.title)」"
            }
        }
    }

    private var lockedSection: some View {
        Section {
            VStack(spacing: 16) {
                LXIconTile(icon: "lock.shield.fill", size: 60)
                VStack(spacing: 6) {
                    Text(appState.secureVaultItems.isEmpty ? "本地保险箱" : "已锁定 · \(appState.secureVaultItems.count) 条")
                        .font(.callout.weight(.bold))
                        .foregroundStyle(Color(Design.Palette.ink))
                    Text("存放身份证号、银行卡、开票税号等。只保存在这台设备上，不参与云同步，也不进备份。")
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !BiometricAuthHelper.isDeviceSecured {
                    // verify() 在未设锁屏密码时会直接放行：必须如实告诉用户保险箱此时等于没锁
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.warning))
                            .padding(.top, 1)
                        Text("这台设备没有设置锁屏密码，保险箱无法真正上锁，任何拿到手机的人都能打开。建议先在系统设置里设置密码。")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.ink))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(Design.Palette.warning).opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Button {
                    Task { await unlockVaultWithBiometrics() }
                } label: {
                    HStack(spacing: 6) {
                        if isUnlocking {
                            ProgressView().controlSize(.small).tint(Color.white)
                        } else {
                            Image(systemName: BiometricAuthHelper.biometrySymbolName())
                        }
                        Text("用\(BiometricAuthHelper.biometryDisplayName())解锁")
                    }
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
                .disabled(isUnlocking)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private var unlockedSections: some View {
        Section {
            if appState.secureVaultItems.isEmpty {
                LXEmptyState(
                    icon: "tray",
                    title: "保险箱是空的",
                    message: "点下面的按钮存入第一条，比如开票税号或常用银行卡号。"
                )
            } else {
                ForEach(appState.secureVaultItems) { item in
                    vaultRow(item)
                }
            }
            Button {
                showAddVaultItem = true
            } label: {
                Label("新增条目", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.accent))
                    .frame(minHeight: 36)
            }
        } header: {
            Label("已解锁 · 离开页面或切到后台会自动上锁", systemImage: "lock.open.fill")
                .textCase(nil)
        } footer: {
            Text("复制的内容只留在本机剪贴板（不会通过「通用剪贴板」传到 Mac 或 iPad），\(Int(ConcealedPasteboard.defaultLifetime)) 秒后自动清除，灵犀键盘也不会把它记进剪贴板历史。")
        }
    }

    private func vaultRow(_ item: SecureVaultItem) -> some View {
        let revealed = revealedIDs.contains(item.id)
        return HStack(alignment: .center, spacing: 10) {
            Button {
                editingVaultItem = item
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                            .lineLimit(1)
                        if !item.category.isEmpty {
                            LXTag(text: item.category)
                        }
                    }
                    Text(revealed ? item.value : item.maskedPreview)
                        .font(.footnote.monospaced())
                        .foregroundStyle(Color(Design.Palette.charcoal))
                        .lineLimit(revealed ? 3 : 1)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                if revealed {
                    revealedIDs.remove(item.id)
                } else {
                    revealedIDs.insert(item.id)
                }
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .font(.subheadline)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(revealed ? "隐藏内容" : "显示内容")

            Button {
                ConcealedPasteboard.copy(item.value)
                toast = "已复制「\(item.title)」，\(Int(ConcealedPasteboard.defaultLifetime)) 秒后自动清除"
            } label: {
                Text("复制")
            }
            .buttonStyle(LXCapsuleButtonStyle(prominent: false))
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDelete = item
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func lock() {
        isVaultUnlocked = false
        revealedIDs = []
    }

    private func unlockVaultWithBiometrics() async {
        guard !isUnlocking else { return }
        isUnlocking = true
        do {
            try await BiometricAuthHelper.verify(reason: "验证身份以查看本机保险箱")
            isVaultUnlocked = true
        } catch {
            toast = "解锁失败：\(error.localizedDescription)"
        }
        // 等验证弹框完全收起、App 回到前台后再解除保护，避免收起过程中的 inactive 事件误上锁
        try? await Task.sleep(nanoseconds: 600_000_000)
        isUnlocking = false
    }
}

// MARK: - 保险箱新增 / 编辑 Sheet

private struct VaultItemEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let initial: SecureVaultItem?
    let onSave: (SecureVaultItem) -> Void

    @State private var title: String
    @State private var category: String
    @State private var value: String

    private static let categoryPresets = ["证件", "银行卡", "开票", "地址", "账号"]

    init(initial: SecureVaultItem?, onSave: @escaping (SecureVaultItem) -> Void) {
        self.initial = initial
        self.onSave = onSave
        _title = State(initialValue: initial?.title ?? "")
        _category = State(initialValue: initial?.category ?? "证件")
        _value = State(initialValue: initial?.value ?? "")
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("如：公司开票税号", text: $title)
                }

                Section {
                    LXFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(Self.categoryPresets, id: \.self) { preset in
                            let selected = category == preset
                            Button {
                                category = preset
                            } label: {
                                Text(preset)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .frame(height: 32)
                                    .foregroundStyle(selected ? Color.white : Color(Design.Palette.ink))
                                    .background(selected ? Color(Design.Palette.accent) : Color(Design.Palette.surface), in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                    TextField("或输入自定义分类", text: $category)
                } header: {
                    Text("分类")
                }

                Section {
                    TextField("内容", text: $value, axis: .vertical)
                        .lineLimit(2...5)
                        .font(.subheadline.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("内容")
                } footer: {
                    Text("只保存在这台设备上（受 iOS 数据保护加密），不参与云同步和备份。")
                }
            }
            .navigationTitle(initial == nil ? "新增条目" : "编辑条目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cleanCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
                        let item = SecureVaultItem(
                            id: initial?.id ?? UUID().uuidString,
                            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                            category: cleanCategory.isEmpty ? "证件" : cleanCategory,
                            value: value.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        onSave(item)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
        }
    }
}
