import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct WritingLibraryView: View {
    @EnvironmentObject private var appState: AppState
    @State private var library = WritingLibrary()
    @State private var query = ""
    @State private var kind: WritingSearchEntry.Kind?
    @State private var selectedProject: UUID?
    @State private var entries: [WritingSearchEntry] = []
    @State private var editorDraft: WritingDraft?
    @State private var recordEditor: LibraryRecordEditor.Target?
    @State private var detailEntry: WritingSearchEntry?
    @State private var pendingDelete: WritingSearchEntry?
    @State private var projectName = ""
    @State private var showProjectAlert = false
    @State private var renamingProject: WritingProject?
    @State private var renameProjectText = ""
    @State private var pendingDeleteProject: WritingProject?
    @State private var detailToast: String?
    @State private var exportDocument: PromptsJSONDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var incomingLibrary: WritingLibrary?
    @State private var mergePreview: WritingLibrary.MergePreview?
    @State private var previewGeneration: UUID?
    @State private var message: String?
    @State private var loadFailed = false

    private var results: [WritingSearchEntry] {
        WritingSearchEntry.search(query, in: entries).filter { kind == nil || $0.kind == kind }
    }

    var body: some View {
        List {
            Section {
                Picker("显示", selection: $kind) {
                    Text("全部内容").tag(WritingSearchEntry.Kind?.none)
                    ForEach(WritingSearchEntry.Kind.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                Picker("项目", selection: $selectedProject) {
                    Text("全部项目").tag(UUID?.none)
                    ForEach(library.projects) { Text($0.title).tag(Optional($0.id)) }
                }
                if !library.projects.isEmpty {
                    Text("项目：" + library.projects.map(\.title).joined(separator: "、"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let currentProjID = selectedProject,
                   let currentProj = library.projects.first(where: { $0.id == currentProjID }) {
                    HStack(spacing: 10) {
                        Button("重命名当前项目") {
                            renameProjectText = currentProj.title
                            renamingProject = currentProj
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                        Button("删除项目", role: .destructive) {
                            pendingDeleteProject = currentProj
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false, tint: Color(Design.Palette.error)))
                    }
                }
            } footer: { Text("本地统一搜索，不读取保险箱，不上传搜索内容。") }
            if loadFailed {
                Section { Button("重新读取资料") { reload() } }
            } else if results.isEmpty {
                Section { Text("没有匹配内容，可减少关键词、切换分类或从右上角新建。").foregroundStyle(.secondary) }
            } else {
                ForEach(WritingSearchEntry.Kind.allCases, id: \.self) { sectionKind in
                    let group = results.filter { $0.kind == sectionKind }
                    if !group.isEmpty {
                        Section(sectionKind.rawValue) {
                            ForEach(group) { entry in
                                Button { open(entry) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(entry.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                        Text(String(entry.text.prefix(160))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                .swipeActions(allowsFullSwipe: false) {
                                    if [.draft, .material, .term].contains(entry.kind) {
                                        Button("删除", role: .destructive) { pendingDelete = entry }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("文稿与资料").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索标题、正文或多个关键词")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { createDraft() } label: { Label("新建文稿", systemImage: "square.and.pencil") }
                    Button { showProjectAlert = true } label: { Label("新建项目", systemImage: "folder.badge.plus") }
                    Button { recordEditor = .material(nil) } label: { Label("新增项目资料", systemImage: "doc.badge.plus") }
                        .disabled(library.projects.isEmpty)
                    Button { recordEditor = .term(nil) } label: { Label("新增翻译术语", systemImage: "character.book.closed") }
                    Divider()
                    Button { prepareExport() } label: { Label("导出资料副本（明文）", systemImage: "square.and.arrow.up") }
                    Button { showImporter = true } label: { Label("导入并预览合并", systemImage: "square.and.arrow.down") }
                } label: { Image(systemName: "plus.circle") }
                .accessibilityLabel("新建与迁移资料").help("新建与迁移资料").disabled(loadFailed)
            }
        }
        .onAppear { reload() }
        .onChange(of: selectedProject) { _ in rebuildEntries() }
        .alert("新建项目", isPresented: $showProjectAlert) {
            TextField("项目名称", text: $projectName)
            Button("取消", role: .cancel) { projectName = "" }
            Button("创建") {
                let clean = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
                projectName = ""
                guard !clean.isEmpty else { message = "项目名称不能为空"; return }
                mutate { $0.projects.append(WritingProject(title: clean)) }
            }
        }
        .alert("重命名项目", isPresented: Binding(get: { renamingProject != nil }, set: { if !$0 { renamingProject = nil } })) {
            TextField("项目名称", text: $renameProjectText)
            Button("取消", role: .cancel) { renamingProject = nil }
            Button("保存") {
                let clean = renameProjectText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let proj = renamingProject, !clean.isEmpty else { renamingProject = nil; return }
                mutate { lib in
                    if let idx = lib.projects.firstIndex(where: { $0.id == proj.id }) {
                        lib.projects[idx].title = clean
                    }
                }
                renamingProject = nil
            }
        }
        .confirmationDialog("删除项目「\(pendingDeleteProject?.title ?? "")」？", isPresented: Binding(get: { pendingDeleteProject != nil }, set: { if !$0 { pendingDeleteProject = nil } }), titleVisibility: .visible) {
            Button("仅删除项目（保留文稿）", role: .destructive) {
                guard let proj = pendingDeleteProject else { return }
                mutate { lib in
                    lib.projects.removeAll { $0.id == proj.id }
                    for i in lib.drafts.indices where lib.drafts[i].projectID == proj.id { lib.drafts[i].projectID = nil }
                    for i in lib.terms.indices where lib.terms[i].projectID == proj.id { lib.terms[i].projectID = nil }
                    lib.materials.removeAll { $0.projectID == proj.id }
                }
                if selectedProject == proj.id { selectedProject = nil }
                pendingDeleteProject = nil
            }
        } message: {
            Text("项目专属资料会随项目删除，文稿和术语将转为通用保留。")
        }
        .confirmationDialog("删除此条内容？", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let entry = pendingDelete else { return }
                mutate {
                    $0.drafts.removeAll { entry.kind == .draft && $0.id.uuidString == entry.recordID }
                    $0.materials.removeAll { entry.kind == .material && $0.id.uuidString == entry.recordID }
                    $0.terms.removeAll { entry.kind == .term && $0.id.uuidString == entry.recordID }
                }
                pendingDelete = nil
            }
        } message: { Text("删除后无法在此恢复，请先导出副本。") }
        .sheet(item: $editorDraft, onDismiss: reload) { draft in
            NavigationStack { WritingEditorView(draft: draft).environmentObject(appState) }
        }
        .sheet(item: $recordEditor, onDismiss: reload) { target in LibraryRecordEditor(target: target, library: library) }
        .sheet(item: $detailEntry, onDismiss: reload) { entry in
            NavigationStack {
                if entry.kind == .template {
                    AIParameterizedRunnerView(initialTemplateID: entry.recordID).environmentObject(appState)
                } else {
                    Form {
                        Section(entry.kind.rawValue) { Text(entry.title).font(.headline); Text(entry.text).textSelection(.enabled) }
                        Section {
                            Button("复制内容") { UIPasteboard.general.string = entry.text; detailToast = "已复制" }
                        }
                    }
                    .navigationTitle("内容详情")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("关闭") { detailEntry = nil } }
                    }
                    .lxToast($detailToast)
                }
            }
        }
        .fileExporter(isPresented: $showExporter, document: exportDocument, contentType: .json, defaultFilename: "lingxi-writing-library") {
            if case .failure(let error) = $0 {
                let ns = error as NSError
                if !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) {
                    message = error.localizedDescription
                }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= WritingLibrary.maxBytes else { throw WritingLibraryError.invalidData }
                let incoming = try WritingLibrary.decode(Data(contentsOf: url))
                let current = try WritingLibraryStore.shared.load()
                mergePreview = try current.merging(incoming)
                previewGeneration = current.generation
                incomingLibrary = incoming
            } catch {
                let ns = error as NSError
                if !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) {
                    message = error.localizedDescription
                }
            }
        }
        .alert("合并资料", isPresented: Binding(get: { incomingLibrary != nil }, set: { if !$0 { incomingLibrary = nil } })) {
            Button("取消", role: .cancel) { incomingLibrary = nil }
            Button("确认合并") { importPreview() }
        } message: {
            Text("新增 \(mergePreview?.additions ?? 0) 条，同 ID 冲突 \(mergePreview?.conflicts ?? 0) 条保留本地。导入资料默认关闭 AI 附带权限，不修改模型密钥。")
        }
        .lxToast($message)
    }

    private func reload() {
        do { library = try WritingLibraryStore.shared.load(); loadFailed = false; rebuildEntries() }
        catch { loadFailed = true; message = error.localizedDescription }
    }

    private func rebuildEntries() {
        var result: [WritingSearchEntry] = []
        func append(_ id: String, _ kind: WritingSearchEntry.Kind, _ title: String, _ text: String) {
            result.append(WritingSearchEntry(id: kind.rawValue + id, kind: kind, title: title, text: text, recordID: id))
        }
        for d in library.drafts where selectedProject == nil || d.projectID == selectedProject { append(d.id.uuidString, .draft, d.title, d.text) }
        for m in library.materials where selectedProject == nil || m.projectID == selectedProject { append(m.id.uuidString, .material, m.title, m.text) }
        for t in library.terms where selectedProject == nil || t.projectID == nil || t.projectID == selectedProject { append(t.id.uuidString, .term, t.source, "\(t.targetLanguage) → \(t.target)") }
        for item in ClipboardStore.items() { append(item.id.uuidString, .clipboard, item.category.badgeText, item.text) }
        for p in QuickPhraseStore.load() { append(p.id.uuidString, .phrase, p.title, p.content) }
        for c in appState.aiConfig.contextCards { append(c.id, .card, c.title, c.content) }
        for t in PromptVariableEngine.featuredTemplates { append(t.id, .template, t.title, t.userPromptTemplate) }
        for t in appState.aiConfig.customPrompts where PromptVariableEngine.hasInteractiveVariables(in: t.instruction) { append("custom_" + t.id, .template, t.title, t.instruction) }
        for h in AIRecentHistoryStore.load() { append(h.id, .history, h.title, h.output) }
        entries = result
    }

    private func open(_ entry: WritingSearchEntry) {
        switch entry.kind {
        case .draft: editorDraft = library.drafts.first { $0.id.uuidString == entry.recordID }
        case .material: recordEditor = .material(library.materials.first { $0.id.uuidString == entry.recordID })
        case .term: recordEditor = .term(library.terms.first { $0.id.uuidString == entry.recordID })
        default: detailEntry = entry
        }
    }

    private func mutate(_ edit: (inout WritingLibrary) throws -> Void) {
        do { library = try WritingLibraryStore.shared.update(edit); rebuildEntries() }
        catch { message = error.localizedDescription }
    }

    private func createDraft() {
        let draft = WritingDraft(title: "未命名文稿", text: "", projectID: selectedProject)
        do {
            library = try WritingLibraryStore.shared.update { $0.drafts.insert(draft, at: 0) }
            rebuildEntries(); editorDraft = draft
        } catch { message = error.localizedDescription }
    }

    private func prepareExport() {
        do { exportDocument = PromptsJSONDocument(data: try JSONEncoder().encode(WritingLibraryStore.shared.load())); showExporter = true }
        catch { message = error.localizedDescription }
    }

    private func importPreview() {
        guard let incoming = incomingLibrary, let previewGeneration else { return }
        do {
            library = try WritingLibraryStore.shared.update(expectedGeneration: previewGeneration) { $0 = try $0.merging(incoming).library }
            rebuildEntries(); message = "资料已合并，冲突内容保留本地"
        } catch { message = error.localizedDescription }
        incomingLibrary = nil
    }
}
