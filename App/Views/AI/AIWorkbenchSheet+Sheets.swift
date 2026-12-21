import SwiftUI
import UIKit

/// 工作台多话题会话管理 Sheet（切换、新建、置顶、删除、导出 Markdown）
struct AIWorkbenchThreadsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var threads: [AIWorkbenchThread]
    @Binding var activeThreadID: String
    let onNewThread: () -> Void
    let onNotify: (String) -> Void
    @State private var sheetToast: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onNewThread()
                        dismiss()
                    } label: {
                        Label("开启新话题对话", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.accent))
                    }
                }

                Section("全部话题 · \(threads.count)") {
                    let orderedThreads = threads.sorted { lhs, rhs in
                        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                        return lhs.updatedAt > rhs.updatedAt
                    }
                    ForEach(orderedThreads) { th in
                        let isCurrent = th.id == activeThreadID
                        Button {
                            activeThreadID = th.id
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: th.isPinned ? "pin.fill" : "bubble.left.and.bubble.right")
                                    .font(.subheadline)
                                    .foregroundStyle(isCurrent ? Color(Design.Palette.accent) : Color(Design.Palette.stone))
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(th.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color(Design.Palette.ink))
                                            .lineLimit(1)
                                        if isCurrent {
                                            LXTag(text: "当前", tint: Color(Design.Palette.accent), filled: true)
                                        }
                                    }
                                    Text("\(th.turns.count) 条消息 · \(th.updatedAt.formatted(.relative(presentation: .named)))")
                                        .font(.caption2)
                                        .foregroundStyle(Color(Design.Palette.stone))
                                }
                                Spacer()
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if threads.count > 1 {
                                Button(role: .destructive) {
                                    guard AIWorkbenchThreadsStore.deleteThread(id: th.id) else {
                                        sheetToast = "删除失败，请重试"
                                        return
                                    }
                                    threads.removeAll { $0.id == th.id }
                                    if activeThreadID == th.id, let first = threads.first {
                                        activeThreadID = first.id
                                    }
                                    sheetToast = "已删除话题"
                                    onNotify("已删除话题")
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            Button {
                                if let idx = threads.firstIndex(where: { $0.id == th.id }) {
                                    threads[idx].isPinned.toggle()
                                    let pinned = threads[idx].isPinned
                                    AIWorkbenchThreadsStore.save(threads)
                                    sheetToast = pinned ? "已置顶话题" : "已取消置顶"
                                }
                            } label: {
                                Label(th.isPinned ? "取消置顶" : "置顶", systemImage: th.isPinned ? "pin.slash" : "pin")
                            }
                            .tint(Color(Design.Palette.accent))
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("对话话题列表")
            .navigationBarTitleDisplayMode(.inline)
            .lxToast($sheetToast)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

/// System Prompt 透视镜：透明展示当前请求发给大模型的完整系统提示词与隐私护盾状态
struct SystemPromptInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let skillTitle: String
    let mergedPrompt: String
    let config: AIConfig
    @State private var toast: String?

    private var activeCardsCount: Int {
        config.contextCards.filter { $0.matches(scene: config.activeScenePersona) }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LXFlowLayout(spacing: 8, lineSpacing: 6) {
                        LXTag(text: "技能: \(skillTitle)", tint: Color(Design.Palette.accent), filled: true)
                        LXTag(text: "对象: \(config.activeScenePersona.shortTitle)")
                        LXTag(text: "命中知识卡: \(activeCardsCount) 张")
                        LXTag(text: config.privacyShieldEnabled ? "文字脱敏: 已开启（不含图片/音频）" : "文字脱敏: 未开", tint: config.privacyShieldEnabled ? Color(Design.Palette.success) : Color(Design.Palette.slate), filled: config.privacyShieldEnabled)
                        LXTag(text: "共 \(mergedPrompt.count) 字")
                    }

                    LXCard {
                        Text(mergedPrompt)
                            .font(.footnote.monospaced())
                            .foregroundStyle(Color(Design.Palette.ink))
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .lxReadableWidth()
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("System Prompt 透视镜")
            .navigationBarTitleDisplayMode(.inline)
            .lxToast($toast)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("复制") {
                        UIPasteboard.general.string = mergedPrompt
                        toast = "已复制完整 System Prompt"
                    }
                }
            }
        }
    }
}
