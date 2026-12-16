import XCTest

final class AmbientVaultBriefCacheTests: XCTestCase {
    func testOnlyOneBackgroundLoadStartsAtATime() {
        var state = AmbientVaultBriefRefreshState()
        let generation = state.beginRefresh()

        XCTAssertNotNil(generation)
        XCTAssertNil(state.beginRefresh())
        XCTAssertTrue(state.finishRefresh(generation!))
        XCTAssertNotNil(state.beginRefresh())
    }

    func testInvalidatedLoadCannotPublishAndCanRestart() {
        var state = AmbientVaultBriefRefreshState()
        let oldGeneration = state.beginRefresh()!
        state.invalidate()

        XCTAssertFalse(state.finishRefresh(oldGeneration))
        let newGeneration = state.beginRefresh()
        XCTAssertNotNil(newGeneration)
        XCTAssertTrue(state.finishRefresh(newGeneration!))
    }

    func testFailedRefreshGenerationDoesNotPublishAfterAnotherInvalidation() {
        var state = AmbientVaultBriefRefreshState()
        let first = state.beginRefresh()!
        XCTAssertTrue(state.finishRefresh(first))
        state.invalidate()
        let second = state.beginRefresh()!
        XCTAssertFalse(state.finishRefresh(first))
        XCTAssertTrue(state.finishRefresh(second))
    }

    func testEmptyResultsAreCachedUntilExpiration() {
        var cache = AmbientVaultBriefCache<String>(ttl: 10)

        XCTAssertNil(cache.value(now: 100))
        cache.store([], now: 100)
        XCTAssertEqual(cache.value(now: 105), Optional<[String]>([]))
        XCTAssertNil(cache.value(now: 111))
    }

    func testExpiredValueRemainsAvailableWhileRefreshLoads() {
        var cache = AmbientVaultBriefCache<String>(ttl: 10)
        cache.store(["旧摘要"], now: 100)

        XCTAssertNil(cache.value(now: 111))
        XCTAssertEqual(cache.staleValue(), ["旧摘要"])
    }

    func testInvalidationRemovesExpiredSnapshotToo() {
        var cache = AmbientVaultBriefCache<String>(ttl: 10)
        cache.store(["旧摘要"], now: 100)
        cache.invalidate()

        XCTAssertNil(cache.value(now: 101))
        XCTAssertNil(cache.staleValue())
    }

    func testEmptySnapshotCanBeServedWhileRefreshLoads() {
        var cache = AmbientVaultBriefCache<String>(ttl: 10)
        cache.store([], now: 100)
        XCTAssertEqual(cache.staleValue(), Optional<[String]>([]))
    }

    func testInvalidationExpiresCachedValuesImmediately() {
        var cache = AmbientVaultBriefCache<String>(ttl: 10)
        cache.store(["笔记"], now: 100)

        XCTAssertEqual(cache.value(now: 105), Optional<[String]>(["笔记"]))
        cache.invalidate()
        XCTAssertNil(cache.value(now: 106))
    }
}
