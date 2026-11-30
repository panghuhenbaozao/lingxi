import Foundation

/// 由 UI 所在执行器串行使用；取消与重试会让旧异步回调失效，不持有正文或请求凭证。
struct AIGenerationGate {
    private var currentID: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        currentID = id
        return id
    }

    mutating func invalidate() {
        currentID = nil
    }

    func accepts(_ id: UUID) -> Bool {
        currentID == id
    }
}
