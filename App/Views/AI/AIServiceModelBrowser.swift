import SwiftUI

/// 勾选用于切换的模型、设默认模型，并可给长模型 ID 起短显示名。
struct AIServiceModelBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var service: AIProviderProfile
    @State private var query = ""
    @State private var manualID = ""
    @State private var aliasID: String?
    @State private var aliasText = ""

    private var models: [AIModelInfo] {
        var all = service.fetchedModels
        let known = Set(all.map(\.id))
        all += service.selectableModels.filter { !known.contains($0) }.map { AIModelInfo(id: $0) }
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }
            .filter { query.isEmpty || "\($0.id) \(service.displayName(forModel: $0.id))".localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("手动填写模型 ID", text: $manualID)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("添加") {
                            let model = manualID.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !model.isEmpty else { return }
                            if !service.enabledModels.contains(model) { service.enabledModels.append(model) }
                            if service.model.isEmpty { service.model = model }
                            manualID = ""
                        }.disabled(manualID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } footer: {
                    Text("勾选的模型会出现在 App 和键盘的切换列表里。分类按接口信息和模型名推测，具体能力以服务商为准。")
                }
                ForEach(AIModelKind.allCases) { kind in
                    let entries = models.filter { AIModelKind.of($0, provider: service.provider) == kind }
                    if !entries.isEmpty {
                        Section(kind.title) {
                            ForEach(entries) { model in
                                modelRow(model)
                            }
                        }
                    }
                }
                if models.isEmpty {
                    LXEmptyState(icon: "list.bullet", title: "还没有模型列表",
                                 message: "返回编辑页拉取列表，或在上面直接添加服务商提供的模型 ID。")
                }
            }
            .searchable(text: $query, prompt: "搜索模型")
            .navigationTitle("选择模型（\(service.selectableModels.count) 个）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .alert("模型显示名", isPresented: Binding(get: { aliasID != nil }, set: { if !$0 { aliasID = nil } })) {
                TextField("留空使用模型 ID", text: $aliasText)
                Button("取消", role: .cancel) { aliasID = nil }
                Button("保存") {
                    if let aliasID {
                        let cleaned = aliasText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if cleaned.isEmpty { service.modelAliases.removeValue(forKey: aliasID) }
                        else { service.modelAliases[aliasID] = cleaned }
                    }
                    aliasID = nil
                }
            }
        }
    }

    private func modelRow(_ model: AIModelInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { service.selectableModels.contains(model.id) },
                set: { selected in
                    if selected {
                        if !service.enabledModels.contains(model.id) { service.enabledModels.append(model.id) }
                    } else if service.model != model.id {
                        service.enabledModels.removeAll { $0 == model.id }
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(service.displayName(forModel: model.id)).font(.body.weight(.medium))
                    Text(model.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(service.model == model.id)
            HStack {
                if service.model == model.id {
                    Label("默认模型", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                } else {
                    Button("设为默认") {
                        service.model = model.id
                        if !service.enabledModels.contains(model.id) { service.enabledModels.append(model.id) }
                    }.buttonStyle(.borderless)
                }
                Spacer()
                Button("改显示名") {
                    aliasText = service.modelAliases[model.id] ?? ""
                    aliasID = model.id
                }.buttonStyle(.borderless)
            }.font(.caption)
        }.padding(.vertical, 3)
    }
}
