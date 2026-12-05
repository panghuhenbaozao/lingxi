import SwiftUI
import UIKit

// MARK: - L2 工具子页 2：表情与颜文字库

struct EmojiKaomojiCatalogSubView: View {
    @EnvironmentObject private var appState: AppState
    @State private var emojiQuery = ""
    @State private var emojiCategoryFilter = 0
    @State private var copiedSymbolToast: String?
    @State private var recentSymbols: [String] = []

    var body: some View {
        let allHits = EmojiCatalog.search(emojiQuery, limit: 120)
        let emojis = allHits.filter { !$0.isSymbol }
        let kaomojis = allHits.filter { $0.isSymbol && $0.symbol.count > 1 }
        let symbols = allHits.filter { $0.isSymbol && $0.symbol.count == 1 }
        let showEmoji = emojiCategoryFilter == 0 || emojiCategoryFilter == 1
        let showKaomoji = emojiCategoryFilter == 0 || emojiCategoryFilter == 2
        let showSymbols = emojiCategoryFilter == 0 || emojiCategoryFilter == 3
        let nothing = (showEmoji ? emojis.count : 0) + (showKaomoji ? kaomojis.count : 0) + (showSymbols ? symbols.count : 0) == 0

        return List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        categoryChip("全部", tag: 0)
                        categoryChip("Emoji", tag: 1)
                        categoryChip("颜文字", tag: 2)
                        categoryChip("符号", tag: 3)
                    }
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            }

            if emojiQuery.isEmpty && !recentSymbols.isEmpty {
                Section("最近常用") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recentSymbols.prefix(16), id: \.self) { sym in
                                Button {
                                    copy(sym, record: false)
                                } label: {
                                    Text(sym)
                                        .font(.system(size: 24))
                                        .frame(width: 44, height: 44)
                                        .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("复制 \(sym)")
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if nothing {
                Section {
                    LXEmptyState(
                        icon: "face.dashed",
                        title: "没有找到",
                        message: "换个关键词试试，比如「开心」「掀桌」「箭头」。"
                    )
                }
            }

            if showEmoji && !emojis.isEmpty {
                Section("Emoji · \(emojis.count)") {
                    let rowCount = (emojis.count + 5) / 6
                    VStack(spacing: 8) {
                        ForEach(0..<rowCount, id: \.self) { row in
                            HStack(spacing: 8) {
                                ForEach(0..<6, id: \.self) { col in
                                    let idx = row * 6 + col
                                    if idx < emojis.count {
                                        let entry = emojis[idx]
                                        Button {
                                            copy(entry.symbol)
                                        } label: {
                                            Text(entry.symbol)
                                                .font(.system(size: 26))
                                                .frame(maxWidth: .infinity, minHeight: 46)
                                                .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("复制 \(entry.name)")
                                    } else {
                                        Color.clear.frame(maxWidth: .infinity, minHeight: 46)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }

            if showKaomoji && !kaomojis.isEmpty {
                Section("颜文字 · \(kaomojis.count)") {
                    ForEach(kaomojis, id: \.symbol) { entry in
                        symbolRow(entry.symbol, name: entry.name, large: false)
                    }
                }
            }

            if showSymbols && !symbols.isEmpty {
                Section("符号 · \(symbols.count)") {
                    let symRowCount = (symbols.count + 5) / 6
                    VStack(spacing: 8) {
                        ForEach(0..<symRowCount, id: \.self) { row in
                            HStack(spacing: 8) {
                                ForEach(0..<6, id: \.self) { col in
                                    let idx = row * 6 + col
                                    if idx < symbols.count {
                                        let entry = symbols[idx]
                                        Button {
                                            copy(entry.symbol)
                                        } label: {
                                            Text(entry.symbol)
                                                .font(.system(size: 20, weight: .medium))
                                                .foregroundStyle(Color(Design.Palette.ink))
                                                .frame(maxWidth: .infinity, minHeight: 46)
                                                .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("复制 \(entry.name)")
                                    } else {
                                        Color.clear.frame(maxWidth: .infinity, minHeight: 46)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $emojiQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索：开心、掀桌、箭头…")
        .autocorrectionDisabled()
        .navigationTitle("表情与颜文字")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($copiedSymbolToast)
        .onAppear { recentSymbols = RecentEmojiStore.load() }
    }

    private func categoryChip(_ title: String, tag: Int) -> some View {
        let active = emojiCategoryFilter == tag
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { emojiCategoryFilter = tag }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(height: 32)
                .foregroundStyle(active ? Color.white : Color(Design.Palette.ink))
                .background(active ? Color(Design.Palette.accent) : Color(Design.Palette.surface), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func symbolRow(_ symbol: String, name: String, large: Bool) -> some View {
        Button {
            copy(symbol)
        } label: {
            HStack(spacing: 12) {
                Text(symbol)
                    .font(.system(size: large ? 22 : 16))
                    .foregroundStyle(Color(Design.Palette.ink))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Text(name)
                    .font(.caption)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .lineLimit(1)
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(Color(Design.Palette.accent))
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("复制 \(name)")
    }

    private func copy(_ symbol: String, record: Bool = true) {
        UIPasteboard.general.string = symbol
        if record {
            RecentEmojiStore.record(symbol)
        }
        appState.addClipboardEntry(symbol)
        recentSymbols = RecentEmojiStore.load()
        copiedSymbolToast = "已复制「\(symbol)」"
    }
}
