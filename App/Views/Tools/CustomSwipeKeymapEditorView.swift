import SwiftUI
import UniformTypeIdentifiers

// MARK: - L2 设置子页：26 键自定义上滑/下滑符号映射编辑器（归口至「设置 → 键盘手感与手势」）

private struct LayoutPackJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct CustomSwipeKeymapEditorView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedKeyToEdit: String = "q"
    @State private var customUpDraft: String = ""
    @State private var customDownDraft: String = ""
    @State private var toast: String?
    @State private var confirmPreset = false
    @State private var confirmHamsterPreset = false
    @State private var confirmReset = false
    @State private var commandTargetDirection: Int = 1 // 0=上滑, 1=下划
    @State private var packExportDoc: LayoutPackJSONDocument?
    @State private var showPackExporter = false
    @State private var showPackImporter = false

    private let rows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"]
    ]

    private static let geekPreset: [String: String] = [
        "a": "@", "s": "/", "d": "$", "f": "()", "g": "{}", "h": "[]", "k": "->"
    ]

    private var savedUp: String { appState.settings.customSwipeUpMap[selectedKeyToEdit] ?? "" }
    private var savedDown: String { appState.settings.customSwipeDownMap[selectedKeyToEdit] ?? "" }

    private var hasUnsavedChanges: Bool {
        customUpDraft.trimmingCharacters(in: .whitespacesAndNewlines) != savedUp
            || customDownDraft.trimmingCharacters(in: .whitespacesAndNewlines) != savedDown
    }

    private var customizedCount: Int {
        Set(appState.settings.customSwipeUpMap.keys).union(appState.settings.customSwipeDownMap.keys).count
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    ForEach(rows, id: \.self) { row in
                        HStack(spacing: 4) {
                            ForEach(row, id: \.self) { key in
                                keyCap(key)
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("选择按键 · 已自定义 \(customizedCount) 个")
            } footer: {
                Text("蓝底为已自定义的按键。键帽上方是上滑输出，下方是下划输出。")
            }

            Section {
                HStack(spacing: 10) {
                    Label("上滑", systemImage: "arrow.up")
                        .font(.subheadline)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .frame(width: 64, alignment: .leading)
                    TextField("留空使用默认", text: $customUpDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                }
                HStack(spacing: 10) {
                    Label("下划", systemImage: "arrow.down")
                        .font(.subheadline)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .frame(width: 64, alignment: .leading)
                    TextField("如 ()、「」或 #paste / #firstChar", text: $customDownDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("绑定仓式快捷动作命令（点按一键填入）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.stone))
                        Spacer()
                        Picker("方向", selection: $commandTargetDirection) {
                            Text("填到上滑").tag(0)
                            Text("填到下划").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 148)
                    }
                    LXFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(KeyboardSwipeCommand.allCases) { cmd in
                            Button {
                                if commandTargetDirection == 0 {
                                    customUpDraft = cmd.rawValue
                                } else {
                                    customDownDraft = cmd.rawValue
                                }
                            } label: {
                                Text("\(cmd.keycapBadge) · \(cmd.displayTitle)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color(Design.Palette.ink))
                                    .padding(.horizontal, 9)
                                    .frame(height: 28)
                                    .background(Color(Design.Palette.surface), in: Capsule())
                                    .overlay(Capsule().stroke(Color(Design.Palette.hairline), lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.vertical, 4)

                Button {
                    saveCurrent(showToast: true)
                } label: {
                    Label(hasUnsavedChanges ? "保存「\(selectedKeyToEdit.uppercased())」" : "已保存", systemImage: hasUnsavedChanges ? "checkmark" : "checkmark.circle")
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: hasUnsavedChanges, wide: true))
                .disabled(!hasUnsavedChanges)
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            } header: {
                HStack {
                    Text("按键「\(selectedKeyToEdit.uppercased())」")
                    if hasUnsavedChanges {
                        LXTag(text: "未保存", tint: Color(Design.Palette.warning), filled: true)
                            .textCase(nil)
                    }
                }
            } footer: {
                Text(AppGroup.isAvailable ? "切换按键时保存当前修改；重新切到键盘验证效果。" : "切换按键时保存 App 中的修改；请完成配置交接后在键盘验证。")
            }

            Section {
                ForEach(CustomKeyboardLayoutPack.builtInPacks) { pack in
                    let isActive = appState.settings.activeLayoutPackID == pack.id
                    Button {
                        pack.apply(to: &appState.settings)
                        loadDrafts()
                        toast = "已切换布局包「\(pack.name)」"
                    } label: {
                        HStack(spacing: 12) {
                            LXIconTile(icon: pack.icon, tint: isActive ? Color(Design.Palette.accent) : Color(Design.Palette.slate), size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(pack.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color(Design.Palette.ink))
                                    if isActive {
                                        LXTag(text: "使用中", icon: "checkmark", tint: Color(Design.Palette.accent), filled: true)
                                    }
                                }
                                Text(pack.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(Color(Design.Palette.stone))
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 10) {
                    Button {
                        let pack = CustomKeyboardLayoutPack.fromCurrentSettings(appState.settings)
                        if let data = pack.exportJSON() {
                            packExportDoc = LayoutPackJSONDocument(data: data)
                            showPackExporter = true
                        }
                    } label: {
                        Label("导出布局包 JSON", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))

                    Button {
                        showPackImporter = true
                    } label: {
                        Label("导入布局包", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                }
                .padding(.vertical, 2)
            } header: {
                Text("场景键盘布局包（支持分享与键盘内 1 键秒切）")
            } footer: {
                Text("对标仓输入法 / CustardKit：一键切换整套划动命令、数字行、标点与盘古空格配置，也可导出为 JSON 分享给朋友。")
            }

            Section {
                Button {
                    confirmHamsterPreset = true
                } label: {
                    LXNavRow(
                        icon: "bolt.circle.fill",
                        title: "仓输入法效率命令预设",
                        subtitle: "上滑 J取首字 K取尾字 · 下划 Z撤 X清 C润色 V贴 B三版 H/L光标 T译 F繁"
                    )
                }
                .buttonStyle(.plain)

                Button {
                    confirmPreset = true
                } label: {
                    LXNavRow(
                        icon: "chevron.left.forwardslash.chevron.right",
                        title: "编程符号预设",
                        subtitle: "A@  S/  D$  F()  G{}  H[]  K->"
                    )
                }
                .buttonStyle(.plain)

                if customizedCount > 0 {
                    Button(role: .destructive) {
                        confirmReset = true
                    } label: {
                        Text("全部恢复默认")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                }
            } header: {
                Text("快捷操作")
            }
        }
        .navigationTitle("上下滑映射")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($toast)
        .onAppear { loadDrafts() }
        .onDisappear {
            if hasUnsavedChanges { saveCurrent(showToast: false) }
        }
        .confirmationDialog("应用仓输入法效率命令预设？", isPresented: $confirmHamsterPreset, titleVisibility: .visible) {
            Button("应用") {
                for (k, v) in KeyboardSwipeCommand.hamsterEfficiencyUpPreset {
                    appState.settings.customSwipeUpMap[k] = v
                }
                for (k, v) in KeyboardSwipeCommand.hamsterEfficiencyDownPreset {
                    appState.settings.customSwipeDownMap[k] = v
                }
                loadDrafts()
                toast = "已应用仓式动作命令预设（含以词定字与 AI 快捷划动）"
            }
        } message: {
            Text("会在 J/K 上滑绑定以词定字，并在 Z/X/C/V/B/H/L/T/F 下划绑定撤销、清空、AI 润色、粘贴、三版、光标与简繁切换。")
        }
        .confirmationDialog("应用编程符号预设？", isPresented: $confirmPreset, titleVisibility: .visible) {
            Button("应用") {
                for (k, v) in Self.geekPreset {
                    appState.settings.customSwipeDownMap[k] = v
                }
                loadDrafts()
                toast = "已应用编程符号预设"
            }
        } message: {
            Text("会覆盖 A、S、D、F、G、H、K 这 7 个键现有的下划设置。")
        }
        .confirmationDialog("全部恢复默认？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                appState.settings.activeLayoutPackID = "standard"
                appState.settings.customSwipeUpMap = [:]
                appState.settings.customSwipeDownMap = [:]
                loadDrafts()
                toast = "已恢复默认上下滑"
            }
        } message: {
            Text("\(customizedCount) 个按键的自定义映射会被清除。")
        }
        .fileExporter(
            isPresented: $showPackExporter,
            document: packExportDoc,
            contentType: .json,
            defaultFilename: "lingxi-keymap-pack"
        ) { result in
            switch result {
            case .success:
                toast = "已导出灵犀自定义键盘布局包"
            case .failure(let err):
                let ns = err as NSError
                if !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) {
                    toast = "导出失败：\(err.localizedDescription)"
                }
            }
        }
        .fileImporter(isPresented: $showPackImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                let granted = url.startAccessingSecurityScopedResource()
                defer { if granted { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url),
                      let pack = CustomKeyboardLayoutPack.decodeJSON(data) else {
                    toast = "文件不是有效的灵犀布局包"
                    return
                }
                guard CustomKeyboardLayoutPack.saveCustomPack(pack) else {
                    toast = "布局包保存失败，请检查存储空间后重试"
                    return
                }
                pack.apply(to: &appState.settings)
                loadDrafts()
                toast = "已导入并启用布局包「\(pack.name)」"
            case .failure(let err):
                let ns = err as NSError
                if !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) {
                    toast = "导入失败：\(err.localizedDescription)"
                }
            }
        }
    }

    private func keyCap(_ key: String) -> some View {
        let isSel = selectedKeyToEdit == key
        let upVal = appState.settings.customSwipeUpMap[key]
        let downVal = appState.settings.customSwipeDownMap[key]
        let customized = (upVal != nil || downVal != nil)
        return Button {
            guard key != selectedKeyToEdit else { return }
            if hasUnsavedChanges { saveCurrent(showToast: false) }
            selectedKeyToEdit = key
            loadDrafts()
        } label: {
            VStack(spacing: 0) {
                Text(upVal.map { KeyboardSwipeCommand.keycapBadge(for: $0) } ?? " ")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(isSel ? Color.white.opacity(0.85) : Color(Design.Palette.accent))
                    .lineLimit(1)
                Text(key.uppercased())
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSel ? Color.white : Color(Design.Palette.ink))
                Text(downVal.map { KeyboardSwipeCommand.keycapBadge(for: $0) } ?? " ")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(isSel ? Color.white.opacity(0.85) : Color(Design.Palette.accent))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(
                isSel ? Color(Design.Palette.accent) : (customized ? Color(Design.Palette.accentSoft) : Color(Design.Palette.surface)),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("按键 \(key.uppercased())\(customized ? "，已自定义" : "")")
        .accessibilityAddTraits(isSel ? .isSelected : [])
    }

    private func saveCurrent(showToast: Bool) {
        let up = customUpDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let dn = customDownDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if up.isEmpty {
            appState.settings.customSwipeUpMap.removeValue(forKey: selectedKeyToEdit)
        } else {
            appState.settings.customSwipeUpMap[selectedKeyToEdit] = up
        }
        if dn.isEmpty {
            appState.settings.customSwipeDownMap.removeValue(forKey: selectedKeyToEdit)
        } else {
            appState.settings.customSwipeDownMap[selectedKeyToEdit] = dn
        }
        if showToast {
            toast = "已保存「\(selectedKeyToEdit.uppercased())」"
        }
    }

    private func loadDrafts() {
        customUpDraft = savedUp
        customDownDraft = savedDown
    }
}
