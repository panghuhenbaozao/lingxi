import Foundation

// MARK: - 同步引擎编排层（M3-pre）
///
/// 把 M2 地基（Lamport / LWW / E2EE）串成完整闭环：
/// 采集本地变更 → push →（服务端冲突并入）→ 按命名空间分页 pull → LWW 合并 → 应用回写本地文件。
///
/// 设计约束：
/// - 业务只依赖 SyncService 协议：Local Noop 下 syncNow() 是无害空转（离线默认态完整可用）；
///   M3 换云实现时引擎零改动；
/// - 本地账本（上次推/拉过的全部记录）持久化于 App Group，是 merge 的 local 侧真相；
/// - SnapshotSyncSource 以文件字节为同步单元（settings/theme 整文件一条记录），
///   字节级比对去重——内容没变不重复推送；
/// - 词库/短语条目级同步在 M3 落地时扩展新的 SyncDataSource 实现，引擎不变。

/// 本地同步状态：账本 + 每命名空间拉取游标
/// （public：出现在 public 协议 SyncDataSource 方法签名与 SyncLedgerStore 公开方法中）
public struct SyncLedger: Codable, Equatable {
    /// 全部已见记录（命名空间/键 → 完整记录；含墓碑）
    public var records: [String: SyncChange] = [:]
    /// 每命名空间的拉取游标（服务端 nextCursor）
    public var cursors: [String: UInt64] = [:]

    public init() {}
}

/// 账本持久化（文件名注入：生产 lingxi_sync_ledger.json，测试用独立文件避免污染）
public final class SyncLedgerStore {
    private let fileName: String

    public init(fileName: String = "lingxi_sync_ledger.json") {
        self.fileName = fileName
    }

    public func load() -> SyncLedger {
        AppGroup.readJSON(SyncLedger.self, from: fileName) ?? SyncLedger()
    }

    public func save(_ ledger: SyncLedger) {
        _ = AppGroup.writeJSON(ledger, to: fileName)
    }
}

// MARK: - 数据源抽象

/// 同步数据源：本地采集 + 远端应用的业务桥接点。
/// M3 可扩展条目级实现（词库/短语每条一个 key）。
public protocol SyncDataSource: AnyObject {
    /// 本数据源监视的命名空间（拉取阶段按此集合请求，避免账本为空时漏拉远端数据）
    var watchedNamespaces: [SyncNamespace] { get }
    /// 采集本地变更：文件字节与账本比对，变化处才生成新记录（并登记进账本）
    func collectChanges(deviceID: String, clock: LamportClock, ledger: inout SyncLedger) -> [SyncChange]
    /// 应用远端胜出记录：只处理本源监视的命名空间；返回应用条数
    @discardableResult
    func apply(_ changes: [SyncChange]) -> Int
}

/// 快照数据源：整文件字节作为一条同步记录（适合设置/主题等单文档数据）
public final class SnapshotSyncSource: SyncDataSource {

    public struct Entry {
        public let namespace: SyncNamespace
        public let fileName: String

        public init(namespace: SyncNamespace, fileName: String) {
            self.namespace = namespace
            self.fileName = fileName
        }
    }

    private let entries: [Entry]
    public let watchedNamespaces: [SyncNamespace]

    public init(entries: [Entry]) {
        self.entries = entries
        self.watchedNamespaces = entries.map { $0.namespace }
    }

    public func collectChanges(deviceID: String, clock: LamportClock, ledger: inout SyncLedger) -> [SyncChange] {
        var pending: [SyncChange] = []
        for entry in entries {
            let key = entry.namespace.rawValue + "/main"
            let url = AppGroup.fileURL(entry.fileName)
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { continue }

            if let existing = ledger.records[key], existing.ciphertext == data {
                continue // 内容与账本一致：无本地变更
            }

            let change = SyncChange(
                namespace: entry.namespace,
                key: "main",
                ciphertext: data,
                lamportTS: clock.tick(),
                deviceID: deviceID,
                tombstone: false
            )
            ledger.records[key] = change
            pending.append(change)
        }
        return pending
    }

    private static let rawCiphertextPrefixes: [Data] = [Data("LXE1".utf8), Data("LXE2".utf8)]

    public func apply(_ changes: [SyncChange]) -> Int {
        var applied = 0
        for change in changes {
            guard let entry = entries.first(where: { $0.namespace == change.namespace }) else { continue }
            let url = AppGroup.fileURL(entry.fileName)
            if change.tombstone {
                try? FileManager.default.removeItem(at: url)
            } else {
                // 绝对禁止将未解密的 LXE1/LXE2 密文覆写进本地 JSON 配置文件
                if Self.rawCiphertextPrefixes.contains(where: { change.ciphertext.starts(with: $0) }) {
                    continue
                }
                do {
                    try change.ciphertext.write(to: url, options: [.atomic])
                } catch {
                    continue // 写盘失败不计数（不误报已应用）
                }
            }
            applied += 1
        }
        return applied
    }

}

/// 打字统计合并同步数据源：远端拉取时按天逐字段取较大值合并（兼顾清除水位），避免整文件 LWW 覆盖抹掉其他设备的打字计数。
public final class TypingStatsSyncSource: SyncDataSource {
    public let watchedNamespaces: [SyncNamespace] = [.typingStats]

    public init() {}

    public func collectChanges(deviceID: String, clock: LamportClock, ledger: inout SyncLedger) -> [SyncChange] {
        let snapshot = TypingStatsStore.shared.snapshot()
        guard let data = try? JSONEncoder().encode(snapshot), !data.isEmpty else { return [] }
        let key = SyncNamespace.typingStats.rawValue + "/main"
        if snapshot.days.isEmpty && snapshot.clearedBefore == nil && ledger.records[key] == nil {
            return []
        }
        if let existing = ledger.records[key], existing.ciphertext == data {
            return []
        }
        let change = SyncChange(
            namespace: .typingStats,
            key: "main",
            ciphertext: data,
            lamportTS: clock.tick(),
            deviceID: deviceID,
            tombstone: false
        )
        ledger.records[key] = change
        return [change]
    }

    @discardableResult
    public func apply(_ changes: [SyncChange]) -> Int {
        var applied = 0
        for change in changes where change.namespace == .typingStats && change.key == "main" {
            if change.tombstone {
                _ = TypingStatsStore.shared.clearAll()
                applied += 1
            } else if let incoming = try? JSONDecoder().decode(TypingStatsSnapshot.self, from: change.ciphertext) {
                if TypingStatsStore.shared.merge(incoming) {
                    applied += 1
                }
            }
        }
        return applied
    }
}

/// AI 用量账本合并同步数据源（v2 账本）：按明细 ID 与日期+来源合并，不覆盖其他设备调用计数。
public final class AIUsageSyncSource: SyncDataSource {
    public let watchedNamespaces: [SyncNamespace] = [.aiUsage]

    public init() {}

    public func collectChanges(deviceID: String, clock: LamportClock, ledger: inout SyncLedger) -> [SyncChange] {
        let snapshot = AIUsageLedgerStore.snapshot()
        guard let data = try? JSONEncoder().encode(snapshot), !data.isEmpty else { return [] }
        let key = SyncNamespace.aiUsage.rawValue + "/main"
        if snapshot.entries.isEmpty && snapshot.daily.isEmpty && snapshot.clearedBefore == nil && ledger.records[key] == nil {
            return []
        }
        if let existing = ledger.records[key], existing.ciphertext == data {
            return []
        }
        let change = SyncChange(
            namespace: .aiUsage,
            key: "main",
            ciphertext: data,
            lamportTS: clock.tick(),
            deviceID: deviceID,
            tombstone: false
        )
        ledger.records[key] = change
        return [change]
    }

    @discardableResult
    public func apply(_ changes: [SyncChange]) -> Int {
        var applied = 0
        for change in changes where change.namespace == .aiUsage && change.key == "main" {
            if change.tombstone {
                _ = AIUsageLedgerStore.clear()
                applied += 1
            } else if let incoming = try? JSONDecoder().decode(AIUsageSnapshot.self, from: change.ciphertext) {
                if AIUsageLedgerStore.merge(incoming) {
                    applied += 1
                }
            }
        }
        return applied
    }
}

/// 个人自学习词库同步数据源：将 UserLexicon (user_dict.sqlite) 导出为确定性 TSV 快照参与 LWW 云同步，
/// 远端胜出时自动合并导入本地词库。
public final class UserLexiconSyncSource: SyncDataSource {
    public let watchedNamespaces: [SyncNamespace] = [.lexicon]

    public init() {}

    public func collectChanges(deviceID: String, clock: LamportClock, ledger: inout SyncLedger) -> [SyncChange] {
        let lexicon = UserLexicon()
        let tsv = lexicon.exportTSV()
        guard let data = tsv.data(using: .utf8), !data.isEmpty else { return [] }
        // 若仅包含表头注释而无实际词条且账本为空，跳过空推送
        let nonHeaderLines = tsv.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        let recordKey = SyncNamespace.lexicon.rawValue + "/main"
        if nonHeaderLines.isEmpty && ledger.records[recordKey] == nil {
            return []
        }
        if let existing = ledger.records[recordKey], existing.ciphertext == data {
            return []
        }
        let change = SyncChange(
            namespace: .lexicon,
            key: "main",
            ciphertext: data,
            lamportTS: clock.tick(),
            deviceID: deviceID,
            tombstone: false
        )
        ledger.records[recordKey] = change
        return [change]
    }

    @discardableResult
    public func apply(_ changes: [SyncChange]) -> Int {
        var applied = 0
        let lexicon = UserLexicon()
        for change in changes where change.namespace == .lexicon && change.key == "main" {
            if change.tombstone {
                lexicon.clearAll()
                applied += 1
            } else if let text = String(data: change.ciphertext, encoding: .utf8) {
                _ = lexicon.importTSV(text)
                applied += 1
            }
        }
        return applied
    }
}

/// 组合数据源：将设置、主题、自定义短语文件快照与个人 SQLite 词库统一纳入单次 LWW 同步事务。
public final class CompositeSyncSource: SyncDataSource {
    private let sources: [SyncDataSource]

    public var watchedNamespaces: [SyncNamespace] {
        var seen = Set<SyncNamespace>()
        var result: [SyncNamespace] = []
        for src in sources {
            for ns in src.watchedNamespaces where seen.insert(ns).inserted {
                result.append(ns)
            }
        }
        return result
    }

    public init(sources: [SyncDataSource]) {
        self.sources = sources
    }

    public func collectChanges(deviceID: String, clock: LamportClock, ledger: inout SyncLedger) -> [SyncChange] {
        var all: [SyncChange] = []
        for src in sources {
            all.append(contentsOf: src.collectChanges(deviceID: deviceID, clock: clock, ledger: &ledger))
        }
        return all
    }

    @discardableResult
    public func apply(_ changes: [SyncChange]) -> Int {
        var total = 0
        for src in sources {
            total += src.apply(changes)
        }
        return total
    }
}

// MARK: - 引擎

/// 一次同步的执行报告
public struct SyncRunReport: Equatable {
    public let pushed: Int
    public let pulled: Int
    public let applied: Int
    public let conflicts: Int
    /// 拉取过程中无法用当前密钥解密、被跳过的远端记录条数。
    /// > 0 表示服务端存在本机读不懂的密文（密钥轮换中途、密文被篡改、或跨账号串号），
    /// 对应的游标没有被推进，用户必须看到这条错误而不是「同步完成」。
    public let undecryptable: Int

    public init(pushed: Int, pulled: Int, applied: Int, conflicts: Int, undecryptable: Int = 0) {
        self.pushed = pushed
        self.pulled = pulled
        self.applied = applied
        self.conflicts = conflicts
        self.undecryptable = undecryptable
    }
}

/// 同步编排器：依赖全部来自 M1/M2 的协议与地基，M3 只替换 SyncService 实现。
public final class SyncEngine {

    private let sync: SyncService
    private let source: SyncDataSource
    private let clock: LamportClock
    private let deviceID: String
    private let ledgerStore: SyncLedgerStore

    public init(sync: SyncService,
                source: SyncDataSource,
                clock: LamportClock = .shared,
                deviceID: String = SyncInfra.deviceIdentity().deviceID,
                ledgerStore: SyncLedgerStore = SyncLedgerStore()) {
        self.sync = sync
        self.source = source
        self.clock = clock
        self.deviceID = deviceID
        self.ledgerStore = ledgerStore
    }

    /// 生产全量重要数据源：覆盖全部 7 类核心用户数据（设置、主题、自定义编码短语、快捷回复短语、常用表情权重、打字统计与个人 SQLite 词库）
    public static func makeFullSyncSource() -> SyncDataSource {
        CompositeSyncSource(sources: [
            SnapshotSyncSource(entries: [
                .init(namespace: .settings, fileName: "lingxi_settings.json"),
                .init(namespace: .theme, fileName: "lingxi_theme.json"),
                .init(namespace: .phrases, fileName: "lingxi_custom_words.json"),
                .init(namespace: .quickPhrases, fileName: "lingxi_phrases.json"),
                .init(namespace: .recentEmojis, fileName: "lingxi_recent_emojis.json"),
                .init(namespace: .aiPrompts, fileName: "lingxi_ai_prompts_sync.json"),
                .init(namespace: .keymap, fileName: "lingxi_custom_keymap.json"),
                .init(namespace: .styleDNA, fileName: "lingxi_style_dna.json"),
                .init(namespace: .writingLibrary, fileName: WritingLibrary.fileName),
                .init(namespace: .fillCards, fileName: "personal_fill_cards.json"),
                .init(namespace: .touchCalibration, fileName: TouchOffsetCalibrator.fileName)
            ]),
            TypingStatsSyncSource(),
            AIUsageSyncSource(),
            UserLexiconSyncSource()
        ])
    }

    /// 生产共享实例：Local Noop 同步服务（离线默认态）+ 全量重要数据源
    public static let shared = SyncEngine(
        sync: LingxiServices.sync,
        source: makeFullSyncSource()
    )

    /// 完整一轮同步。网络不可达时向上抛出（调用方静默处理，离线是默认态不是错误态）。
    @discardableResult
    public func syncNow() async throws -> SyncRunReport {
        var ledger = ledgerStore.load()

        // 1. 采集本地变更（字节级比对去重后逐条 tick）
        let localChanges = source.collectChanges(deviceID: deviceID, clock: clock, ledger: &ledger)

        // 2. 推送；服务端 LWW 胜出的冲突记录视为远端最新，并入本轮拉取结果
        var pulled: [SyncChange] = []
        var conflictCount = 0
        if !localChanges.isEmpty {
            let conflicts = try await sync.push(localChanges)
            conflictCount = conflicts.count
            pulled.append(contentsOf: conflicts.map { $0.serverRecord })
        }

        // 3. 按命名空间分页拉取（游标持久化，中断续传 + 停滞游标/最大页数熔断防死循环）：
        // 命名空间集合 = 数据源监视集合 ∪ 账本已见集合（全新设备账本为空也能拉到全部远端数据）
        var namespaces = Set(source.watchedNamespaces.map { $0.rawValue })
        namespaces.formUnion(ledger.records.keys.map { String($0.split(separator: "/")[0]) })
        let maxPagesPerNamespace = 500
        var undecryptableTotal = 0
        for entry in namespaces.sorted() {
            let ns = SyncNamespace(rawValue: entry)
            var cursor = ledger.cursors[entry] ?? 0
            var pagesFetched = 0
            while pagesFetched < maxPagesPerNamespace {
                let page = try await sync.pull(namespace: ns, since: cursor)
                pagesFetched += 1
                undecryptableTotal += page.undecryptable
                pulled.append(contentsOf: page.changes)
                if page.undecryptable > 0 {
                    // 存在无法用当前密钥解密的记录：不得推进游标并立即终止分页，
                    // 避免服务端独有密文在轮换中途或串号时被静默跳过、永久失联。
                    break
                }
                let advanced = page.nextCursor > cursor
                if advanced {
                    cursor = page.nextCursor
                }
                if !page.hasMore || !advanced { break }
            }
            ledger.cursors[entry] = cursor
        }

        // 4. LWW 合并：账本 vs 拉取结果（含冲突服务端记录）
        let outcome = LWWMergeEngine.merge(local: Array(ledger.records.values), remote: pulled)

        // 5. 远端胜出者回写本地文件（数据源按命名空间过滤），并推进本地时钟（ADR 0001：max(local, remote) + 1）
        for change in outcome.toApply {
            clock.observe(remote: change.lamportTS)
        }
        let applied = source.apply(outcome.toApply)

        // 6. 账本收敛为合并结果并持久化
        var newLedger = SyncLedger()
        newLedger.cursors = ledger.cursors
        for change in outcome.merged {
            newLedger.records[change.namespace.rawValue + "/" + change.key] = change
        }
        ledgerStore.save(newLedger)

        return SyncRunReport(
            pushed: localChanges.count,
            pulled: pulled.count,
            applied: applied,
            conflicts: conflictCount,
            undecryptable: undecryptableTotal
        )
    }
}
