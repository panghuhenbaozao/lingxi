import SwiftUI

// MARK: - 人工评分行
//
// 与主视图分开放置，避免主视图文件超过单文件规模上限。
// 评分只来自用户本人，不让任何模型给自己或别的模型打分。

extension FlagshipQualityView {
    /// 每个盲评选项一行：五个维度各一个 1-5 的整数步进器，另有一个「清除」用于撤回该维度评分。
    func qualityRatingRow(_ result: QualityTargetResult, blindLabel: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(blindLabel).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.ink))
                if let average = ratings[blindLabel]?.average {
                    LXTag(text: "人工均值 \(average)", icon: "person.2")
                }
                Spacer()
                if result.error != nil {
                    Text("请求失败，可不评分").font(.caption).foregroundStyle(Color(Design.Palette.stone))
                }
            }

            ForEach(QualityDimension.allCases) { dimension in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dimension.displayTitle).font(.footnote.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.charcoal))
                        Text(dimension.hint).font(.caption2)
                            .foregroundStyle(Color(Design.Palette.muted)).lineLimit(1)
                    }
                    Spacer()
                    Text("\(ratings[blindLabel]?.value(for: dimension) ?? 0)")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .frame(minWidth: 18)
                    // 范围固定为 1-5：未评分显示 0，首次点「+」直接得到 1 分。
                    Stepper(value: Binding(
                        get: { ratings[blindLabel]?.value(for: dimension) ?? 0 },
                        set: { newValue in
                            var current = ratings[blindLabel] ?? QualityRating()
                            current.setValue(newValue == 0 ? nil : newValue, for: dimension)
                            ratings[blindLabel] = current
                        }
                    ), in: 0...5, step: 1) {
                        EmptyView()
                    }
                    .labelsHidden()
                    .disabled(ratingDisabled(for: blindLabel))
                    .accessibilityLabel("\(blindLabel) \(dimension.displayTitle) 评分")
                    .accessibilityValue("\(ratings[blindLabel]?.value(for: dimension) ?? 0)")

                    if ratings[blindLabel]?.value(for: dimension) != nil {
                        Button {
                            var current = ratings[blindLabel] ?? QualityRating()
                            current.setValue(nil, for: dimension)
                            ratings[blindLabel] = current
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color(Design.Palette.muted))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .disabled(ratingDisabled(for: blindLabel))
                        .accessibilityLabel("清除 \(blindLabel) \(dimension.displayTitle) 评分")
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Divider() }
    }
}
