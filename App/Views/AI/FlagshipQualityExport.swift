import SwiftUI
import UniformTypeIdentifiers

// MARK: - 质量对照的导出载荷与文件包装
//
// 与 `FlagshipQualityView` 分开放置，避免主视图文件超过单文件规模上限。
// 导出内容只含输入原文、实际路由、模型输出与人工评分，绝不包含 API Key 或本地配置。

/// 导出载荷：只含输入原文、实际路由与人工评分，不含任何密钥或本地配置。
struct QualityExportPayload: Encodable {
    let format: String
    let generatedAt: Date
    let intent: String
    let goal: String
    let tone: String
    let inputText: String
    let targets: [QualityExportTarget]
}

struct QualityExportTarget: Encodable {
    let blindLabel: String
    let serviceName: String
    let profileName: String
    let provider: String
    let baseURL: String
    let model: String
    let ttftMs: Int?
    let totalMs: Int?
    let title: String
    let conclusion: String
    let drafts: [String]
    let actions: [String]
    let error: String?
    let unstructured: String?
    let rating: FlagshipQualityView.QualityRating?
}

/// 供 `fileExporter` 使用的最小文件包装，JSON 与 CSV 共用。
struct QualityExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText] }

    var data: Data
    var filename: String

    init(data: Data, filename: String) {
        self.data = data
        self.filename = filename
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        filename = configuration.file.preferredFilename ?? configuration.file.filename ?? "export"
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension FlagshipQualityView {
    /// 每个对比目标一行，输入原文与任务说明放在末尾，便于在表格软件里直接阅读。
    static func qualityCSVData(_ payload: QualityExportPayload) -> Data {
        let header = [
            "盲评标签", "服务", "档案", "协议", "接口地址", "模型",
            "首字(ms)", "总耗时(ms)", "结构化", "评分-贴合原文", "评分-满足任务", "评分-个人偏好",
            "评分-可执行", "评分-无空话", "错误", "标题", "结论", "草稿数", "动作数",
        ]
        var lines: [String] = [header.map(qualityCSVCell(_:)).joined(separator: ",")]
        for target in payload.targets {
            let row = [
                target.blindLabel, target.serviceName, target.profileName, target.provider,
                target.baseURL, target.model,
                target.ttftMs.map(String.init) ?? "", target.totalMs.map(String.init) ?? "",
                target.error == nil && target.unstructured == nil ? "是" : "否",
                qualityCSVCell(ratingCell(target.rating?.fidelity)),
                qualityCSVCell(ratingCell(target.rating?.taskFit)),
                qualityCSVCell(ratingCell(target.rating?.preference)),
                qualityCSVCell(ratingCell(target.rating?.actionable)),
                qualityCSVCell(ratingCell(target.rating?.noFiller)),
                target.error ?? "", target.title, target.conclusion,
                String(target.drafts.count), String(target.actions.count),
            ]
            lines.append(row.map(qualityCSVCell(_:)).joined(separator: ","))
        }
        lines.append("输入原文," + qualityCSVCell(payload.inputText))
        lines.append("任务," + qualityCSVCell("\(payload.intent) / \(payload.goal) / \(payload.tone)"))
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private static func qualityCSVCell(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private static func ratingCell(_ value: Int?) -> String { value.map(String.init) ?? "" }
}
