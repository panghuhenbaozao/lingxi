import XCTest

final class CandidateServiceTests: XCTestCase {
    func testSelectionReconcilesTappedCandidateAfterListReorders() {
        let tapped = PinyinCandidate(word: "目的词", py: "mudi", lp: 5, consumed: 4, isExact: true, source: .dictionary)
        let updated = [
            PinyinCandidate(word: "新首选", py: "xinyin", lp: 20, consumed: 4, isExact: true, source: .dictionary),
            PinyinCandidate(word: "目的词", py: "mudi", lp: 1, consumed: 4, isExact: false, source: .dictionary)
        ]

        let resolved = CandidateSelection.resolve(tapped, in: updated)

        XCTAssertEqual(resolved?.word, "目的词")
        XCTAssertEqual(resolved?.lp, 1)
    }

    func testSelectionDoesNotSubstituteDifferentCandidateAtSameIndex() {
        let tapped = PinyinCandidate(word: "已消失", py: "yixiaoshi", lp: 5, consumed: 4, isExact: true, source: .dictionary)
        let updated = [
            PinyinCandidate(word: "替代项", py: "tidaixiang", lp: 20, consumed: 4, isExact: true, source: .dictionary)
        ]

        XCTAssertNil(CandidateSelection.resolve(tapped, in: updated))
    }

    func testSelectionDoesNotSubstituteWhenConsumptionChanges() {
        let tapped = PinyinCandidate(word: "同词", py: "tongci", lp: 5, consumed: 4, isExact: true, source: .dictionary)
        let updated = [
            PinyinCandidate(word: "同词", py: "tongci", lp: 5, consumed: 2, isExact: true, source: .dictionary)
        ]

        XCTAssertNil(CandidateSelection.resolve(tapped, in: updated))
    }

    func testGlidePrioritySurvivesAsyncCandidateMergeOrder() {
        let candidates = [
            PinyinCandidate(word: "普通首选", py: "", lp: 10, consumed: 8, isExact: true, source: .dictionary),
            PinyinCandidate(word: "滑行首选", py: "", lp: 1, consumed: 8, isExact: true, source: .dictionary),
            PinyinCandidate(word: "其余候选", py: "", lp: 0, consumed: 8, isExact: false, source: .dictionary)
        ]
        let glidePriority = [
            PinyinCandidate(word: "滑行首选", py: "", lp: 20, consumed: 8, isExact: true, source: .dictionary),
            PinyinCandidate(word: "滑行补充字", py: "", lp: 19, consumed: 8, isExact: true, source: .dictionary)
        ]

        let ordered = CandidateOrdering.prioritize(candidates, with: glidePriority)

        XCTAssertEqual(ordered.map(\.word), ["滑行首选", "滑行补充字", "普通首选", "其余候选"])
        XCTAssertEqual(ordered.first?.lp, 20)
    }

    func testCacheKeyIncludesGeographicCandidateRevision() {
        var firstLocation = GeoLocationContext()
        firstLocation.pois = [GeoPOIEntry(
            word: "漕河泾",
            pinyin: "cao'he'jing",
            abbr: "chj",
            t9Abbr: "245",
            category: "地标",
            boostScore: 120
        )]
        var updatedLocation = firstLocation
        updatedLocation.pois[0].boostScore = 135
        let settings = LingxiSettings()
        let before = CandidateRequest(
            raw: "caoh",
            scheme: .quanpin,
            isT9: false,
            settings: settings,
            geoContext: firstLocation
        )
        let after = CandidateRequest(
            raw: "caoh",
            scheme: .quanpin,
            isT9: false,
            settings: settings,
            geoContext: updatedLocation
        )

        XCTAssertNotEqual(before.cacheKey, after.cacheKey)
    }

    func testCacheKeyIncludesCandidateOutputSettings() {
        var settings = LingxiSettings()
        settings.inputScheme = .quanpin
        settings.smartEnglishCandidate = true
        settings.geoLocationBoostEnabled = true

        let baseline = CandidateRequest(raw: "github", scheme: .quanpin, isT9: false, settings: settings)

        settings.smartEnglishCandidate = false
        let withoutSmartEnglish = CandidateRequest(raw: "github", scheme: .quanpin, isT9: false, settings: settings)
        XCTAssertNotEqual(baseline.cacheKey, withoutSmartEnglish.cacheKey)

        settings.smartEnglishCandidate = true
        settings.geoLocationBoostEnabled = false
        let withoutGeoBoost = CandidateRequest(raw: "github", scheme: .quanpin, isT9: false, settings: settings)
        XCTAssertNotEqual(baseline.cacheKey, withoutGeoBoost.cacheKey)
    }

    func testCacheKeyIncludesEveryFuzzyPinyinOption() {
        let toggles: [(String, (inout FuzzyPinyinOptions) -> Void)] = [
            ("zhZ", { options in options.zhZ = true }),
            ("chC", { options in options.chC = true }),
            ("shS", { options in options.shS = true }),
            ("nl", { options in options.nl = true }),
            ("rl", { options in options.rl = true }),
            ("fh", { options in options.fh = true }),
            ("huangWang", { options in options.huangWang = true }),
            ("anAng", { options in options.anAng = true }),
            ("enEng", { options in options.enEng = true }),
            ("inIng", { options in options.inIng = true }),
            ("ianIang", { options in options.ianIang = true }),
            ("uanUang", { options in options.uanUang = true }),
            ("unOng", { options in options.unOng = true }),
            ("anAi", { options in options.anAi = true }),
            ("unIong", { options in options.unIong = true }),
            ("engOng", { options in options.engOng = true })
        ]
        let baseline = CandidateRequest(raw: "zhongguo", scheme: .quanpin, isT9: false, settings: LingxiSettings())

        for (name, enable) in toggles {
            var settings = LingxiSettings()
            enable(&settings.fuzzy)
            let changed = CandidateRequest(raw: "zhongguo", scheme: .quanpin, isT9: false, settings: settings)
            XCTAssertNotEqual(baseline.cacheKey, changed.cacheKey, "Changing fuzzy option \(name) must produce a distinct cache key")
        }
    }

    func testCancelledPinyinQueryReturnsNoPartialCandidates() throws {
        let dbURL = try XCTUnwrap(TestDBHelper.findTestDBURL())
        let lexiconURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cancelled-pinyin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: lexiconURL) }
        let engine = PinyinEngine(databaseURL: dbURL, userLexicon: UserLexicon(databaseURL: lexiconURL))
        var cancellationChecks = 0

        let result = engine.query(
            raw: "nihaoshijiewomen",
            settings: LingxiSettings(),
            cancellationCheck: {
                cancellationChecks += 1
                return cancellationChecks > 2
            }
        )

        XCTAssertGreaterThan(cancellationChecks, 2)
        XCTAssertTrue(result.tokens.isEmpty)
        XCTAssertTrue(result.candidates.isEmpty)
    }

    func testCancelledT9QueryReturnsNoPartialCandidates() throws {
        let dbURL = try XCTUnwrap(TestDBHelper.findTestDBURL())
        let lexiconURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cancelled-t9-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: lexiconURL) }
        let engine = PinyinEngine(databaseURL: dbURL, userLexicon: UserLexicon(databaseURL: lexiconURL))
        var cancellationChecks = 0

        let result = engine.queryT9(
            digits: "946424684366",
            lockedSyllables: [],
            settings: LingxiSettings(),
            cancellationCheck: {
                cancellationChecks += 1
                return cancellationChecks > 2
            }
        )

        XCTAssertGreaterThan(cancellationChecks, 2)
        XCTAssertTrue(result.tokens.isEmpty)
        XCTAssertTrue(result.candidates.isEmpty)
    }

    func testComputeCacheAndStaleGenerationDiscard() async throws {
        let dbURL = try XCTUnwrap(TestDBHelper.findTestDBURL())
        let lexiconURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cand-svc-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: lexiconURL) }

        let engine = PinyinEngine(databaseURL: dbURL, userLexicon: UserLexicon(databaseURL: lexiconURL))
        let service = CandidateService(engine: engine)
        let settings = LingxiSettings()
        let req = CandidateRequest(raw: "nihao", scheme: .quanpin, isT9: false, settings: settings, limit: 12)

        Perf.reset()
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

final class CandidateGeoSnapshotTests: PrivacyIsolatedTestCase {
    func testAsyncCandidateQueryUsesLocationCapturedByRequest() async throws {
        var capturedLocation = GeoLocationContext()
        capturedLocation.pois = [GeoPOIEntry(
            word: "甲地标",
            pinyin: "cao'he'jing",
            abbr: "chj",
            t9Abbr: "245",
            category: "地标",
            boostScore: 120
        )]
        XCTAssertTrue(capturedLocation.save())

        var settings = LingxiSettings()
        settings.geoLocationBoostEnabled = true
        let request = CandidateRequest(
            raw: "caohejing",
            scheme: .quanpin,
            isT9: false,
            settings: settings
        )

        var updatedLocation = capturedLocation
        updatedLocation.pois = [GeoPOIEntry(
            word: "乙地标",
            pinyin: "cao'he'jing",
            abbr: "chj",
            t9Abbr: "245",
            category: "地标",
            boostScore: 140
        )]
        XCTAssertTrue(updatedLocation.save())

        let dbURL = try XCTUnwrap(TestDBHelper.findTestDBURL())
        let lexiconURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("geo-snapshot-lexicon-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: lexiconURL) }
        let engine = PinyinEngine(databaseURL: dbURL, userLexicon: UserLexicon(databaseURL: lexiconURL))
        let response = await CandidateService(engine: engine).compute(request)

        XCTAssertTrue(response?.candidates.contains { $0.word == "甲地标" } == true)
        XCTAssertFalse(response?.candidates.contains { $0.word == "乙地标" } == true)
    }
}
