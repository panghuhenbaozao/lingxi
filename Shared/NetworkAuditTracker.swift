import Foundation

/// 会话级网络出网分类标识（仅内存计数，绝不落盘、绝不记录 URL 或负载正文）。
enum NetworkAuditCategory: String, CaseIterable, Identifiable {
    case ai
    case cloudSync
    case relay
    case modelDiscovery
    case balance
    case voiceLocal

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ai: return "AI 推理请求"
        case .cloudSync: return "云账号与同步"
        case .relay: return "跨设备剪贴板接力"
        case .modelDiscovery: return "模型列表拉取"
        case .balance: return "余额查询"
        case .voiceLocal: return "本机语音回环"
        }
    }

    var isExternal: Bool {
        self != .voiceLocal
    }
}

/// 当前进程会话期间的出网请求汇总快照（供「本机诊断」向用户自证无痕模式下 0 外网请求）。
struct NetworkAuditSnapshot: Equatable {
    let totalExternalCount: Int
    let countsByCategory: [NetworkAuditCategory: Int]

    func count(for category: NetworkAuditCategory) -> Int {
        countsByCategory[category] ?? 0
    }
}

/// 纯内存线程安全出网审计计数器。
enum NetworkAuditTracker {
    private static let lock = NSLock()
    private static var counts: [NetworkAuditCategory: Int] = [:]

    static func record(_ category: NetworkAuditCategory) {
        lock.lock()
        counts[category, default: 0] += 1
        lock.unlock()
    }

    static func snapshot() -> NetworkAuditSnapshot {
        lock.lock()
        let copy = counts
        lock.unlock()
        let externalTotal = copy.reduce(0) { partial, pair in
            pair.key.isExternal ? partial + pair.value : partial
        }
        return NetworkAuditSnapshot(totalExternalCount: externalTotal, countsByCategory: copy)
    }

    static func reset() {
        lock.lock()
        counts.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}
