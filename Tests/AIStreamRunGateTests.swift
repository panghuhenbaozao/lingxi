import XCTest

final class AIStreamRunGateTests: XCTestCase {
    func testInvalidatedRunCannotPublishAfterStop() {
        var gate = AIStreamRunGate()
        let runID = gate.begin()

        gate.invalidate()

        XCTAssertFalse(gate.accepts(runID))
        XCTAssertFalse(gate.finish(runID))
        XCTAssertEqual(AIStreamResultStatus.final(isCancelled: true, hasOutput: true), .stopped)
    }

    func testRestartRejectsLateUpdatesFromOlderGeneration() {
        var gate = AIStreamRunGate()
        let oldRunID = gate.begin()
        let newRunID = gate.begin()

        XCTAssertFalse(gate.accepts(oldRunID))
        XCTAssertFalse(gate.finish(oldRunID))
        XCTAssertTrue(gate.accepts(newRunID))
        XCTAssertTrue(gate.finish(newRunID))
        XCTAssertFalse(gate.accepts(newRunID))
        XCTAssertFalse(gate.finish(newRunID))
    }

    func testFailedAndEmptyRunsAreNotComplete() {
        XCTAssertEqual(AIStreamResultStatus.final(isCancelled: false, hasOutput: false), .failed)
        XCTAssertFalse(AIStreamResultStatus.failed.isComplete)
        XCTAssertFalse(AIStreamResultStatus.stopped.isComplete)
    }

    func testOnlySuccessfulNonEmptyRunIsComplete() {
        XCTAssertEqual(AIStreamResultStatus.final(isCancelled: false, hasOutput: true), .completed)
        XCTAssertTrue(AIStreamResultStatus.completed.isComplete)
    }

    func testStoppedAndFailedOutputsAreMarkedIncompleteAndNeverRecordHistory() {
        XCTAssertNil(AIStreamResultStatus.completed.incompleteNotice)
        XCTAssertNil(AIStreamResultStatus.streaming.incompleteNotice)
        XCTAssertTrue(AIStreamResultStatus.stopped.incompleteNotice?.contains("不完整") == true)
        XCTAssertTrue(AIStreamResultStatus.failed.incompleteNotice?.contains("不完整") == true)

        XCTAssertTrue(AIStreamResultStatus.completed.allowsHistoryRecord)
        XCTAssertFalse(AIStreamResultStatus.stopped.allowsHistoryRecord)
        XCTAssertFalse(AIStreamResultStatus.failed.allowsHistoryRecord)
        XCTAssertFalse(AIStreamResultStatus.streaming.allowsHistoryRecord)
    }
}
