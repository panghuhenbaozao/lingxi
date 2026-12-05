import XCTest

final class DebouncerTests: XCTestCase {
    func testCoalescesRapidScheduleCallsIntoSingleExecution() {
        let debouncer = Debouncer(delay: 0.05, queue: .main)
        let expectation = expectation(description: "debounced execution")
        var values: [Int] = []

        for index in 1...10 {
            debouncer.schedule {
                values.append(index)
                if values.count == 1 {
                    expectation.fulfill()
                }
            }
        }

        XCTAssertTrue(debouncer.hasPendingWork)
        wait(for: [expectation], timeout: 1.0)
        XCTAssertEqual(values, [10])
        XCTAssertFalse(debouncer.hasPendingWork)
    }

    func testFlushNowRunsImmediatelyAndCancelDropsPendingWork() {
        let debouncer = Debouncer(delay: 5.0, queue: .main)
        var counter = 0

        debouncer.schedule { counter += 1 }
        XCTAssertTrue(debouncer.hasPendingWork)
        debouncer.flushNow()
        XCTAssertEqual(counter, 1)
        XCTAssertFalse(debouncer.hasPendingWork)

        debouncer.schedule { counter += 1 }
        debouncer.cancel()
        XCTAssertFalse(debouncer.hasPendingWork)
        debouncer.flushNow()
        XCTAssertEqual(counter, 1)
    }

    @MainActor
    func testMainActorDebouncerCoalescesFlushesAndCancels() async throws {
        let debouncer = MainActorDebouncer(delay: 0.04)
        var values: [Int] = []

        for index in 1...5 {
            debouncer.schedule { values.append(index) }
        }
        XCTAssertTrue(debouncer.hasPendingWork)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(values, [5])
        XCTAssertFalse(debouncer.hasPendingWork)

        debouncer.schedule { values.append(99) }
        debouncer.flushNow()
        XCTAssertEqual(values, [5, 99])

        debouncer.schedule { values.append(100) }
        debouncer.cancel()
        XCTAssertFalse(debouncer.hasPendingWork)
        debouncer.flushNow()
        XCTAssertEqual(values, [5, 99])
    }
}
