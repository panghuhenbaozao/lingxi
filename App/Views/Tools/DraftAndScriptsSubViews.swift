import SwiftUI
import UIKit

// MARK: - L2 工具子页 5：草稿防丢黑匣子（24 小时纯本地留底）

struct DraftRecoverySubView: View {
    @State private var drafts: [SavedDraftRecord] = []
    @State private var confirmClearAll = false
    @State private var toast: String?

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(Color(Design.Palette.success))
                    Text("仅保存在本机 24 小时后自动销毁、永不上云；密码框、无痕模式、银行卡/身份证与强密码均自动跳过。")
                        .font(.caption)
                        .foregroundStyle(Color(Design.Palette.stone))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }

            if drafts.isEmpty {
                Section {
                    LXEmptyState(
                        icon: "clock.arrow.circlepath",
                        title: "暂无防丢草稿",
                        message: "当你在任意 App 打出 ≥18 字长内容并换行或切出时，会自动在这里留底，防止页面刷新或闪退丢字。"
                    )
                }
            } else {
                Section("最近 24 小时留底草稿 · \(drafts.count)") {
                    ForEach(drafts) { rec in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(rec.text)
                                .font(.subheadline)
                                .foregroundStyle(Color(Design.Palette.ink))
                                .lineLimit(5)
                                .textSelection(.enabled)
                            HStack(spacing: 8) {
                                LXTag(text: "\(rec.charCount) 字")
                                Text(rec.updatedAt, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(Color(Design.Palette.stone))
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = rec.text
                                    toast = "已复制完整草稿"
                                } label: {
                                    Label("复制捞回", systemImage: "doc.on.doc")
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: true))
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                DraftRecoveryStore.delete(id: rec.id)
                                drafts = DraftRecoveryStore.load()
                                toast = "已删除草稿"
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("草稿防丢黑匣子")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($toast)
        .toolbar {
            if !drafts.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空", role: .destructive) {
                        confirmClearAll = true
                    }
                }
            }
        }
        .confirmationDialog("清空全部防丢草稿？", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("全部清空", role: .destructive) {
                DraftRecoveryStore.clearAll()
                drafts = []
                toast = "已清空防丢草稿黑匣子"
            }
        }
        .onAppear {
            drafts = DraftRecoveryStore.load()
        }
    }
}

// MARK: - L2 工具子页 6：高情商离线话术口袋

struct SocialScriptBankSubView: View {
    @State private var query = ""
    @State private var selectedCategory: SocialScriptCategory? = nil
    @State private var selectedTone: SocialScriptTone? = nil
    @State private var toast: String?

    var body: some View {
        let items = SocialScriptBank.filter(category: selectedCategory, tone: selectedTone, query: query)
        List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color(Design.Palette.muted))
                    TextField("搜索场景（如：借钱、催还钱、迟到、闲鱼、押金…）", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        categoryChip(nil, title: "全部分类")
                        ForEach(SocialScriptCategory.allCases) { cat in
                            categoryChip(cat, title: cat.rawValue)
                        }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        toneChip(nil, title: "全部语气")
                        ForEach(SocialScriptTone.allCases) { tone in
                            toneChip(tone, title: tone.rawValue)
                        }
                    }
                }
            }

            Section("精选离线话术 · \(items.count) 条（无需 API 密钥）") {
                if items.isEmpty {
                    LXEmptyState(icon: "text.bubble", title: "没有匹配的话术", message: "换个关键词或重置筛选条件试试。")
                } else {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                LXTag(text: item.scenario, tint: Color(Design.Palette.accent), filled: true)
                                LXTag(text: item.tone.rawValue)
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = item.text
                                    toast = "已复制「\(item.scenario)」话术"
                                } label: {
                                    Label("复制", systemImage: "doc.on.doc")
                                }
                                .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                            }
                            Text(item.text)
                                .font(.subheadline)
                                .foregroundStyle(Color(Design.Palette.ink))
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("高情商离线话术口袋")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($toast)
    }

    private func categoryChip(_ cat: SocialScriptCategory?, title: String) -> some View {
        let active = (selectedCategory == cat)
        return Button {
            selectedCategory = cat
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .frame(height: 30)
                .foregroundStyle(active ? Color.white : Color(Design.Palette.ink))
                .background(active ? Color(Design.Palette.accent) : Color(Design.Palette.surface), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func toneChip(_ tone: SocialScriptTone?, title: String) -> some View {
        let active = (selectedTone == tone)
        return Button {
            selectedTone = tone
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .foregroundStyle(active ? Color.white : Color(Design.Palette.stone))
                .background(active ? Color(Design.Palette.slate) : Color(Design.Palette.surface), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
