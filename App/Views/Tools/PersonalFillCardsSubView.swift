import SwiftUI
import UIKit

// MARK: - L2 工具子页 4：个人速填名片夹（家/公司收件地址、企业开票、车牌联系）

struct PersonalFillCardsSubView: View {
    @EnvironmentObject private var appState: AppState
    @State private var cards: [PersonalFillCard] = []
    @State private var showCreateSheet = false
    @State private var editingCard: PersonalFillCard?
    @State private var toast: String?

    var body: some View {
        List {
            Section {
                ConfigurationDeliveryCard()
                LXFlowLayout(spacing: 8, lineSpacing: 8) {
                    Button {
                        showCreateSheet = true
                    } label: {
                        Label("新建速填名片", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: true))

                    Button {
                        importFromClipboard()
                    } label: {
                        Label("从剪贴板智能识别建卡", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                }
                .padding(.vertical, 4)
            } header: {
                Text("快捷操作")
            } footer: {
                Text("保存后可在键盘「剪贴板 → 名片」直接单字段点填，或在任意输入框打 vdz（地址）/ vkp（开票）/ vmp（名片）/ vcp（车牌）毫秒召唤。")
            }

            if cards.isEmpty {
                Section {
                    LXEmptyState(
                        icon: "person.text.rectangle.fill",
                        title: "还没有个人速填名片",
                        message: "复制一段收件地址或开票抬头点上方「智能识别建卡」，或手动新建一张常用名片。"
                    )
                }
            } else {
                Section("已存速填名片 · \(cards.count)") {
                    ForEach(cards) { card in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: card.kind.systemIcon)
                                    .foregroundStyle(Color(Design.Palette.accent))
                                Text(card.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color(Design.Palette.ink))
                                Spacer()
                                LXTag(text: card.kind.displayTitle)
                            }
                            ForEach(card.nonEmptyFields) { field in
                                HStack(spacing: 8) {
                                    Text(field.label)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color(Design.Palette.stone))
                                        .frame(width: 48, alignment: .leading)
                                    Text(field.value)
                                        .font(.footnote)
                                        .foregroundStyle(Color(Design.Palette.ink))
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Button("复制") {
                                        UIPasteboard.general.string = field.value
                                        toast = "已复制\(field.label)"
                                    }
                                    .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                                }
                            }
                            HStack(spacing: 8) {
                                Button {
                                    UIPasteboard.general.string = card.formattedFullText
                                    toast = "已复制整张名片"
                                } label: {
                                    Label("复制整张", systemImage: "doc.on.doc")
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: false))

                                Button {
                                    editingCard = card
                                } label: {
                                    Label("编辑", systemImage: "pencil")
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                            }
                            .padding(.top, 2)
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                PersonalFillCardStore.delete(id: card.id)
                                cards = PersonalFillCardStore.load()
                                appState.refreshConfigurationDeliveryStatus()
                                toast = "已删除名片"
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("个人速填名片夹")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($toast)
        .onAppear {
            cards = PersonalFillCardStore.load()
        }
        .sheet(isPresented: $showCreateSheet) {
            PersonalFillCardEditorSheet(initial: nil) { saved in
                PersonalFillCardStore.upsert(saved)
                cards = PersonalFillCardStore.load()
                appState.refreshConfigurationDeliveryStatus()
                toast = "已保存「\(saved.title)」"
            }
        }
        .sheet(item: $editingCard) { card in
            PersonalFillCardEditorSheet(initial: card) { saved in
                PersonalFillCardStore.upsert(saved)
                cards = PersonalFillCardStore.load()
                appState.refreshConfigurationDeliveryStatus()
                toast = "已更新「\(saved.title)」"
            }
        }
    }

    private func importFromClipboard() {
        guard let raw = ConcealedPasteboard.readNonConcealedStringForUserPaste() else {
            toast = ConcealedPasteboard.isConcealed() ? "保险箱受保护机密不可直接导入普通名片夹" : "系统剪贴板为空"
            return
        }
        guard let card = PersonalFillCardStore.buildCardFromRawText(raw) else {
            toast = "未在剪贴板中识别到完整的收件地址或开票信息"
            return
        }
        PersonalFillCardStore.upsert(card)
        cards = PersonalFillCardStore.load()
        appState.refreshConfigurationDeliveryStatus()
        toast = "已智能建卡「\(card.title)」（\(card.fields.count) 项）"
    }
}

private struct PersonalFillCardEditorSheet: View {
    let initial: PersonalFillCard?
    let onSave: (PersonalFillCard) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var kind: PersonalCardKind
    @State private var fields: [PersonalCardField]

    init(initial: PersonalFillCard?, onSave: @escaping (PersonalFillCard) -> Void) {
        self.initial = initial
        self.onSave = onSave
        let k = initial?.kind ?? .homeAddress
        _title = State(initialValue: initial?.title ?? k.displayTitle)
        _kind = State(initialValue: k)
        _fields = State(initialValue: initial?.fields ?? k.defaultFieldLabels.map { PersonalCardField(label: $0, value: "") })
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && fields.contains(where: { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("名片名称（如：家里收件、公司开票）", text: $title)
                    Picker("类型", selection: $kind) {
                        ForEach(PersonalCardKind.allCases) { item in
                            Text("\(item.badgePrefix) \(item.displayTitle)").tag(item)
                        }
                    }
                    .onChange(of: kind) { newKind in
                        if initial == nil {
                            let hasTypedValues = fields.contains { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                            let isDefaultTitle = PersonalCardKind.allCases.contains { $0.displayTitle == title }
                            if isDefaultTitle || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                title = newKind.displayTitle
                            }
                            if !hasTypedValues {
                                fields = newKind.defaultFieldLabels.map { PersonalCardField(label: $0, value: "") }
                            }
                        }
                    }
                }

                Section("结构化字段（键盘可逐项单点填入）") {
                    ForEach($fields) { $field in
                        HStack(spacing: 8) {
                            TextField("标签", text: $field.label)
                                .font(.caption.weight(.semibold))
                                .frame(width: 64)
                            TextField("填写内容", text: $field.value)
                                .font(.subheadline)
                        }
                    }
                    .onDelete { offsets in
                        fields.remove(atOffsets: offsets)
                    }
                    Button {
                        fields.append(PersonalCardField(label: "备注", value: ""))
                    } label: {
                        Label("添加字段", systemImage: "plus.circle")
                    }
                }
            }
            .navigationTitle(initial == nil ? "新建速填名片" : "编辑名片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let card = PersonalFillCard(
                            id: initial?.id ?? UUID(),
                            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                            kind: kind,
                            fields: fields.filter { !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        )
                        onSave(card)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
        }
    }
}
