import SwiftUI
import UIKit

struct WritingEditorView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model: WritingEditorModel
    @State private var library = WritingLibrary()
    @State private var attachMaterials = false
    @State private var reviewMode = "纠错与标点"
    @State private var showLeaveConfirm = false
    @State private var showUndoConfirm = false
    @State private var message: String?

    init(draft: WritingDraft) { _model = StateObject(wrappedValue: WritingEditorModel(draft: draft)) }

    private var materials: [ProjectMaterial] { attachMaterials ? library.reviewMaterials(projectID: model.draft.projectID) : [] }
    private var instruction: String {
        switch reviewMode {
        case "精简表达": return "删去重复和套话，压缩表达但不遗漏关键信息。"
        case "整理结构": return "整理段落与层次，保留原有事实和语气。"
        default: return "修正明确的错别字、语法和标点；区分中文句号与小数点、域名和代码中的点，保留技术文本。"
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("文稿标题", text: Binding(get: { model.draft.title }, set: { model.edit(title: $0) }))
                Picker("所属项目", selection: Binding<UUID?>(get: { model.draft.projectID }, set: { model.edit(projectID: .some($0)); attachMaterials = false })) {
                    Text("不关联项目").tag(UUID?.none)
                    ForEach(library.projects) { Text($0.title).tag(Optional($0.id)) }
                }
                TextEditor(text: Binding(get: { model.draft.text }, set: { model.edit(text: $0) }))
                    .frame(minHeight: 300).accessibilityLabel("文稿正文")
                Text("\(model.draft.text.count) / \(WritingLibrary.maxTextChars) 字 · \(model.saveStatus)")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button(model.draft.text.isEmpty ? "粘贴" : "追加粘贴") {
                        if let text = ConcealedPasteboard.readNonConcealedStringForUserPaste() {
                            let merged = model.draft.text.isEmpty ? text : (model.draft.text + "\n" + text)
                            model.edit(text: merged)
                            message = model.draft.text.isEmpty ? "已粘贴" : "已追加到文末"
                        } else {
                            message = "剪贴板为空或受隐私保护"
                        }
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Button("复制正文") {
                        UIPasteboard.general.string = model.draft.text
                        message = "已复制正文"
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.draft.text.isEmpty)
                    Spacer()
                    Button("保存") {
                        if model.flush() { message = "已保存" }
                    }
                    .buttonStyle(.borderless)
                }
            } header: { Text("正文") } footer: { Text("自动保存在本机，不受键盘临时草稿过期清理影响。关闭前会再次保存。") }

            Section("审校") {
                Picker("修改方向", selection: $reviewMode) {
                    ForEach(["纠错与标点", "精简表达", "整理结构"], id: \.self) { Text($0) }
                }.disabled(model.isReviewing)
                Button("离线检查与排版建议") { model.suggestOffline(config: appState.aiConfig) }
                    .disabled(model.draft.text.isEmpty)
                if model.draft.projectID != nil {
                    Toggle("附带已允许的项目资料", isOn: $attachMaterials).disabled(model.isReviewing)
                    if attachMaterials {
                        DisclosureGroup("将发送的参考资料（\(materials.count) 份）") {
                            if materials.isEmpty { Text("当前项目没有允许附带的资料。") }
                            ForEach(materials) { material in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(material.title).font(.subheadline.weight(.semibold))
                                    Text(material.text).font(.caption).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                if model.isReviewing {
                    HStack { ProgressView(); Text("正在生成建议，原文未修改") }
                    Button("停止审校", role: .destructive) { model.cancelReview() }
                } else {
                    Button("发送正文并生成审校建议") { model.review(config: appState.aiConfig, materials: materials, instruction: instruction) }
                        .disabled(!appState.aiConfig.isConfigured || model.draft.text.isEmpty || model.draft.text.count > 8000)
                }
                Text("在线审校会将正文及上方预览的资料发给已配置的模型，不附加其他个人记忆。结果须手动采用，继续编辑会取消旧请求。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("在线整稿审校限 8000 字，超长文稿请分段。模型仍可能漏改或漏写，采用前请核对差异。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !model.streamingOutput.isEmpty {
                Section("生成中（尚不可采用）") { Text(model.streamingOutput).textSelection(.enabled) }
            }
            if let proposal = model.proposal {
                Section("修订建议") {
                    if proposal.original.count + proposal.output.count <= 8000 {
                        LXDiffHighlightText(report: AITextDiffEngine.diff(original: proposal.original, revised: proposal.output))
                    } else {
                        DisclosureGroup("审校前原文") { Text(proposal.original).textSelection(.enabled) }
                        Text(proposal.output).textSelection(.enabled)
                    }
                    Button("采用修订（保留撤销）") { model.applyProposal() }
                        .disabled(!proposal.canApply(to: model.draft) || proposal.output == model.draft.text)
                    Button("复制建议，不改正文") { UIPasteboard.general.string = proposal.output; message = "已复制建议" }
                }
            }
            if !model.undoTexts.isEmpty { Section { Button("恢复采用前的正文") { showUndoConfirm = true } } }
            if let error = model.error { Section("需要处理") { Text(error).foregroundStyle(Color(Design.Palette.error)) } }
        }
        .navigationTitle("编辑文稿").navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(model.isDirty)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { if model.flush() { dismiss() } else { showLeaveConfirm = true } }
            }
        }
        .confirmationDialog("正文尚未保存", isPresented: $showLeaveConfirm, titleVisibility: .visible) {
            Button("复制正文并关闭") { UIPasteboard.general.string = model.draft.text; dismiss() }
            Button("继续编辑", role: .cancel) {}
        } message: { Text("可能发生资料冲突或存储失败。请复制正文后再重新打开文稿，避免丢失。") }
        .confirmationDialog("恢复采用前的正文？", isPresented: $showUndoConfirm, titleVisibility: .visible) {
            Button("恢复") { model.undo() }
            Button("取消", role: .cancel) {}
        } message: { Text("将覆盖当前正文，包括采用后的手动修改。最近的采用前正文会随文稿保存在本机。") }
        .onAppear {
            do { library = try WritingLibraryStore.shared.load() }
            catch { model.error = error.localizedDescription }
        }
        .onChange(of: scenePhase) { phase in if phase != .active { _ = model.flush() } }
        .onDisappear { model.cancelReview(); _ = model.flush() }
        .lxToast($message)
    }
}
