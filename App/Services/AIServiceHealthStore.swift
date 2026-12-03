import CryptoKit
import Foundation

/// 每个 AI 服务、每个 Key 最近一次测试的结果。
/// 只存在 App 自己的 UserDefaults：不写进 AI 配置文件，免得每次测试都让配置交接显示「待传递」；不保存 Key 和请求内容。
struct AIServiceHealthRecord: Codable, Equatable {
    var checkedAt: Date
    var ok: Bool
    var latencyMs: Int
    var message: String
    var connectionID: String = ""
}

enum AIServiceHealthStore {
    private static let defaultsKey = "lingxi.ai.serviceHealth.v1"

    static func load() -> [String: AIServiceHealthRecord] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: AIServiceHealthRecord].self, from: data) else { return [:] }
        return decoded
    }

    /// 同时记在服务和这个 Key 名下：服务行显示最近一次结果，编辑页按 Key 显示
    static func record(_ result: AIServiceHealthRecord, serviceID: String, key: String) {
        var all = load()
        all[serviceID] = result
        all[entryKey(serviceID: serviceID, key: key)] = result
        save(all)
    }

    static func lookup(serviceID: String, key: String) -> AIServiceHealthRecord? {
        load()[entryKey(serviceID: serviceID, key: key)]
    }

    /// 从已缓存在内存的健康表中查询，避免在 SwiftUI body 内反复解码 UserDefaults。
    static func lookup(in records: [String: AIServiceHealthRecord], serviceID: String, key: String) -> AIServiceHealthRecord? {
        records[entryKey(serviceID: serviceID, key: key)]
    }

    static func connectionID(for service: AIProviderProfile) -> String {
        let headers = service.customHeaders.keys.sorted().map { $0 + ":" + (service.customHeaders[$0] ?? "") }.joined(separator: "\n")
        let cleanURL = service.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = service.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKeys = service.apiKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
        let value = [service.provider.rawValue, cleanURL, cleanModel, cleanKeys, headers].joined(separator: "|")
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func remove(serviceID: String) {
        save(load().filter { $0.key != serviceID && !$0.key.hasPrefix(serviceID + "#") })
    }

    /// 只存 Key 哈希的前 8 位十六进制，用来区分同一服务的不同 Key
    private static func entryKey(serviceID: String, key: String) -> String {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        let prefix = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(serviceID)#\(prefix)"
    }

    private static func save(_ all: [String: AIServiceHealthRecord]) {
        guard let data = try? JSONEncoder().encode(all) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
