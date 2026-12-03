import Compression
import Foundation

/// 键盘把统计和 AI 用量带回 App 的回执。
/// 只含计数、时长、时段、模型名和功能名；没有输入正文、Key 和剪贴板内容。
/// 旧的 `LXRECEIPT1:` 只证明收到了哪一批配置，继续由 `KeyboardConfigTransfer` 处理。
enum KeyboardDataReceipt {
    static let prefix = "LXRECEIPT2:"
    static let version = 1
    /// 回执生成后 10 分钟内有效
    static let lifetime: TimeInterval = 600
    static let maxTokenBytes = 512 * 1024
    static let maxDecodedBytes = 2 * 1024 * 1024
    /// 回调地址超过这个长度就不内联，改为本机剪贴板 + 系统粘贴按钮
    static let maxInlineURLBytes = 8 * 1024
    private static let compressionMagic = Data("LZFS".utf8)

    struct Payload: Codable, Equatable {
        var version: Int
        var createdAt: Date
        var expiresAt: Date
        var hasFullAccess: Bool
        var configurationReceipt: KeyboardConfigTransfer.Receipt?
        var typing: TypingStatsSnapshot?
        var usage: AIUsageSnapshot?
        var activeServiceID: String?
        var activeServiceName: String?
        var activeModel: String?
    }

    static func makePayload(
        now: Date = Date(),
        hasFullAccess: Bool,
        configurationReceipt: KeyboardConfigTransfer.Receipt?,
        typing: TypingStatsSnapshot?,
        usage: AIUsageSnapshot?,
        activeServiceID: String?,
        activeServiceName: String?,
        activeModel: String?
    ) -> Payload {
        Payload(version: version, createdAt: now, expiresAt: now.addingTimeInterval(lifetime),
                hasFullAccess: hasFullAccess, configurationReceipt: configurationReceipt,
                typing: typing, usage: usage, activeServiceID: activeServiceID,
                activeServiceName: activeServiceName.map { String($0.prefix(80)) },
                activeModel: activeModel.map { String($0.prefix(120)) })
    }

    /// 太大时先去掉 AI 用量明细（按天汇总保留），仍然太大就返回 nil。
    static func encode(_ payload: Payload) -> String? {
        if let token = encodeOnce(payload) { return token }
        guard payload.usage != nil else { return nil }
        var trimmed = payload
        trimmed.usage?.entries = []
        return encodeOnce(trimmed)
    }

    static func decode(_ text: String, now: Date = Date()) -> Payload? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix), trimmed.utf8.count <= maxTokenBytes else { return nil }
        var base64 = String(trimmed.dropFirst(prefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let wire = Data(base64Encoded: base64), wire.count <= maxDecodedBytes else { return nil }
        let json: Data
        if wire.count > compressionMagic.count, wire.prefix(compressionMagic.count) == compressionMagic {
            guard let expanded = decompress(Data(wire.dropFirst(compressionMagic.count))) else { return nil }
            json = expanded
        } else {
            json = wire
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: json),
              payload.version == version,
              payload.createdAt <= now.addingTimeInterval(5),
              payload.expiresAt >= now,
              payload.expiresAt >= payload.createdAt,
              payload.expiresAt.timeIntervalSince(payload.createdAt) <= lifetime + 5,
              (payload.typing?.days.count ?? 0) <= TypingStatsSnapshot.retainedDays + 31,
              (payload.usage?.entries.count ?? 0) <= AIUsageSnapshot.maximumEntries,
              (payload.usage?.daily.count ?? 0) <= AIUsageSnapshot.retainedDays * AIUsageSource.allCases.count
        else { return nil }
        return payload
    }

    static var importURL: URL { URL(string: "lingxi://keyboard-data")! }

    /// 小回执直接放进回调地址；大回执返回 nil，由调用方改用本机剪贴板。
    static func callbackURL(for token: String) -> URL? {
        var components = URLComponents()
        components.scheme = "lingxi"
        components.host = "keyboard-data"
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = components.url, url.absoluteString.utf8.count <= maxInlineURLBytes else { return nil }
        return url
    }

    static func token(from url: URL) -> String? {
        guard url.scheme == "lingxi", url.host == "keyboard-data" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "token" })?.value
    }

    private static func encodeOnce(_ payload: Payload) -> String? {
        guard let json = try? JSONEncoder().encode(payload), json.count <= maxDecodedBytes else { return nil }
        var wire = json
        if let compressed = try? (json as NSData).compressed(using: .lzfse) as Data,
           compressed.count + compressionMagic.count < json.count {
            wire = compressionMagic + compressed
        }
        let encoded = wire.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let token = prefix + encoded
        return token.utf8.count <= maxTokenBytes ? token : nil
    }

    /// 解压时限制输出大小，畸形或恶意数据不会撑爆内存。
    private static func decompress(_ source: Data) -> Data? {
        guard !source.isEmpty else { return nil }
        var output = Data(count: maxDecodedBytes + 1)
        let count = output.withUnsafeMutableBytes { destination -> Int in
            source.withUnsafeBytes { input -> Int in
                guard let target = destination.bindMemory(to: UInt8.self).baseAddress,
                      let origin = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(target, maxDecodedBytes + 1, origin, source.count,
                                                 nil, COMPRESSION_LZFSE)
            }
        }
        guard count > 0, count <= maxDecodedBytes else { return nil }
        return Data(output.prefix(count))
    }
}

/// App 最近一次成功收到键盘数据的时间，用于统计页显示「键盘数据更新于…」。
struct KeyboardDataImportState: Codable, Equatable {
    static let fileName = "keyboard_data_import.json"

    /// 键盘生成这份数据的时间
    var keyboardDataAt: Date?
    /// App 导入的时间
    var importedAt: Date?

    static func load() -> KeyboardDataImportState {
        AppGroup.readJSON(KeyboardDataImportState.self, from: fileName) ?? KeyboardDataImportState()
    }

    @discardableResult
    static func record(keyboardDataAt: Date, importedAt: Date = Date()) -> Bool {
        var state = load()
        // 先导入较新的回执、再导入较旧的回执时，不把新鲜度往回拨
        if let existing = state.keyboardDataAt, existing > keyboardDataAt { return true }
        state.keyboardDataAt = keyboardDataAt
        state.importedAt = importedAt
        return AppGroup.writeJSON(state, to: fileName)
    }
}
