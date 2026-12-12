import Foundation
import XCTest

/// 同步游标安全回归测试。
///
/// 服务端存在本机读不懂的密文时（密钥轮换中途、密文被篡改、跨账号串号），
/// **绝不能推进游标**——否则这些服务端独有记录会被静默跳过、永久失联；
/// 同时必须把条数上报给调用方，让用户看到错误而不是「同步完成」。
final class SyncCursorSafetyTests: XCTestCase {

    /// 可配置拉取结果的同步服务桩。
    private final class StubSyncService: SyncService {
        var page: SyncPage
        var pulledNamespaces: [SyncNamespace] = []
        var sinceValues: [UInt64] = []

        init(page: SyncPage) {
            self.page = page
        }

        func pull(namespace: SyncNamespace, since: UInt64) async throws -> SyncPage {
            pulledNamespaces.append(namespace)
            sinceValues.append(since)
            return page
        }

        func push(_ changes: [SyncChange]) async throws -> [SyncConflict] {
            []
        }
    }

    /// 第一轮返回坏页、第二轮返回好页的服务桩。
    private final class TwoPageSyncService: SyncService {
        private let first: SyncPage
        private let second: SyncPage
        private var usedFirst = true

        init(first: SyncPage, second: SyncPage) {
            self.first = first
            self.second = second
        }

        func pull(namespace: SyncNamespace, since: UInt64) async throws -> SyncPage {
            if usedFirst {
                usedFirst = false
                return first
            }
            return second
        }

        func push(_ changes: [SyncChange]) async throws -> [SyncConflict] {
            []
        }
    }

    private func makeChange(namespace: SyncNamespace, key: String = "main", lamportTS: UInt64 = 5) -> SyncChange {
        SyncChange(
            namespace: namespace,
            key: key,
            ciphertext: Data("plain-test-payload".utf8),
            lamportTS: lamportTS,
            deviceID: "other-device",
            tombstone: false,
            schemaVersion: 1
        )
    }

    private func makeEngine(sync: SyncService, ledgerFile: String, settingsFile: String) -> SyncEngine {
        SyncEngine(
            sync: sync,
            source: SnapshotSyncSource(entries: [
                .init(namespace: .settings, fileName: settingsFile)
            ]),
            clock: LamportClock(),
            deviceID: "test-device",
            ledgerStore: SyncLedgerStore(fileName: ledgerFile)
        )
    }

    private func ledger(_ file: String) -> SyncLedger {
        SyncLedgerStore(fileName: file).load()
    }

    func testUndecryptablePageDoesNotAdvanceCursor() async throws {
        let ledgerFile = "lingxi_sync_ledger_undecryptable_test.json"
        let settingsFile = "sync-cursor-safety-settings-1.json"
        defer {
            try? FileManager.default.removeItem(at: AppGroup.fileURL(ledgerFile))
            try? FileManager.default.removeItem(at: AppGroup.fileURL(settingsFile))
        }

        // 服务端水位在 100，但本页有 3 条读不懂的记录。
        let stub = StubSyncService(page: SyncPage(
            changes: [makeChange(namespace: .settings, lamportTS: 90)],
            nextCursor: 100,
            hasMore: false,
            undecryptable: 3
        ))
        let engine = makeEngine(sync: stub, ledgerFile: ledgerFile, settingsFile: settingsFile)

        let report = try await engine.syncNow()

        XCTAssertEqual(report.undecryptable, 3, "无法解密的条数必须上报给调用方")
        XCTAssertEqual(ledger(ledgerFile).cursors["settings"], 0,
                       "存在读不懂的记录时游标必须停在原处，否则这些服务端独有数据会被永久跳过")
    }

    func testUndecryptablePageStopsPagination() async throws {
        let ledgerFile = "lingxi_sync_ledger_undecryptable_paging_test.json"
        let settingsFile = "sync-cursor-safety-settings-2.json"
        defer {
            try? FileManager.default.removeItem(at: AppGroup.fileURL(ledgerFile))
            try? FileManager.default.removeItem(at: AppGroup.fileURL(settingsFile))
        }

        let stub = StubSyncService(page: SyncPage(
            changes: [],
            nextCursor: 500,
            hasMore: true,
            undecryptable: 2
        ))
        let engine = makeEngine(sync: stub, ledgerFile: ledgerFile, settingsFile: settingsFile)

        _ = try await engine.syncNow()

        XCTAssertEqual(stub.pulledNamespaces.count, 1,
                       "解不开的记录必须终止分页，否则会一直拉到熔断上限")
        XCTAssertEqual(ledger(ledgerFile).cursors["settings"], 0)
    }

    func testDecryptablePageAdvancesCursorAndReportsZeroUndecryptable() async throws {
        let ledgerFile = "lingxi_sync_ledger_decryptable_test.json"
        let settingsFile = "sync-cursor-safety-settings-3.json"
        defer {
            try? FileManager.default.removeItem(at: AppGroup.fileURL(ledgerFile))
            try? FileManager.default.removeItem(at: AppGroup.fileURL(settingsFile))
        }

        let stub = StubSyncService(page: SyncPage(
            changes: [makeChange(namespace: .settings, lamportTS: 90)],
            nextCursor: 100,
            hasMore: false,
            undecryptable: 0
        ))
        let engine = makeEngine(sync: stub, ledgerFile: ledgerFile, settingsFile: settingsFile)

        let report = try await engine.syncNow()

        XCTAssertEqual(report.undecryptable, 0)
        XCTAssertEqual(ledger(ledgerFile).cursors["settings"], 100,
                       "全部可解密时游标应正常推进")
    }

    func testCursorStaysPutAndRetriesFromSamePointAfterUndecryptablePage() async throws {
        let ledgerFile = "lingxi_sync_ledger_undecryptable_retry_test.json"
        let settingsFile = "sync-cursor-safety-settings-4.json"
        defer {
            try? FileManager.default.removeItem(at: AppGroup.fileURL(ledgerFile))
            try? FileManager.default.removeItem(at: AppGroup.fileURL(settingsFile))
        }

        // 第一轮有读不懂的记录（游标不推进），第二轮全部可解密。
        let bad = SyncPage(changes: [], nextCursor: 100, hasMore: false, undecryptable: 4)
        let good = SyncPage(
            changes: [makeChange(namespace: .settings, lamportTS: 120)],
            nextCursor: 150,
            hasMore: false,
            undecryptable: 0
        )
        let stub = TwoPageSyncService(first: bad, second: good)
        let engine = makeEngine(sync: stub, ledgerFile: ledgerFile, settingsFile: settingsFile)

        let firstReport = try await engine.syncNow()
        XCTAssertEqual(firstReport.undecryptable, 4)
        XCTAssertEqual(ledger(ledgerFile).cursors["settings"], 0,
                       "第一轮失败后游标必须保持在 0，第二轮从 0 重新开始而不是跳过坏记录")

        // 第二轮从同一个起点重新拉取（而不是从 100 跳过）。
        let secondEngine = makeEngine(sync: StubSyncService(page: good),
                                      ledgerFile: ledgerFile, settingsFile: settingsFile)
        let secondReport = try await secondEngine.syncNow()
        XCTAssertEqual(secondReport.undecryptable, 0)
        XCTAssertEqual(ledger(ledgerFile).cursors["settings"], 150)
    }
}
