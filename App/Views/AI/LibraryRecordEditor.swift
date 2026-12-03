import SwiftUI

struct LibraryRecordEditor: View {
    enum Target: Identifiable {
        case material(ProjectMaterial?), term(TranslationTerm?)
        var id: String {
            switch self {
            case .material(let item): return "material" + (item?.id.uuidString ?? "new")
            case .term(let item): return "term" + (item?.id.uuidString ?? "new")
            }
        }
    }
    @Environment(\.dismiss) private var dismiss
    let target: Target
    let library: WritingLibrary
    @State private var title: String
    @State private var text: String
    @State private var projectID: UUID?
    @State private var language: String
    @State private var enabled: Bool
    @State private var error: String?

    init(target: Target, library: WritingLibrary) {
        self.target = target
        self.library = library
        switch target {
        case .material(let item):
            _title = State(initialValue: item?.title ?? "")
            _text = State(initialValue: item?.text ?? "")
            _projectID = State(initialValue: item?.projectID ?? library.projects.first?.id)
            _language = State(initialValue: "en")
            _enabled = State(initialValue: item?.allowsAI ?? false)
        case .term(let item):
            _title = State(initialValue: item?.source ?? "")
            _text = State(initialValue: item?.target ?? "")
            _projectID = State(initialValue: item?.projectID)
            _language = State(initialValue: item?.targetLanguage ?? "en")
            _enabled = State(initialValue: item?.isEnabled ?? true)
        }
    }

    private var isMaterial: Bool { if case .material = target { return true }; return false }

    private var canSave: Bool {
        let hasTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return isMaterial ? (hasTitle && hasText && projectID != nil) : (hasTitle && hasText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(isMaterial ? "资料标题" : "原词", text: $title)
                    Picker("所属项目", selection: $projectID) {
                        if !isMaterial { Text("通用术语").tag(UUID?.none) }
                        ForEach(library.projects) { Text($0.title).tag(Optional($0.id)) }
                    }
                    if isMaterial {
                        TextEditor(text: $text).frame(minHeight: 240).accessibilityLabel("资料正文")
                        Text("\(text.count) / \(WritingLibrary.maxTextChars) 字").font(.caption).foregroundStyle(.secondary)
                        Toggle("允许在本项目审校中选用", isOn: $enabled)
                        Text("默认不发送。启用后仍需在文稿页勾选附带资料。每次最多前四份，每份前 1600 字，可在发送前预览。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        TextField("固定译名", text: $text)
                        Picker("目标语言", selection: $language) {
                            ForEach(TranslationTerm.languages, id: \.self) { Text(Locale(identifier: "zh_CN").localizedString(forLanguageCode: $0) ?? $0).tag($0) }
                        }
                        Toggle("启用术语", isOn: $enabled)
                        Text("译名只用于指定目标语言。项目术语优先于同名通用术语。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(Color(Design.Palette.error)) } }
            }
            .navigationTitle(isMaterial ? "项目资料" : "翻译术语").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        do {
            try WritingLibraryStore.shared.update(expectedGeneration: library.generation) { current in
                switch target {
                case .material(let previous):
                    guard let projectID else { throw WritingLibraryError.invalidData }
                    var value = previous ?? ProjectMaterial(title: title, text: text, projectID: projectID)
                    value.title = title; value.text = text; value.projectID = projectID; value.allowsAI = enabled
                    if let index = current.materials.firstIndex(where: { $0.id == value.id }) { current.materials[index] = value }
                    else { current.materials.append(value) }
                case .term(let previous):
                    var value = previous ?? TranslationTerm(source: title, target: text, targetLanguage: language)
                    value.source = title; value.target = text; value.targetLanguage = language; value.projectID = projectID; value.isEnabled = enabled
                    if let index = current.terms.firstIndex(where: { $0.id == value.id }) { current.terms[index] = value }
                    else { current.terms.append(value) }
                }
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
