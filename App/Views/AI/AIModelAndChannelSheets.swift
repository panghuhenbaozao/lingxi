import SwiftUI

/// 模型指派目标（主模型 / 快模型 / 深模型 / 视觉模型）
enum AIModelAssignTarget: String, Identifiable {
    case primary, fast, deep, vision
    var id: String { rawValue }
    var title: String {
        switch self {
        case .primary: return "选择主模型"
        case .fast: return "选择快模型"
        case .deep: return "选择深度模型"
        case .vision: return "选择视觉模型"
        }
    }
}

/// 自定义 HTTP Headers 管理弹窗（适配 OpenRouter、自建网关、CF Access 等鉴权与路由 Header）
struct AICustomHeadersSheet: View {
    @Binding var headers: [String: String]
    @Environment(\.dismiss) private var dismiss
    let onMessage: (String) -> Void

    @State private var newKey = ""
    @State private var newValue = ""

    private var sortedKeys: [String] {
        headers.keys.sorted()
    }

    var body: some View {
        NavigationStack {
            List {
                Section("快捷预设") {
                    Button {
                        headers["HTTP-Referer"] = "https://lingxi.ime"
                        headers["X-Title"] = "Lingxi IME"
                        onMessage("已添加 OpenRouter 推荐 Header")
                    } label: {
                        Label("填入 OpenRouter 标识 Header", systemImage: "sparkles")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color(Design.Palette.accent))
                    }
                }

                Section("新增 Header") {
                    TextField("Header 名称（如 X-Custom-Auth）", text: $newKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    TextField("Header 值", text: $newValue)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    Button("添加") {
                        let k = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        let v = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty, !v.isEmpty else { return }
                        headers[k] = v
                        newKey = ""
                        newValue = ""
                        onMessage("已添加 Header：\(k)")
                    }
                    .disabled(newKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("已配置（\(sortedKeys.count)）") {
                    if sortedKeys.isEmpty {
                        LXEmptyState(
                            icon: "network",
                            title: "暂无自定义 Header",
                            message: "大部分官方接口无需设置；使用中转网关、OpenRouter 或私有代理时可按需添加。"
                        )
                    } else {
                        ForEach(sortedKeys, id: \.self) { k in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(k)
                                    .font(.footnote.weight(.semibold).monospaced())
                                    .foregroundStyle(Color(Design.Palette.ink))
                                Text(headers[k] ?? "")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Color(Design.Palette.stone))
                                    .lineLimit(2)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    headers.removeValue(forKey: k)
                                    onMessage("已删除 Header：\(k)")
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("自定义 HTTP Headers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
