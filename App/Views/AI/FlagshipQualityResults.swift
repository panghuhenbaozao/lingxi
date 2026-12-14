import SwiftUI

// MARK: - 对比结果与盲评展示
//
// 与主视图分开放置，避免主视图文件超过单文件规模上限。
// 服务与模型身份在评分完成前隐藏；未结构化输出单独标注，不冒充已完成的分析。

extension FlagshipQualityView {
    func resultsSection(_ stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("对比结果").font(.headline).foregroundStyle(Color(Design.Palette.ink))
                    LXTag(text: "\(results.count) 个目标", icon: "square.2.split.3x2")
                    Spacer(minLength: 8)
                    if !stale, allRated, !revealed {
                        Button { reveal() } label: {
                            Label("显示服务与模型身份", systemImage: "eye")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(Design.Palette.accent))
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("在评分完成后显示目标身份")
                    }
                }
                Text(stale
                    ? "任务、输入、目标或语气已变化，以下结果仅作留档并被禁用，不会被当作新一轮对比使用。"
                    : (!revealed ? "盲评进行中：下方只显示「选项」，服务与模型身份在你逐项评分完成后才显示。本页不做模型自评分。"
                                : "身份已显示，仅供你回忆本次对比时核对。"))
                .font(.caption)
                .foregroundStyle(Color(Design.Palette.stone))
                .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(results.enumerated()), id: \.offset) { index, result in
                resultCard(result, blindLabel: blindLabel(for: index), stale: stale)
            }
            if !stale { ratingCard }
        }
    }

    func resultCard(_ result: QualityTargetResult, blindLabel: String, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    LXIconTile(icon: "square.2.split.1x2", tint: Color(Design.Palette.accent), size: 26)
                    Text(blindLabel).font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(Design.Palette.ink))
                    if result.error != nil {
                        LXTag(text: "失败", icon: "exclamationmark.triangle", tint: Color(Design.Palette.error), filled: true)
                    } else if result.isUnstructured {
                        LXTag(text: "未结构化", icon: "exclamationmark.triangle", tint: Color(Design.Palette.warning), filled: true)
                    } else {
                        LXTag(text: "结构化", icon: "checkmark.circle", tint: Color(Design.Palette.success), filled: true)
                    }
                    Spacer(minLength: 8)
                    if !stale, revealed {
                        Text(result.route?.serviceName ?? result.serviceName).font(.caption.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Text((!stale && revealed) ? "由 \(result.route?.serviceName ?? result.serviceName) · \(result.route?.model ?? result.model) 生成" : "实际路由与身份在评分完成后显示")
                        .font(.caption2).foregroundStyle(Color(Design.Palette.muted)).lineLimit(1)
                    Spacer(minLength: 6)
                    if let ttft = result.ttftMs {
                        LXTag(text: "首字 \(ttft)ms")
                        LXTag(text: "总 \(result.totalMs ?? 0)ms")
                    } else {
                        LXTag(text: "无首字记录")
                    }
                }
            }
            LXCard {
                if let error = result.error {
                    errorTile(error)
                } else if result.result != nil {
                    resultBody(result.result)
                } else if let raw = result.unstructured {
                    resultBody(nil, unstructured: raw)
                } else {
                    Text("这次请求没有返回可展示的内容。")
                        .font(.footnote).foregroundStyle(Color(Design.Palette.stone))
                }
            }
        }
        .opacity(stale ? 0.55 : 1)
        .disabled(stale)
    }

    /// 结构化结果与未结构化原文共用一个渲染入口：`result` 为空时展示原始输出，绝不冒充结构化。
    func resultBody(_ result: AssistantTaskResult?, unstructured raw: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let raw {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        LXIconTile(icon: "text.document.plaintext", tint: Color(Design.Palette.warning), size: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("该目标没有按约定格式返回结构化结果")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(Design.Palette.ink))
                            Text("以下为未经解析的原始输出，仅供参考，未被当作结构化分析，也不会自动保存。")
                                .font(.footnote).foregroundStyle(Color(Design.Palette.stone))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(raw)
                        .font(.footnote)
                        .foregroundStyle(Color(Design.Palette.charcoal))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(12)
                        .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input))
                    Button { copyText(raw) } label: {
                        Text("复制原文").font(.footnote.weight(.semibold)).frame(minHeight: 44)
                    }
                    .buttonStyle(LXCapsuleButtonStyle())
                }
            } else if let result {
                Text(result.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "任务结果" : result.title)
                    .font(.headline).foregroundStyle(Color(Design.Palette.ink))
                labeledSection("结论", items: [result.conclusion], icon: "checkmark.circle", tint: Color(Design.Palette.success))
                labeledSection("证据", items: result.evidence, icon: "list.bullet", tint: Color(Design.Palette.slate))
                labeledSection("假设", items: result.assumptions, icon: "questionmark.circle", tint: Color(Design.Palette.warning))
                labeledSection("草稿", items: result.drafts, icon: "doc.plaintext", tint: Color(Design.Palette.accent), withCopy: copyText)
                labeledSection("动作建议", items: result.actions, icon: "checklist", tint: Color(Design.Palette.slate))
            }
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(Design.Palette.muted))
                Text(raw == nil
                    ? "结果仅提供结论与建议，不会代你执行任务，也不会自动保存或写入其它 App。"
                    : "以上内容未经结构化解析，仅作原始输出留档，不代表已完成分析。")
                .font(.caption).foregroundStyle(Color(Design.Palette.muted))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func errorTile(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LXIconTile(icon: "exclamationmark.triangle", tint: Color(Design.Palette.error), size: 26)
            Text(message).font(.footnote)
                .foregroundStyle(Color(Design.Palette.ink))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func labeledSection(
        _ title: String, items: [String], icon: String, tint: Color, withCopy: ((String) -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Color(Design.Palette.charcoal))
            }
            if items.isEmpty {
                Text("（无）").font(.caption).foregroundStyle(Color(Design.Palette.muted))
            } else {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text(item).font(.footnote)
                            .foregroundStyle(Color(Design.Palette.charcoal))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        if let copy = withCopy {
                            Button { copy(item) } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color(Design.Palette.stone))
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("复制这条草稿")
                        }
                    }
                    .padding(.vertical, 6)
                    .overlay(alignment: .bottom) {
                        if index < items.count - 1 { Divider().padding(.top, 6) }
                    }
                }
            }
        }
    }
}
