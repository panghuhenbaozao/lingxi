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
}
