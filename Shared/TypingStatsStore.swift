import Foundation

/// 只有数字计数，不保存输入正文。所有键盘统计事件共用同一份隐私判断。
struct TypingStatsRecordingContext: Equatable {
    var enabled: Bool
    var isIncognito: Bool
    var isSecureField: Bool
    var scheme: String

    var allowsRecording: Bool {
        PrivacyGate.allows(
            .recordTypingStats,
            in: PrivacyContext(
                isFullAccess: true,
                isIncognito: isIncognito,
                isSecureField: isSecureField,
                isTypingStatsEnabled: enabled
            )
        )
    }

    init(enabled: Bool, isIncognito: Bool, isSecureField: Bool, scheme: String) {
        self.enabled = enabled
        self.isIncognito = isIncognito
        self.isSecureField = isSecureField
        self.scheme = scheme
    }

    init(settings: LingxiSettings, isSecureField: Bool, isEnglish: Bool = false) {
        let scheme: String
        if isEnglish {
            scheme = "english"
        } else if settings.layoutMode == .t9Nine && !settings.inputScheme.isWubi {
            scheme = "t9"
        } else {
            scheme = settings.inputScheme.rawValue
        }
        self.init(enabled: settings.typingStatsEnabled, isIncognito: settings.incognitoModeEnabled,
                  isSecureField: isSecureField, scheme: scheme)
    }
}

struct TypingDailyStat: Codable, Equatable {
    var chars: Int = 0
    var activeSeconds: TimeInterval = 0
    var deletes: Int = 0
    var corrections: Int = 0
    var glideWords: Int = 0
    var hourlyChars: [Int] = Array(repeating: 0, count: 24)
    var schemeChars: [String: Int] = [:]
    var fastestMinuteChars: Int = 0
    /// 仅记录候选位次与操作计数，绝不保存任何输入文字
    var top1Commits: Int = 0
    var top2to5Commits: Int = 0
    var otherRankCommits: Int = 0
    var resplitCount: Int = 0
    var quickUndoCount: Int = 0

    static let maximumCount = 1_000_000_000
    static let knownSchemes: Set<String> = Set(InputScheme.allCases.map(\.rawValue) + ["t9", "english", "other"])

    init(chars: Int = 0, activeSeconds: TimeInterval = 0) {
        self.chars = chars
        self.activeSeconds = activeSeconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        chars = try values.decodeIfPresent(Int.self, forKey: .chars) ?? 0
        activeSeconds = try values.decodeIfPresent(TimeInterval.self, forKey: .activeSeconds) ?? 0
        deletes = try values.decodeIfPresent(Int.self, forKey: .deletes) ?? 0
        corrections = try values.decodeIfPresent(Int.self, forKey: .corrections) ?? 0
        glideWords = try values.decodeIfPresent(Int.self, forKey: .glideWords) ?? 0
        hourlyChars = try values.decodeIfPresent([Int].self, forKey: .hourlyChars) ?? Array(repeating: 0, count: 24)
        schemeChars = try values.decodeIfPresent([String: Int].self, forKey: .schemeChars) ?? [:]
        fastestMinuteChars = try values.decodeIfPresent(Int.self, forKey: .fastestMinuteChars) ?? 0
        top1Commits = try values.decodeIfPresent(Int.self, forKey: .top1Commits) ?? 0
        top2to5Commits = try values.decodeIfPresent(Int.self, forKey: .top2to5Commits) ?? 0
        otherRankCommits = try values.decodeIfPresent(Int.self, forKey: .otherRankCommits) ?? 0
        resplitCount = try values.decodeIfPresent(Int.self, forKey: .resplitCount) ?? 0
        quickUndoCount = try values.decodeIfPresent(Int.self, forKey: .quickUndoCount) ?? 0
        self = normalized()
    }

    /// 回执和旧文件都可能被截断或篡改：计数限制范围，时段固定 24 项，只保留已知输入方案。
    func normalized() -> TypingDailyStat {
        var value = self
        value.chars = Self.clamped(chars)
        value.activeSeconds = activeSeconds.isFinite ? min(86_400, max(0, activeSeconds)) : 0
        value.deletes = Self.clamped(deletes)
        value.corrections = Self.clamped(corrections)
        value.glideWords = Self.clamped(glideWords)
        value.fastestMinuteChars = Self.clamped(fastestMinuteChars)
        value.top1Commits = Self.clamped(top1Commits)
        value.top2to5Commits = Self.clamped(top2to5Commits)
        value.otherRankCommits = Self.clamped(otherRankCommits)
        value.resplitCount = Self.clamped(resplitCount)
        value.quickUndoCount = Self.clamped(quickUndoCount)
        value.hourlyChars = Array(hourlyChars.prefix(24)).map(Self.clamped)
        value.hourlyChars += Array(repeating: 0, count: 24 - value.hourlyChars.count)
        value.schemeChars = schemeChars.reduce(into: [:]) { result, pair in
            guard Self.knownSchemes.contains(pair.key) else { return }
            result[pair.key] = Self.clamped(pair.value)
        }
        return value
    }

    /// 同一天只由键盘计数；重复带回时逐项取较大值，不会翻倍。
    func merging(_ other: TypingDailyStat) -> TypingDailyStat {
        let lhs = normalized()
        let rhs = other.normalized()
        var result = TypingDailyStat(chars: max(lhs.chars, rhs.chars),
                                     activeSeconds: max(lhs.activeSeconds, rhs.activeSeconds))
        result.deletes = max(lhs.deletes, rhs.deletes)
        result.corrections = max(lhs.corrections, rhs.corrections)
        result.glideWords = max(lhs.glideWords, rhs.glideWords)
        result.fastestMinuteChars = max(lhs.fastestMinuteChars, rhs.fastestMinuteChars)
        result.top1Commits = max(lhs.top1Commits, rhs.top1Commits)
        result.top2to5Commits = max(lhs.top2to5Commits, rhs.top2to5Commits)
        result.otherRankCommits = max(lhs.otherRankCommits, rhs.otherRankCommits)
        result.resplitCount = max(lhs.resplitCount, rhs.resplitCount)
        result.quickUndoCount = max(lhs.quickUndoCount, rhs.quickUndoCount)
        result.hourlyChars = zip(lhs.hourlyChars, rhs.hourlyChars).map { max($0.0, $0.1) }
        result.schemeChars = lhs.schemeChars
        for (scheme, count) in rhs.schemeChars {
            result.schemeChars[scheme] = max(result.schemeChars[scheme] ?? 0, count)
        }
        return result
    }

    static func clamped(_ value: Int) -> Int { min(maximumCount, max(0, value)) }
}

/// 日期键始终使用本地公历；不在多个队列之间共享可变 DateFormatter。
enum TypingStatsDayKey {
    static func calendar(_ source: Calendar) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = source.timeZone
        result.firstWeekday = 2
        result.minimumDaysInFirstWeek = 4
        return result
    }

    static func string(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard key.count == 10, parts.count == 3, parts[0].count == 4,
              parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), (1900...9999).contains(year),
              let month = Int(parts[1]), let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              string(date, calendar: calendar) == key else { return nil }
        return date
    }
}

/// 清除水位随快照传递，避免旧回执把清除前的数字重新合并回来。
struct TypingStatsSnapshot: Codable, Equatable {
    static let retainedDays = 1100

    var days: [String: TypingDailyStat]
    var clearedBefore: Date?

    init(days: [String: TypingDailyStat] = [:], clearedBefore: Date? = nil) {
        self.days = days
        self.clearedBefore = clearedBefore
    }

    /// 清除时刻所在的那一天只按天计数，无法拆出清除之后的部分：只有已经知道这次清除的一方才保留它。
    func applyingClear(_ cutoff: Date?, calendar: Calendar) -> TypingStatsSnapshot {
        guard let cutoff else { return self }
        let generationIsCurrent = clearedBefore.map { $0 >= cutoff } ?? false
        let boundary = calendar.startOfDay(for: cutoff)
        let kept = days.filter { key, _ in
            guard let start = TypingStatsDayKey.date(key, calendar: calendar) else { return false }
            if start >= cutoff { return true }
            return cutoff > boundary && start == boundary && generationIsCurrent
        }
        return TypingStatsSnapshot(days: kept, clearedBefore: Self.latest(clearedBefore, cutoff))
    }

    /// 预计算清除某时刻之前统计将受影响的非空天数与总字数，供 UI 危险操作二次确认展示。
    func clearPreview(before cutoff: Date, calendar: Calendar) -> (days: Int, chars: Int) {
        let keptKeys = Set(applyingClear(cutoff, calendar: calendar).days.keys)
        var removedDays = 0
        var removedChars = 0
        for (key, stat) in days where !keptKeys.contains(key) && stat.chars > 0 {
            removedDays += 1
            removedChars += stat.chars
        }
        return (removedDays, removedChars)
    }

    /// 去掉无法解析的日期并规范计数，不按日期截断。
    func validated(calendar: Calendar) -> TypingStatsSnapshot {
        let valid = days.filter { TypingStatsDayKey.date($0.key, calendar: calendar) != nil }
        return TypingStatsSnapshot(days: valid.mapValues { $0.normalized() }, clearedBefore: clearedBefore)
    }

    /// 导入和展示时使用：去掉未来日期、超出保留期的日期，并应用清除水位。
    func normalized(calendar: Calendar, now: Date) -> TypingStatsSnapshot {
        let today = calendar.startOfDay(for: now)
        let oldest = calendar.date(byAdding: .day, value: -(Self.retainedDays - 1), to: today) ?? today
        let filtered = days.filter { key, _ in
            guard let date = TypingStatsDayKey.date(key, calendar: calendar) else { return false }
            return date >= oldest && date <= today
        }.mapValues { $0.normalized() }
        return TypingStatsSnapshot(days: filtered, clearedBefore: clearedBefore)
            .applyingClear(clearedBefore, calendar: calendar)
    }

    /// 只在超过保留天数时裁剪；日期键补零，字符串顺序就是日期顺序。
    func retaining(relativeTo reference: Date, calendar: Calendar) -> TypingStatsSnapshot {
        guard days.count > Self.retainedDays else { return self }
        let today = calendar.startOfDay(for: reference)
        let oldest = calendar.date(byAdding: .day, value: -(Self.retainedDays - 1), to: today) ?? today
        let oldestKey = TypingStatsDayKey.string(oldest, calendar: calendar)
        var copy = self
        copy.days = days.filter { $0.key >= oldestKey }
        if copy.days.count > Self.retainedDays {
            let keep = Set(copy.days.keys.sorted().suffix(Self.retainedDays))
            copy.days = copy.days.filter { keep.contains($0.key) }
        }
        return copy
    }

    func merging(_ other: TypingStatsSnapshot, calendar: Calendar) -> TypingStatsSnapshot {
        let cutoff = Self.latest(clearedBefore, other.clearedBefore)
        var result = applyingClear(cutoff, calendar: calendar)
        let incoming = other.applyingClear(cutoff, calendar: calendar)
        for (key, stat) in incoming.days {
            guard TypingStatsDayKey.date(key, calendar: calendar) != nil else { continue }
            result.days[key] = (result.days[key] ?? TypingDailyStat()).merging(stat)
        }
        return result
    }

    static func latest(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case (let lhs?, let rhs?): return max(lhs, rhs)
        case (let value?, nil), (nil, let value?): return value
        case (nil, nil): return nil
        }
    }
}

struct TypingDailyEntry: Identifiable {
    let day: String
    let chars: Int
    var id: String { day }
}

/// 键盘只异步入队数字事件；写盘防抖，页面与回执可以同步取得已入队事件之后的快照。
final class TypingStatsStore {
    static let shared = TypingStatsStore()
    static let defaultFileName = "typing_stats.json"
    /// 两次上屏间隔超过该阈值视为不活跃，不计入打字时长
    private static let activeGapThreshold: TimeInterval = 30
    /// 连续打字写盘防抖间隔（秒）：合并高频按键写入，避免每敲一字就写盘卡顿
    private static let persistDebounceInterval: TimeInterval = 1.2

    private let fileName: String
    private let calendar: Calendar
    private let queue = DispatchQueue(label: "com.lingxi.typingstats", qos: .utility)
    private var state = TypingStatsSnapshot()
    private var lastCommitAt: Date?
    private var recentCommits: [(at: Date, count: Int)] = []
    private var latestEventAt = Date.distantPast
    private var lastFileStamp: String?
    private var lastStampCheckTime: CFAbsoluteTime = 0
    private var dirty = false
    private var pendingPersistWork: DispatchWorkItem?

    init(fileName: String = TypingStatsStore.defaultFileName, calendar: Calendar = .current) {
        self.fileName = fileName
        self.calendar = TypingStatsDayKey.calendar(calendar)
        // 读盘放到串行队列：键盘第一次上屏不在主线程等待解码
        queue.async { [weak self] in
            self?.reloadIfChangedLocked(force: true)
        }
    }

    /// 保留期从最新的事件或当前时间算起；乱序或补录的旧日期不会挤掉较新的数据。
    private var reference: Date { max(latestEventAt, Date()) }

    func reloadFromDisk() {
        queue.sync { reloadIfChangedLocked(force: true) }
    }

    /// 键盘退场前强制立即落盘
    func flush() {
        queue.sync {
            pendingPersistWork?.cancel()
            pendingPersistWork = nil
            _ = persistLocked()
        }
    }

    func snapshot() -> TypingStatsSnapshot {
        queue.sync {
            reloadIfChangedLocked()
            return state
        }
    }

    /// 旧接口：调用方已经确认统计开启、不在无痕模式、不是隐私输入框。
    func recordCommit(text: String, at now: Date = Date()) {
        let context = TypingStatsRecordingContext(enabled: true, isIncognito: false,
                                                  isSecureField: false, scheme: "other")
        recordCommit(text: text, context: context, at: now)
    }

    func recordCommit(text: String, context: TypingStatsRecordingContext, at now: Date = Date()) {
        let count = min(text.count, TypingDailyStat.maximumCount)
        guard count > 0 else { return }
        enqueue(context: context, at: now) { store, stat in
            if let previous = store.lastCommitAt {
                let gap = now.timeIntervalSince(previous)
                if gap > 0, gap <= Self.activeGapThreshold {
                    let boundary = store.calendar.startOfDay(for: now)
                    if previous >= boundary {
                        stat.activeSeconds += gap
                    } else {
                        // 跨过零点时分别计入前一天和当天
                        let previousKey = TypingStatsDayKey.string(previous, calendar: store.calendar)
                        if var previousStat = store.state.days[previousKey] {
                            previousStat.activeSeconds += boundary.timeIntervalSince(previous)
                            store.state.days[previousKey] = previousStat.normalized()
                        }
                        stat.activeSeconds += now.timeIntervalSince(boundary)
                    }
                }
                if now < previous { store.recentCommits = [] }
            }
            store.lastCommitAt = now
            stat.chars = min(TypingDailyStat.maximumCount, stat.chars + count)
            let hour = store.calendar.component(.hour, from: now)
            stat.hourlyChars[hour] = min(TypingDailyStat.maximumCount, stat.hourlyChars[hour] + count)
            let scheme = TypingDailyStat.knownSchemes.contains(context.scheme) ? context.scheme : "other"
            stat.schemeChars[scheme] = min(TypingDailyStat.maximumCount, (stat.schemeChars[scheme] ?? 0) + count)
            // 最快一分钟：滑动窗口只保存时间和字数
            store.recentCommits.removeAll { $0.at <= now.addingTimeInterval(-60) || $0.at > now }
            store.recentCommits.append((at: now, count: count))
            let minuteChars = store.recentCommits.reduce(0) { min(TypingDailyStat.maximumCount, $0 + $1.count) }
            stat.fastestMinuteChars = max(stat.fastestMinuteChars, minuteChars)
        }
    }

    func recordDelete(count: Int = 1, context: TypingStatsRecordingContext, at now: Date = Date()) {
        guard count > 0 else { return }
        let added = min(count, TypingDailyStat.maximumCount)
        enqueue(context: context, at: now) { _, stat in
            stat.deletes = min(TypingDailyStat.maximumCount, stat.deletes + added)
        }
    }

    func recordCorrection(context: TypingStatsRecordingContext, at now: Date = Date()) {
        enqueue(context: context, at: now) { _, stat in
            stat.corrections = min(TypingDailyStat.maximumCount, stat.corrections + 1)
        }
    }

    func recordGlideWord(context: TypingStatsRecordingContext, at now: Date = Date()) {
        enqueue(context: context, at: now) { _, stat in
            stat.glideWords = min(TypingDailyStat.maximumCount, stat.glideWords + 1)
        }
    }

    /// 记录候选选词位次（0=首选，1...4=2~5位，5+=后续位），绝不记录文字本身。
    func recordCandidateRank(_ rank: Int, context: TypingStatsRecordingContext, at now: Date = Date()) {
        guard rank >= 0 else { return }
        enqueue(context: context, at: now) { _, stat in
            if rank == 0 {
                stat.top1Commits = min(TypingDailyStat.maximumCount, stat.top1Commits + 1)
            } else if rank <= 4 {
                stat.top2to5Commits = min(TypingDailyStat.maximumCount, stat.top2to5Commits + 1)
            } else {
                stat.otherRankCommits = min(TypingDailyStat.maximumCount, stat.otherRankCommits + 1)
            }
        }
    }

    func recordResplit(context: TypingStatsRecordingContext, at now: Date = Date()) {
        enqueue(context: context, at: now) { _, stat in
            stat.resplitCount = min(TypingDailyStat.maximumCount, stat.resplitCount + 1)
        }
    }

    func recordQuickUndo(context: TypingStatsRecordingContext, at now: Date = Date()) {
        enqueue(context: context, at: now) { _, stat in
            stat.quickUndoCount = min(TypingDailyStat.maximumCount, stat.quickUndoCount + 1)
        }
    }

    private func enqueue(context: TypingStatsRecordingContext, at now: Date,
                         mutate: @escaping (TypingStatsStore, inout TypingDailyStat) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.reloadIfChangedLocked(allowThrottle: true)
            guard context.allowsRecording else {
                // 隐私输入期间的时间不能接到下一次正常上屏上
                self.lastCommitAt = nil
                self.recentCommits = []
                return
            }
            if let cutoff = self.state.clearedBefore, now < cutoff { return }
            self.latestEventAt = max(self.latestEventAt, now)
            let key = TypingStatsDayKey.string(now, calendar: self.calendar)
            var stat = self.state.days[key] ?? TypingDailyStat()
            mutate(self, &stat)
            self.state.days[key] = stat.normalized()
            if self.state.days.count > TypingStatsSnapshot.retainedDays {
                self.state = self.state.retaining(relativeTo: self.reference, calendar: self.calendar)
            }
            self.dirty = true
            self.schedulePersistLocked()
        }
    }

    /// 合并键盘带回的数据；返回 true 时已写盘，另一个进程或实例可以读到。
    @discardableResult
    func merge(_ incoming: TypingStatsSnapshot, now: Date = Date()) -> Bool {
        queue.sync {
            if let cutoff = incoming.clearedBefore, cutoff > now.addingTimeInterval(5) { return false }
            reloadIfChangedLocked(force: true)
            let previous = state
            latestEventAt = max(latestEventAt, now)
            state = state.merging(incoming.normalized(calendar: calendar, now: now), calendar: calendar)
                .retaining(relativeTo: reference, calendar: calendar)
            guard state != previous || dirty else { return true }
            dirty = true
            pendingPersistWork?.cancel()
            pendingPersistWork = nil
            if persistLocked() { return true }
            state = previous
            schedulePersistLocked()
            return false
        }
    }

    /// 删除某个时刻之前的统计；所选日期零点之后的数据保留。
    @discardableResult
    func clear(before cutoff: Date, now: Date = Date()) -> Bool {
        queue.sync {
            guard cutoff <= now.addingTimeInterval(5) else { return false }
            reloadIfChangedLocked(force: true)
            if let existing = state.clearedBefore, existing >= cutoff { return true }
            let previous = state
            state = state.applyingClear(cutoff, calendar: calendar)
            dirty = true
            pendingPersistWork?.cancel()
            pendingPersistWork = nil
            if persistLocked() {
                lastCommitAt = nil
                recentCommits = []
                return true
            }
            state = previous
            schedulePersistLocked()
            return false
        }
    }

    @discardableResult
    func clearAll(at now: Date = Date()) -> Bool {
        queue.sync {
            reloadIfChangedLocked(force: true)
            let previous = state
            state = TypingStatsSnapshot(clearedBefore: TypingStatsSnapshot.latest(state.clearedBefore, now))
            dirty = true
            pendingPersistWork?.cancel()
            pendingPersistWork = nil
            if persistLocked() {
                lastCommitAt = nil
                recentCommits = []
                return true
            }
            state = previous
            schedulePersistLocked()
            return false
        }
    }

    struct Summary: Equatable {
        let totalChars: Int
        let totalActiveSeconds: TimeInterval
        let averageCharsPerMinute: Double
        let streakDays: Int
        let todayChars: Int
        let dayCount: Int
        var weekChars: Int = 0
        var longestStreakDays: Int = 0
        var fastestMinuteChars: Int = 0
    }

    func summary(now: Date = Date()) -> Summary {
        let analytics = TypingStatsAnalytics(snapshot: snapshot(), calendar: calendar, now: now)
        let all = analytics.summary(period: .all, anchor: now).current
        let records = analytics.records
        return Summary(totalChars: all.chars, totalActiveSeconds: all.activeSeconds,
                       averageCharsPerMinute: all.averageCharsPerMinute,
                       streakDays: records.currentStreak,
                       todayChars: analytics.summary(period: .day, anchor: now).current.chars,
                       dayCount: analytics.dailyRows.filter { $0.stat.chars > 0 }.count,
                       weekChars: analytics.summary(period: .week, anchor: now).current.chars,
                       longestStreakDays: records.longestStreak,
                       fastestMinuteChars: records.fastestMinuteChars)
    }

    /// 最近 N 天窗口内有记录的数据点（按日期升序）。
    func recentDays(limit: Int, now: Date = Date()) -> [TypingDailyEntry] {
        guard limit > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        let window = min(limit, TypingStatsSnapshot.retainedDays)
        let start = calendar.date(byAdding: .day, value: -(window - 1), to: today) ?? today
        return snapshot().normalized(calendar: calendar, now: now).days.compactMap { key, stat in
            guard let date = TypingStatsDayKey.date(key, calendar: calendar), date >= start else { return nil }
            return TypingDailyEntry(day: key, chars: stat.chars)
        }.sorted { $0.day < $1.day }
    }

    private func readDiskLocked() -> TypingStatsSnapshot {
        if let snapshot = AppGroup.readJSON(TypingStatsSnapshot.self, from: fileName) {
            return snapshot.validated(calendar: calendar)
        }
        // 旧版本文件是「日期 → 当日统计」字典
        let legacy = AppGroup.readJSON([String: TypingDailyStat].self, from: fileName) ?? [:]
        return TypingStatsSnapshot(days: legacy).validated(calendar: calendar)
    }

    private func reloadIfChangedLocked(force: Bool = false, allowThrottle: Bool = false) {
        let nowMono = CFAbsoluteTimeGetCurrent()
        // 有未落盘数据时以内存为准；热路径每秒最多检查一次文件戳
        if !force, dirty || (allowThrottle && nowMono - lastStampCheckTime < 1) { return }
        lastStampCheckTime = nowMono
        let stamp = AppGroup.fileStamp(of: fileName)
        guard force || stamp != lastFileStamp else { return }
        let disk = readDiskLocked()
        if dirty {
            state = state.merging(disk, calendar: calendar)
        } else {
            let cutoff = TypingStatsSnapshot.latest(state.clearedBefore, disk.clearedBefore)
            state = disk.applyingClear(cutoff, calendar: calendar)
        }
        lastFileStamp = stamp
    }

    private func schedulePersistLocked() {
        pendingPersistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingPersistWork = nil
            _ = self?.persistLocked()
        }
        pendingPersistWork = work
        queue.asyncAfter(deadline: .now() + Self.persistDebounceInterval, execute: work)
    }

    /// 文件被另一个进程改过才读盘合并；平时只写，不在打字时反复解码整份历史。
    private func persistLocked() -> Bool {
        guard dirty else { return true }
        var combined = state
        if AppGroup.fileStamp(of: fileName) != lastFileStamp {
            combined = combined.merging(readDiskLocked(), calendar: calendar)
        }
        combined = combined.retaining(relativeTo: reference, calendar: calendar)
        guard AppGroup.writeJSON(combined, to: fileName) else { return false }
        state = combined
        dirty = false
        lastFileStamp = AppGroup.fileStamp(of: fileName)
        lastStampCheckTime = CFAbsoluteTimeGetCurrent()
        AppGroupNotifications.post(AppGroupNotifications.statsChanged)
        return true
    }
}
