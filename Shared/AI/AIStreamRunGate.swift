import Foundation

struct AIStreamRunGate {
    private(set) var currentRunID: UUID?

    mutating func begin() -> UUID {
        let runID = UUID()
        currentRunID = runID
        return runID
    }

    mutating func invalidate() {
        currentRunID = nil
    }

    func accepts(_ runID: UUID) -> Bool {
        currentRunID == runID
    }

    @discardableResult
    mutating func finish(_ runID: UUID) -> Bool {
        guard accepts(runID) else { return false }
        currentRunID = nil
        return true
    }
}

enum AIStreamResultStatus: Equatable {
    case streaming
    case completed
    case stopped
    case failed

    static func final(isCancelled: Bool, hasOutput: Bool) -> Self {
        if isCancelled { return .stopped }
        return hasOutput ? .completed : .failed
    }

    var isComplete: Bool {
        self == .completed
    }

    /// 停止/失败后的半截输出必须显式标注「未完成」，不得当作成品展示或写入历史。
    var incompleteNotice: String? {
        switch self {
        case .stopped: return "⚠️ 已停止生成：以下内容不完整，未写入历史。"
        case .failed: return "⚠️ 生成失败：以下内容不完整，未写入历史。"
        case .streaming, .completed: return nil
        }
    }

    /// 只有完整成功的输出才应写入最近历史与采纳学习。
    var allowsHistoryRecord: Bool {
        self == .completed
    }
}
