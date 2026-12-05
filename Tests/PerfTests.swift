import XCTest

final class PerfTests: XCTestCase {
    override func tearDown() {
        Perf.reset()
        super.tearDown()
    }

    func testComputesPercentilesAndCapsRingBuffer() {
        Perf.reset()
        for value in 1...120 {
            Perf.record(metric: "candidate.compute", durationMs: Double(value))
        }
        guard let summary = Perf.summary(for: "candidate.compute") else {
            return XCTFail("Expected summary for recorded metric")
        }
        // Only the latest 100 samples (21...120) should remain
        XCTAssertEqual(summary.count, Perf.maxSamplesPerMetric)
        XCTAssertEqual(summary.p50Ms, 70, accuracy: 0.01)
        XCTAssertEqual(summary.p95Ms, 115, accuracy: 0.01)
        XCTAssertEqual(summary.maxMs, 120, accuracy: 0.01)
    }

    func testIgnoresInvalidDurationsAndRecordsBeginEnd() {
        Perf.reset()
        Perf.record(metric: "invalid", durationMs: -1)
        Perf.record(metric: "invalid", durationMs: .nan)
        Perf.record(metric: "invalid", durationMs: .infinity)
        XCTAssertNil(Perf.summary(for: "invalid"))

        let token = Perf.begin("keyboard.viewDidLoad")
        Perf.end(token)
        let summaries = Perf.allSummaries()
        XCTAssertEqual(summaries.map(\.metric), ["keyboard.viewDidLoad"])
        XCTAssertEqual(summaries.first?.count, 1)
        XCTAssertGreaterThanOrEqual(Perf.currentMemoryMB(), 0)
    }
}
