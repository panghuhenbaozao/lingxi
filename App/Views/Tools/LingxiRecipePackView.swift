import SwiftUI
import UIKit

/// 灵犀 8.0 · 零密钥可分享全套配方包（`.lingxipack`）工坊：
/// 支持一键套用 4 套官方精选配方（带 1 步无损撤销）、零密钥打包分享当前配置、以及安全校验导入外部配方 JSON。
struct LingxiRecipePackView: View {
    @EnvironmentObject private var appState: AppState

    private struct UndoSnapshot {
        let appliedRecipeName: String
        let settings: LingxiSettings
        let theme: ThemeCustomization
        let customPrompts: [CustomAIPromptTemplate]
    }

    @State private var undoSnapshot: UndoSnapshot?
    @State private var exportName = ""
    @State private var exportTagline = ""
    @State private var sharePayloadJSON: String?
    @State private var importText = ""
    @State private var toast: String?

    private func buildCurrentPack() -> LingxiRecipePack {
        LingxiRecipePack.exportFromCurrent(
            name: exportName.isEmpty ? "我的灵犀配方" : exportName,
            tagline: exportTagline,
            settings: appState.settings,
            theme: appState.theme,
            aiConfig: appState.aiConfig
        )
    }

    private var importValidation: Result<LingxiRecipePack, LingxiRecipePack.ValidationError>? {
        let trimmed = importText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return LingxiRecipePack.validateJSON(Data(trimmed.utf8))
    }

    var body: some View {
        List {
            if let snap = undoSnapshot {
                Section {
                    HStack(spacing: 12) {
                        LXIconTile(icon: "checkmark.circle.fill", tint: Color(Design.Palette.success), size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已套用「\(snap.appliedRecipeName)」")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(Design.Palette.ink))
                            Text("你的 API Key、个人词库与名片均未受影响。")
                                .font(.caption)
                                .foregroundStyle(Color(Design.Palette.stone))
                        }
                        Spacer(minLength: 6)
                        Button("撤销") {
                            restoreUndoSnapshot(snap)
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                HStack(alignment: .top, spacing: 12) {
                    LXIconTile(icon: "shippingbox.fill", tint: Color(Design.Palette.accent), size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("零密钥全套配方（.lingxipack）")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("把输入方案、布局手势、外观调色与常用技能打包成一份纯净 JSON，一键切换或分享给朋友。物理剥离 API Key、壁纸与个人词库。")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                ForEach(LingxiRecipePack.curatedRecipes) { recipe in
                    recipeCardRow(recipe)
                }
            } header: {
                Text("官方精选配方 · 4 套开箱即用")
            } footer: {
                Text("套用后可随时一键撤销；若处于个人签名沙盒隔离模式，请回到首页完成配置交接让键盘生效。")
            }

            Section {
                TextField("配方名称（如：极简码农双拼）", text: $exportName)
                    .font(.subheadline)
                TextField("一句话说明（可选）", text: $exportTagline)
                    .font(.subheadline)

                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.success))
                    Text("已自动剥离 API Key、账号令牌、本地壁纸路径与敏感信息")
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.stone))
                }

                HStack(spacing: 10) {
                    Button {
                        let pack = buildCurrentPack()
                        copyRecipeJSON(pack, label: pack.name)
                    } label: {
                        Label("复制配方 JSON", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))

                    Button {
                        let pack = buildCurrentPack()
                        if let data = pack.encodeJSON(), let text = String(data: data, encoding: .utf8) {
                            sharePayloadJSON = text
                            toast = "零密钥配方已就绪，点下方即可系统分享"
                        } else {
                            toast = "配方打包失败，请稍后重试"
                        }
                    } label: {
                        Label("打包分享", systemImage: "shippingbox")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                }
                .padding(.vertical, 2)

                if let sharePayloadJSON {
                    ShareLink(
                        item: sharePayloadJSON,
                        subject: Text("灵犀输入法配方：\(exportName.isEmpty ? "我的灵犀配方" : exportName)"),
                        message: Text("在灵犀输入法「全套配方包」粘贴即可零密钥一键套用。")
                    ) {
                        Label("通过系统分享发送 .lingxipack", systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text("打包我的当前配置")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("粘贴他人分享的 .lingxipack JSON")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                        Spacer()
                        PasteButton(payloadType: String.self) { values in
                            if let first = values.first {
                                importText = first
                            }
                        }
                        .accessibilityLabel("粘贴配方 JSON")
                    }

                    TextField("在此粘贴以 { 开头的配方 JSON…", text: $importText, axis: .vertical)
                        .lineLimit(4...8)
                        .font(.caption.monospaced())
                        .padding(10)
                        .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input, style: .continuous))

                    if let validation = importValidation {
                        switch validation {
                        case .success(let pack):
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.shield.fill")
                                        .foregroundStyle(Color(Design.Palette.success))
                                    Text("校验通过 · 零密钥安全配方")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color(Design.Palette.success))
                                }
                                Text("\(pack.name)（作者：\(pack.author)）")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color(Design.Palette.ink))
                                if !pack.tagline.isEmpty {
                                    Text(pack.tagline)
                                        .font(.caption)
                                        .foregroundStyle(Color(Design.Palette.stone))
                                }
                                LXFlowLayout(spacing: 6, lineSpacing: 6) {
                                    ForEach(pack.featureTags, id: \.self) { tag in
                                        LXTag(text: tag, tint: Color(Design.Palette.accent), filled: true)
                                    }
                                }
                                Button {
                                    applyRecipe(pack)
                                    importText = ""
                                } label: {
                                    Label("套用此配方（可撤销）", systemImage: "wand.and.stars")
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))
                            }
                            .padding(12)
                            .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.cardSmall, style: .continuous))

                        case .failure(let err):
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.octagon.fill")
                                    .foregroundStyle(Color(Design.Palette.error))
                                Text(err.localizedDescription)
                                    .font(.caption)
                                    .foregroundStyle(Color(Design.Palette.error))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(Design.Palette.error).opacity(0.08), in: RoundedRectangle(cornerRadius: Design.Radius.input, style: .continuous))
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("导入外部配方包")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("全套配方包")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($toast)
        .onChange(of: exportName) { _ in sharePayloadJSON = nil }
        .onChange(of: exportTagline) { _ in sharePayloadJSON = nil }
    }

    private func recipeCardRow(_ recipe: LingxiRecipePack) -> some View {
        let iconName = recipe.elderCareRecommended ? "heart.text.square.fill" : recipe.layoutPack.icon
        let lightPresetName = KeyboardThemePreset.find(id: recipe.themeRecipe.lightThemeID).name

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                LXIconTile(
                    icon: iconName,
                    tint: recipe.elderCareRecommended ? Color(Design.Palette.success) : Color(Design.Palette.accent),
                    size: 38
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(recipe.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                    if !recipe.tagline.isEmpty {
                        Text(recipe.tagline)
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            LXFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(recipe.featureTags, id: \.self) { tag in
                    LXTag(text: tag)
                }
                LXTag(text: "皮肤：\(lightPresetName)")
            }

            HStack(spacing: 10) {
                Button {
                    applyRecipe(recipe)
                } label: {
                    Text("一键套用")
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: true))

                Button {
                    copyRecipeJSON(recipe, label: recipe.name)
                } label: {
                    Label("复制分享", systemImage: "doc.on.doc")
                }
                .buttonStyle(LXCapsuleButtonStyle(prominent: false))
            }
        }
        .padding(.vertical, 6)
    }

    private func applyRecipe(_ recipe: LingxiRecipePack) {
        if appState.isSettingsReadOnlySafeMode {
            toast = "当前处于设置只读安全保护模式，请先前往「本机诊断」解除保护"
            return
        }
        undoSnapshot = UndoSnapshot(
            appliedRecipeName: recipe.name,
            settings: appState.settings,
            theme: appState.theme,
            customPrompts: appState.aiConfig.customPrompts
        )
        var nextSettings = appState.settings
        var nextTheme = appState.theme
        var nextAI = appState.aiConfig
        let addedSkills = recipe.apply(to: &nextSettings, theme: &nextTheme, aiConfig: &nextAI)
        appState.settings = nextSettings
        appState.theme = nextTheme
        appState.aiConfig = nextAI
        if addedSkills > 0 {
            toast = "已套用「\(recipe.name)」，并新增 \(addedSkills) 项技能"
        } else {
            toast = "已套用「\(recipe.name)」"
        }
    }

    private func restoreUndoSnapshot(_ snap: UndoSnapshot) {
        appState.settings = snap.settings
        appState.theme = snap.theme
        appState.aiConfig.customPrompts = snap.customPrompts
        undoSnapshot = nil
        toast = "已撤销「\(snap.appliedRecipeName)」，恢复套用前状态"
    }

    private func copyRecipeJSON(_ pack: LingxiRecipePack, label: String) {
        guard let data = pack.encodeJSON(),
              let text = String(data: data, encoding: .utf8) else {
            toast = "配方打包失败，请稍后重试"
            return
        }
        UIPasteboard.general.string = text
        toast = "已复制「\(label)」零密钥配方 JSON"
    }
}
