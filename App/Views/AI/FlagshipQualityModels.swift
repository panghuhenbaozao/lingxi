import SwiftUI

// MARK: - 质量对照的数据模型
//
// 与主视图分开放置，避免主视图文件超过单文件规模上限。
// 放在 extension 内，外部仍可用 FlagshipQualityView.QualityRating 等完整名称引用。

extension FlagshipQualityView {

    /// 参与对比的目标：服务身份 + 已激活该服务的独立配置快照 + 实际使用的模型。
    struct QualityTarget: Identifiable, Equatable {
        let key: String, serviceName: String, profileName: String
        let provider: AIProvider, baseURL: String, model: String, config: AIConfig

        var id: String { key }
    }

    enum TargetRunStatus: Equatable { case waiting, running, done, failed }

    /// 一次请求的完整留档：身份 + 实际路由耗时 + 结构化结果（或未结构化原文 / 错误）。
    struct QualityTargetResult: Identifiable, Equatable {
        let targetKey: String, blindLabel: String, serviceName: String, profileName: String
        let provider: AIProvider, baseURL: String, model: String
        /// AIClient 在流式回调里报告的真实路由；缺失时回退到所选目标。
        let route: AIRouteReport?
        let ttftMs: Int?, totalMs: Int?
        let result: AssistantTaskResult?, unstructured: String?, error: String?, generationID: UUID

        var id: String { targetKey }
        var isUnstructured: Bool { result == nil && error == nil }
    }

    /// 人类逐维度 1-5 整数评分。没有任何模型自评分，也没有自动换算的质量总分。
    struct QualityRating: Equatable, Encodable {
        var fidelity: Int?, taskFit: Int?, preference: Int?, actionable: Int?, noFiller: Int?

        var isComplete: Bool { QualityDimension.allCases.allSatisfy { value(for: $0) != nil } }

        /// 仅作本页内阅读参考，明确标注为「人工评分均值」，不是模型质量结论。
        var average: Int? {
            let values = QualityDimension.allCases.compactMap { value(for: $0) }
            guard !values.isEmpty else { return nil }
            return Int(Double(values.reduce(0, +)) / Double(values.count))
        }

        func value(for dimension: QualityDimension) -> Int? {
            switch dimension {
            case .fidelity: return fidelity
            case .taskFit: return taskFit
            case .preference: return preference
            case .actionable: return actionable
            case .noFiller: return noFiller
            }
        }

        mutating func setValue(_ value: Int?, for dimension: QualityDimension) {
            let clamped = value.map { max(1, min(5, $0)) }
            switch dimension {
            case .fidelity: fidelity = clamped
            case .taskFit: taskFit = clamped
            case .preference: preference = clamped
            case .actionable: actionable = clamped
            case .noFiller: noFiller = clamped
            }
        }
    }

    /// 五个人工评分维度。顺序即界面顺序，同时用于导出列。
    enum QualityDimension: CaseIterable, Identifiable {
        case fidelity, taskFit, preference, actionable, noFiller

        var id: String { rawValue }
        var rawValue: String { displayTitle }

        var displayTitle: String {
            switch self {
            case .fidelity: return "贴合原文"
            case .taskFit: return "满足任务"
            case .preference: return "个人偏好"
            case .actionable: return "可执行"
            case .noFiller: return "无空话"
            }
        }

        var hint: String {
            switch self {
            case .fidelity: return "不改原意与数字"
            case .taskFit: return "达到这次目标"
            case .preference: return "读起来合口味"
            case .actionable: return "能照着推进"
            case .noFiller: return "几乎没有套话"
            }
        }
    }

    /// 本轮输入快照：任何变化都会作废上一次对比，绝不让旧结果冒充新结果。
    struct ComparisonInput: Equatable {
        let intent: AssistantIntent
        let text: String
        let goal: String
        let tone: AssistantTone
        let targets: [String]
    }
}
