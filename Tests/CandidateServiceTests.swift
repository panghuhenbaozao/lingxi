import XCTest

final class CandidateServiceTests: XCTestCase {
    func testComputeCacheAndStaleGenerationDiscard() async throws {
        let dbURL = try XCTUnwrap(TestDBHelper.findTestDBURL())
        let lexiconURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cand-svc-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: lexiconURL) }

        let engine = PinyinEngine(databaseURL: dbURL, userLexicon: UserLexicon(databaseURL: lexiconURL))
        let service = CandidateService(engine: engine)
        let settings = LingxiSettings()
        let req = CandidateRequest(raw: "nihao", scheme: .quanpin, isT9: false, settings: settings, limit: 12)

        Perf.resetForTesting()
        let gen1 = await service.nextGeneration()
        let first = await service.compute(req, generation: gen1)
        XCTAssertNotNil(first)
        XCTAssertFalse(first?.fromCache ?? true)
        XCTAssertTrue(first?.candidates.contains(where: { $0.word == "你好" }) ?? false)
        XCTAssertGreaterThanOrEqual(Perf.summary(for: "candidate.async")?.count ?? 0, 1)

        let hit = await service.compute(req, generation: gen1)
        XCTAssertTrue(hit?.fromCache ?? false)

        let cachedSync = await service.cachedResponse(for: req, generation: gen1)
        XCTAssertTrue(cachedSync?.fromCache ?? false)

        // Advancing generation invalidates older requests cleanly.
        let gen2 = await service.nextGeneration()
        XCTAssertGreaterThan(gen2, gen1)
        let stale = await service.compute(req, generation: gen1)
        XCTAssertNil(stale, "Stale generation requests must be discarded")

        await service.invalidateCache()
        let afterInvalidate = await service.cachedResponse(for: req, generation: gen2)
        XCTAssertNil(afterInvalidate, "invalidateCache must evict query cache")

        let recomputed = await service.compute(req, generation: gen2)
        XCTAssertFalse(recomputed?.fromCache ?? true)

        await service.clearCache()
        let afterClear = await service.cachedResponse(for: req, generation: gen2)
        XCTAssertNil(afterClear)
    }
}
