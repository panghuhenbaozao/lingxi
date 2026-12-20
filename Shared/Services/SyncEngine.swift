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

    public func apply(_ changes: [SyncChange]) -> Int {
        var applied = 0
        for change in changes {
            guard change.namespace.isKnownCloudNamespace,
                  change.key == "main",
                  let entry = entries.first(where: { $0.namespace == change.namespace }) else { continue }
            let url = AppGroup.fileURL(entry.fileName)
            if change.tombstone {
                // 墓碑只执行删除，绝不把其载荷写入本地文件。
                if FileManager.default.fileExists(atPath: url.path) {
                    do {
                        try FileManager.default.removeItem(at: url)
                    } catch {
                        Redactor.diagnose("清理同步快照文件失败：\(error.localizedDescription)")
                        continue
                    }
                }
            } else {
                // 绝对禁止将空载荷、未解密的 LXE1/LXE2 密文或不符合目标命名空间格式的数据覆写进本地 JSON 配置。
                guard SyncPayloadValidator.isValidSnapshotPayload(
                    namespace: change.namespace,
                    fileName: entry.fileName,
                    data: change.ciphertext
                ) else {
                    Redactor.diagnose("拒绝应用结构无效的同步快照记录（\(change.namespace.rawValue)）")
                    continue
                }
                do {
                    try change.ciphertext.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                } catch {
                    continue // 写盘失败不计数（不误报已应用）
                }
            }
            applied += 1
        }
        return applied
    }

}

/// 同步载荷本地应用前的格式校验：拒绝空载荷、原始 LXE1/LXE2 信封以及不符合目标命名空间格式的数据。
enum SyncPayloadValidator {
    private static let rawCiphertextPrefixes: [Data] = [
        SyncEnvelopeCipher.legacyMagicHeader,
        SyncEnvelopeCipher.v2MagicHeader
    ]

    /// 非墓碑明文载荷必须非空且不得是未解密的原始信封。
    static func isPlaintextApplicable(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        return !rawCiphertextPrefixes.contains { data.starts(with: $0) }
    }

    private struct KeymapSnapshot: Codable {
        let up: [String: String]
        let down: [String: String]
    }

    /// 生产快照文件按命名空间/文件名做结构校验；测试夹具的临时文件名保留非空、非信封的字节快照语义。
    static func isValidSnapshotPayload(namespace: SyncNamespace, fileName: String, data: Data) -> Bool {
        guard isPlaintextApplicable(data) else { return false }
        if namespace == .settings, fileName == "lingxi_settings.json" {
            return (try? JSONDecoder().decode(LingxiSettings.self, from: data)) != nil
        }
        if namespace == .theme, fileName == "lingxi_theme.json" {
            return (try? JSONDecoder().decode(ThemeCustomization.self, from: data)) != nil
        }
        if namespace == .phrases, fileName == "lingxi_custom_words.json" {
            return (try? JSONDecoder().decode([CustomWordEntry].self, from: data)) != nil
        }
        if namespace == .quickPhrases, fileName == "lingxi_phrases.json" {
            return (try? JSONDecoder().decode([QuickPhrase].self, from: data)) != nil
        }
        if namespace == .recentEmojis, fileName == "lingxi_recent_emojis.json" {
            return (try? JSONDecoder().decode([String].self, from: data)) != nil
        }
        if namespace == .aiPrompts, fileName == AIConfig.promptsSyncFileName {
            return (try? JSONDecoder().decode(AIPromptsSyncPayload.self, from: data)) != nil
        }
        if namespace == .keymap, fileName == LingxiSettings.customKeymapSyncFileName {
            return (try? JSONDecoder().decode(KeymapSnapshot.self, from: data)) != nil
        }
        if namespace == .styleDNA, fileName == PersonalStyleDNA.fileName {
            return (try? JSONDecoder().decode(PersonalStyleDNA.self, from: data)) != nil
        }
        if namespace == .writingLibrary, fileName == WritingLibrary.fileName {
            return (try? WritingLibrary.decode(data)) != nil
        }
        if namespace == .fillCards, fileName == "personal_fill_cards.json" {
            return (try? JSONDecoder().decode([PersonalFillCard].self, from: data)) != nil
        }
        return true
    }

    /// 词库 TSV 快照：非空、非信封、合法 UTF-8，且仅包含注释头或带制表符的合法条目行。
    static func isValidLexiconTSV(_ data: Data) -> Bool {
        guard isPlaintextApplicable(data),
              let text = String(data: data, encoding: .utf8) else { return false }
        var hasValidLine = false
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                hasValidLine = true
                continue
            }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 2,
                  !cols[0].trimmingCharacters(in: .whitespaces).isEmpty,
                  !cols[1].trimmingCharacters(in: .whitespaces).isEmpty else {
                return false
            }
            hasValidLine = true
        }
        return hasValidLine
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
            } else if SyncPayloadValidator.isPlaintextApplicable(change.ciphertext),
                      let incoming = try? JSONDecoder().decode(TypingStatsSnapshot.self, from: change.ciphertext) {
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
            } else if SyncPayloadValidator.isPlaintextApplicable(change.ciphertext),
                      let incoming = try? JSONDecoder().decode(AIUsageSnapshot.self, from: change.ciphertext) {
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
            } else if SyncPayloadValidator.isValidLexiconTSV(change.ciphertext),
                      let text = String(data: change.ciphertext, encoding: .utf8) {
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
                .init(namespace: .fillCards, fileName: "personal_fill_cards.json")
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
        // 跨进程时钟：采集前先从磁盘刷新，避免复用其他进程已推进前的旧值。
        clock.refreshFromDisk()
        var ledger = ledgerStore.load()

        // 1. 采集本地变更（字节级比对去重后逐条 tick）
        let localChanges = source.collectChanges(deviceID: deviceID, clock: clock, ledger: &ledger)

        // 2. 推送；服务端 LWW 胜出的冲突记录视为远端最新，并入本轮拉取结果
        var pulled: [SyncChange] = []
        var conflictCount = 0
        if !localChanges.isEmpty {
            let conflicts = try await sync.push(localChanges)
            conflictCount = conflicts.count
            pulled.append(contentsOf: conflicts.map { $0.serverRecord }.filter { $0.namespace.isKnownCloudNamespace })
        }

        // 3. 按命名空间分页拉取（游标持久化，中断续传 + 停滞游标/最大页数熔断防死循环）：
        // 命名空间集合 = 数据源监视集合 ∪ 账本已见集合（仅接受已知 SyncNamespace，拒绝任意字符串）
        var namespaces = Set(source.watchedNamespaces.filter { $0.isKnownCloudNamespace }.map { $0.rawValue })
        for key in ledger.records.keys {
            let rawNamespace = key.split(separator: "/", maxSplits: 1).first.map { String($0) } ?? ""
            if SyncNamespace(rawValue: rawNamespace).isKnownCloudNamespace {
                namespaces.insert(rawNamespace)
            }
        }
        let maxPagesPerNamespace = 500
        for entry in namespaces.sorted() {
            let ns = SyncNamespace(rawValue: entry)
            var cursor = ledger.cursors[entry] ?? 0
            var pagesFetched = 0
            while pagesFetched < maxPagesPerNamespace {
                let page = try await sync.pull(namespace: ns, since: cursor)
                pagesFetched += 1
                pulled.append(contentsOf: page.changes.filter { $0.namespace.isKnownCloudNamespace })
                if page.requiresCursorFreeze {
                    // 防御性熔断：即使某 SyncService 未钳制 nextCursor，也不推进游标避免永久跳过损坏/密文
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
            conflicts: conflictCount
        )
    }
}
