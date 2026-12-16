import Foundation

/// 用户明确转交的任务启动数据；不把剪贴板或其他 App 内容静默带入 AI。
enum FlagshipLaunch {
    static let urlHost = "assistant"
    static let fileName = "lingxi_pending_assistant_launch.json"
    static let maxTextCharacters = 12_000

    struct Request: Codable, Equatable {
        let id: UUID
        let intentRaw: String
        let text: String
        let createdAt: Date

        init(id: UUID = UUID(), intentRaw: String, text: String, createdAt: Date = Date()) {
            self.id = id
            self.intentRaw = intentRaw
            self.text = text
            self.createdAt = createdAt
        }
    }

    static func makeRequest(intent: AssistantIntent, text: String) -> Request? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxTextCharacters else { return nil }
        return Request(intentRaw: intent.rawValue, text: trimmed)
    }

    static func makeURL(intent: AssistantIntent, text: String) -> URL? {
        guard let request = makeRequest(intent: intent, text: text), text.utf8.count <= 64 * 1024 else { return nil }
        var components = URLComponents()
        components.scheme = "lingxi"
        components.host = urlHost
        components.queryItems = [
            URLQueryItem(name: "intent", value: request.intentRaw),
            URLQueryItem(name: "text", value: request.text)
        ]
        return components.url
    }

    static func request(from url: URL) -> Request? {
        guard url.scheme == "lingxi", url.host == urlHost, url.absoluteString.utf8.count <= 64 * 1024 else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let raw = query?.first(where: { $0.name == "intent" })?.value ?? AssistantIntent.reply.rawValue
        guard let intent = AssistantIntent(rawValue: raw),
              let text = query?.first(where: { $0.name == "text" })?.value,
              makeRequest(intent: intent, text: text) != nil,
              !ClipboardClassifier.isSensitiveContent(text),
              !LingxiSettings.load(force: true).incognitoModeEnabled else { return nil }
        return makeRequest(intent: intent, text: text)
    }

    static func hasDirectText(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains(where: { $0.name == "text" }) == true
    }

    /// 交接文件仅用于用户主动跳转，不能作为后台剪贴板监听或自动学习入口。
    static func stage(_ request: Request) -> Bool {
        guard let intent = AssistantIntent(rawValue: request.intentRaw),
              makeRequest(intent: intent, text: request.text) != nil,
              !ClipboardClassifier.isSensitiveContent(request.text),
              !LingxiSettings.load(force: true).incognitoModeEnabled else { return false }
        return AppGroup.writeJSON(request, to: fileName, protected: true)
    }

    /// 一次性消费；无效或损坏内容仅在确认能删除时清理，不静默回退到剪贴板。
    static func consume() -> Request? {
        let url = AppGroup.fileURL(fileName)
        guard FileManager.default.fileExists(atPath: url.path),
              let request = AppGroup.readJSON(Request.self, from: fileName),
              let intent = AssistantIntent(rawValue: request.intentRaw),
              makeRequest(intent: intent, text: request.text) != nil,
              !LingxiSettings.load(force: true).incognitoModeEnabled else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        try? FileManager.default.removeItem(at: url)
        return request
    }
}

enum FlagshipLaunchPresentationPolicy {
    enum Blocker: Hashable, CaseIterable {
        case assistantSheet
        case assistantSheetTransition
        case rootModal
        case rootModalTransition
        case presentationTransition
        case importer
        case exporter
        case deletingService
        case destination
    }

    static func requestToPresent(
        pending: FlagshipLaunch.Request?,
        blockers: Set<Blocker>
    ) -> FlagshipLaunch.Request? {
        guard blockers.isEmpty else { return nil }
        return pending
    }

    static func shouldClearPending(pendingID: UUID?, presentedID: UUID) -> Bool {
        pendingID == presentedID
    }
}
