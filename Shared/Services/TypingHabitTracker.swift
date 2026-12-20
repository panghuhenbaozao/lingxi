import Foundation

// MARK: - 打字习惯画像与 API 实时分析模型 (对齐 Server/lingxi_server.py)

public struct TypingTuningRecommendation: Codable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let reason: String
    public let settingKey: String

    public init(id: String, title: String, reason: String, settingKey: String) {
        self.id = id
        self.title = title
        self.reason = reason
        self.settingKey = settingKey
    }
}

public struct AIUsageFeatureStat: Codable, Equatable {
    public var calls: Int
    public var inputChars: Int
    public var outputChars: Int
    public var avgLatencyMs: Int

    public init(calls: Int = 0, inputChars: Int = 0, outputChars: Int = 0, avgLatencyMs: Int = 0) {
        self.calls = calls
        self.inputChars = inputChars
        self.outputChars = outputChars
        self.avgLatencyMs = avgLatencyMs
    }
}

public struct LexiconDomainAffinity: Codable, Equatable {
    public var primaryDomain: String = "综合通用"
    public var domainScores: [String: Int] = [:]
    public var analyzedWordCount: Int = 0
    public var avgLexiconWordLength: Double = 0
    public var preferredTone: String = "自然流畅"
    public var topTerms: [String] = []

    public init(
        primaryDomain: String = "综合通用",
        domainScores: [String: Int] = [:],
        analyzedWordCount: Int = 0,
        avgLexiconWordLength: Double = 0,
        preferredTone: String = "自然流畅",
        topTerms: [String] = []
    ) {
        self.primaryDomain = primaryDomain
        self.domainScores = domainScores
        self.analyzedWordCount = analyzedWordCount
        self.avgLexiconWordLength = avgLexiconWordLength
        self.preferredTone = preferredTone
        self.topTerms = topTerms
    }
}

public struct TypingHabitEventPayload: Codable, Equatable {
    public var startedAt: Int
    public var durationSeconds: Int
    public var committedChars: Int
    public var committedWords: Int
    public var deleteCount: Int
    public var undoLearnCount: Int
    public var glideWords: Int
    public var typoCorrectedCount: Int
    public var aiInvocations: Int
    public var translateChars: Int
    public var schemeID: String
    public var layoutID: String
    public var activeHour: Int
    public var deviceID: String
    public var confusionCounts: [String: Int]
    /// P1-5：客户端生成的事件唯一 ID，用于服务端去重与上传重试复用；旧版待上传事件解码后可能为 nil。
    public var eventID: String?

    public static func newEventID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    public init(
        startedAt: Int = Int(Date().timeIntervalSince1970),
        durationSeconds: Int,
        committedChars: Int,
        committedWords: Int,
        deleteCount: Int = 0,
        undoLearnCount: Int = 0,
        glideWords: Int = 0,
        typoCorrectedCount: Int = 0,
        aiInvocations: Int = 0,
        translateChars: Int = 0,
        schemeID: String = "quanpin",
        layoutID: String = "qwerty26",
        activeHour: Int = Calendar.current.component(.hour, from: Date()),
        deviceID: String = SyncInfra.deviceIdentity().deviceID,
        confusionCounts: [String: Int] = [:],
        eventID: String? = nil
    ) {
        self.startedAt = startedAt
        self.durationSeconds = max(1, durationSeconds)
        self.committedChars = max(0, committedChars)
        self.committedWords = max(0, committedWords)
        self.deleteCount = max(0, deleteCount)
        self.undoLearnCount = max(0, undoLearnCount)
        self.glideWords = max(0, glideWords)
        self.typoCorrectedCount = max(0, typoCorrectedCount)
        self.aiInvocations = max(0, aiInvocations)
        self.translateChars = max(0, translateChars)
        self.schemeID = schemeID
        self.layoutID = layoutID
        self.activeHour = ((activeHour % 24) + 24) % 24
        self.deviceID = deviceID
        self.confusionCounts = confusionCounts
        self.eventID = eventID ?? Self.newEventID()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decodeIfPresent(Int.self, forKey: .startedAt) ?? Int(Date().timeIntervalSince1970)
        durationSeconds = max(1, try c.decodeIfPresent(Int.self, forKey: .durationSeconds) ?? 1)
        committedChars = max(0, try c.decodeIfPresent(Int.self, forKey: .committedChars) ?? 0)
        committedWords = max(0, try c.decodeIfPresent(Int.self, forKey: .committedWords) ?? 0)
        deleteCount = max(0, try c.decodeIfPresent(Int.self, forKey: .deleteCount) ?? 0)
        undoLearnCount = max(0, try c.decodeIfPresent(Int.self, forKey: .undoLearnCount) ?? 0)
        glideWords = max(0, try c.decodeIfPresent(Int.self, forKey: .glideWords) ?? 0)
        typoCorrectedCount = max(0, try c.decodeIfPresent(Int.self, forKey: .typoCorrectedCount) ?? 0)
        aiInvocations = max(0, try c.decodeIfPresent(Int.self, forKey: .aiInvocations) ?? 0)
        translateChars = max(0, try c.decodeIfPresent(Int.self, forKey: .translateChars) ?? 0)
        schemeID = try c.decodeIfPresent(String.self, forKey: .schemeID) ?? "quanpin"
        layoutID = try c.decodeIfPresent(String.self, forKey: .layoutID) ?? "qwerty26"
        activeHour = try c.decodeIfPresent(Int.self, forKey: .activeHour) ?? 12
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? "ios-default"
        confusionCounts = try c.decodeIfPresent([String: Int].self, forKey: .confusionCounts) ?? [:]
        eventID = try c.decodeIfPresent(String.self, forKey: .eventID)
    }
}

public struct AIAPIUsagePayload: Codable, Equatable {
    public var feature: String
    public var provider: String
    public var targetLang: String
    public var formalTone: Bool
    public var inputChars: Int
    public var outputChars: Int
    public var latencyMs: Int
    public var createdAt: Int
    /// P1-5：客户端生成的调用记录唯一 ID，用于服务端去重与上传重试复用；旧版待上传日志解码后可能为 nil。
    public var eventID: String?

    public static func newEventID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    public init(
        feature: String,
        provider: String,
        targetLang: String = "英文",
        formalTone: Bool = false,
        inputChars: Int,
        outputChars: Int,
        latencyMs: Int,
        createdAt: Int = Int(Date().timeIntervalSince1970),
        eventID: String? = nil
    ) {
        self.feature = feature
        self.provider = provider
        self.targetLang = targetLang
        self.formalTone = formalTone
        self.inputChars = max(0, inputChars)
        self.outputChars = max(0, outputChars)
        self.latencyMs = max(0, latencyMs)
        self.createdAt = createdAt
        self.eventID = eventID ?? Self.newEventID()
    }

    private enum CodingKeys: String, CodingKey {
        case feature, provider, targetLang, formalTone, inputChars, outputChars, latencyMs, createdAt, eventID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        feature = try c.decode(String.self, forKey: .feature)
        provider = try c.decode(String.self, forKey: .provider)
        targetLang = try c.decodeIfPresent(String.self, forKey: .targetLang) ?? "英文"
        formalTone = try c.decodeIfPresent(Bool.self, forKey: .formalTone) ?? false
        inputChars = max(0, try c.decodeIfPresent(Int.self, forKey: .inputChars) ?? 0)
        outputChars = max(0, try c.decodeIfPresent(Int.self, forKey: .outputChars) ?? 0)
        latencyMs = max(0, try c.decodeIfPresent(Int.self, forKey: .latencyMs) ?? 0)
        createdAt = try c.decodeIfPresent(Int.self, forKey: .createdAt) ?? Int(Date().timeIntervalSince1970)
        eventID = try c.decodeIfPresent(String.self, forKey: .eventID)
    }
}

/// 用户打字习惯实时画像（端云同构：无网络时端侧实时计算，接入后端/API Key 后与服务器数据库双向同步）。
public struct UserTypingHabitProfile: Codable, Equatable {
    public var userID: String = "local-user"
    public var totalChars: Int = 0
    public var totalWords: Int = 0
    public var totalDurationSeconds: Int = 0
    public var totalSessions: Int = 0
    public var avgCPM: Double = 0
    public var peakCPM: Double = 0
    public var avgWordLength: Double = 0
    public var backspaceRate: Double = 0
    public var undoLearnRate: Double = 0
    public var glideRatio: Double = 0
    public var typoCorrectionRate: Double = 0
    public var primaryScheme: String = "quanpin"
    public var primaryLayout: String = "qwerty26"
    public var schemeBreakdown: [String: Int] = [:]
    public var hourlyRhythm: [String: Int] = [:]
    public var aiFeatureBreakdown: [String: AIUsageFeatureStat] = [:]
    public var confusionMatrix: [String: Int] = [:]
    public var domainAffinity: LexiconDomainAffinity = LexiconDomainAffinity()
    public var habitTags: [String] = []
    public var tuningRecommendations: [TypingTuningRecommendation] = []
    public var updatedAt: Int = Int(Date().timeIntervalSince1970)

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = try c.decodeIfPresent(String.self, forKey: .userID) ?? "local-user"
        totalChars = try c.decodeIfPresent(Int.self, forKey: .totalChars) ?? 0
        totalWords = try c.decodeIfPresent(Int.self, forKey: .totalWords) ?? 0
        totalDurationSeconds = try c.decodeIfPresent(Int.self, forKey: .totalDurationSeconds) ?? 0
        totalSessions = try c.decodeIfPresent(Int.self, forKey: .totalSessions) ?? 0
        avgCPM = try c.decodeIfPresent(Double.self, forKey: .avgCPM) ?? 0
        peakCPM = try c.decodeIfPresent(Double.self, forKey: .peakCPM) ?? 0
        avgWordLength = try c.decodeIfPresent(Double.self, forKey: .avgWordLength) ?? 0
        backspaceRate = try c.decodeIfPresent(Double.self, forKey: .backspaceRate) ?? 0
        undoLearnRate = try c.decodeIfPresent(Double.self, forKey: .undoLearnRate) ?? 0
        glideRatio = try c.decodeIfPresent(Double.self, forKey: .glideRatio) ?? 0
        typoCorrectionRate = try c.decodeIfPresent(Double.self, forKey: .typoCorrectionRate) ?? 0
        primaryScheme = try c.decodeIfPresent(String.self, forKey: .primaryScheme) ?? "quanpin"
        primaryLayout = try c.decodeIfPresent(String.self, forKey: .primaryLayout) ?? "qwerty26"
        schemeBreakdown = try c.decodeIfPresent([String: Int].self, forKey: .schemeBreakdown) ?? [:]
        hourlyRhythm = try c.decodeIfPresent([String: Int].self, forKey: .hourlyRhythm) ?? [:]
        aiFeatureBreakdown = try c.decodeIfPresent([String: AIUsageFeatureStat].self, forKey: .aiFeatureBreakdown) ?? [:]
        confusionMatrix = try c.decodeIfPresent([String: Int].self, forKey: .confusionMatrix) ?? [:]
        domainAffinity = try c.decodeIfPresent(LexiconDomainAffinity.self, forKey: .domainAffinity) ?? LexiconDomainAffinity()
        habitTags = try c.decodeIfPresent([String].self, forKey: .habitTags) ?? []
        tuningRecommendations = try c.decodeIfPresent([TypingTuningRecommendation].self, forKey: .tuningRecommendations) ?? []
        updatedAt = try c.decodeIfPresent(Int.self, forKey: .updatedAt) ?? Int(Date().timeIntervalSince1970)
    }
}

// MARK: - 实时打字习惯追踪与画像计算器 (TypingHabitTracker)

public final class TypingHabitTracker {
    public static let shared = TypingHabitTracker()

    private static let allEventsFile = "lingxi_habit_events_all.json"
    private static let pendingEventsFile = "lingxi_habit_events_pending.json"
    private static let allAILogsFile = "lingxi_ai_usage_all.json"
    private static let pendingAILogsFile = "lingxi_ai_usage_pending.json"
    private static let profileFile = "lingxi_habit_profile.json"
    /// 主 App 与键盘扩展对习惯文件的所有读改写共用同一跨进程锁（AppGroup 内已串行化进程内并发）。
    private static let mutationLockFile = "lingxi_habit_tracker_mutation.lock"

    private let queue = DispatchQueue(label: "com.lingxi.habittracker", qos: .utility)

    public init() {}

    /// 在跨进程文件锁内执行读改写；锁不可用时拒绝写入，避免退回无锁路径造成跨进程丢写。
    private static func withHabitMutationLock<T>(_ body: () -> T) -> T? {
        do {
            return try AppGroup.withCrossProcessLock(mutationLockFile, body)
        } catch {
            Redactor.diagnose("TypingHabitTracker 跨进程锁不可用，已拒绝本次写入：\(error.localizedDescription)")
            return nil
        }
    }

    /// 记录一次打字会话或实时击键批次，并立即更新打字习惯画像。
    @discardableResult
    public func recordTypingEvent(_ event: TypingHabitEventPayload, isSecureField: Bool = false) -> UserTypingHabitProfile {
        let settings = LingxiSettings.load()
        guard PrivacyGate.enforce(
            .recordTypingHabit,
            in: PrivacyContext(
                isFullAccess: true,
                isIncognito: settings.incognitoModeEnabled,
                isSecureField: isSecureField,
                isTypingStatsEnabled: settings.typingStatsEnabled
            )
        ) else { return currentProfile() }
        var normalized = event
        if normalized.eventID == nil || normalized.eventID?.isEmpty == true {
            normalized.eventID = TypingHabitEventPayload.newEventID()
        }
        let updatedProfile: UserTypingHabitProfile? = queue.sync {
            Self.withHabitMutationLock {
                var all = AppGroup.readJSON([TypingHabitEventPayload].self, from: Self.allEventsFile) ?? []
                all.append(normalized)
                if all.count > 500 {
                    all = Array(all.suffix(500))
                }
                _ = AppGroup.writeJSON(all, to: Self.allEventsFile)

                var pending = AppGroup.readJSON([TypingHabitEventPayload].self, from: Self.pendingEventsFile) ?? []
                pending.append(normalized)
                if pending.count > 200 {
                    pending = Array(pending.suffix(200))
                }
                _ = AppGroup.writeJSON(pending, to: Self.pendingEventsFile)

                let aiLogs = AppGroup.readJSON([AIAPIUsagePayload].self, from: Self.allAILogsFile) ?? []
                let profile = Self.computeProfile(events: all, aiLogs: aiLogs)
                _ = AppGroup.writeJSON(profile, to: Self.profileFile)
                return profile
            }
        }
        return updatedProfile ?? currentProfile()
    }

    /// 记录一次 AI 写作或实时翻译 API 调用习惯，并立即更新画像。
    @discardableResult
    public func recordAIUsage(_ usage: AIAPIUsagePayload, isSecureField: Bool = false) -> UserTypingHabitProfile {
        let settings = LingxiSettings.load()
        guard PrivacyGate.enforce(
            .recordAIUsage,
            in: PrivacyContext(
                isFullAccess: true,
                isIncognito: settings.incognitoModeEnabled,
                isSecureField: isSecureField,
                isTypingStatsEnabled: settings.typingStatsEnabled,
                isAIConfigured: true
            )
        ) else { return currentProfile() }
        var normalized = usage
        if normalized.eventID == nil || normalized.eventID?.isEmpty == true {
            normalized.eventID = AIAPIUsagePayload.newEventID()
        }
        let updatedProfile: UserTypingHabitProfile? = queue.sync {
            Self.withHabitMutationLock {
                var allAI = AppGroup.readJSON([AIAPIUsagePayload].self, from: Self.allAILogsFile) ?? []
                allAI.append(normalized)
                if allAI.count > 300 {
                    allAI = Array(allAI.suffix(300))
                }
                _ = AppGroup.writeJSON(allAI, to: Self.allAILogsFile)

                var pendingAI = AppGroup.readJSON([AIAPIUsagePayload].self, from: Self.pendingAILogsFile) ?? []
                pendingAI.append(normalized)
                if pendingAI.count > 150 {
                    pendingAI = Array(pendingAI.suffix(150))
                }
                _ = AppGroup.writeJSON(pendingAI, to: Self.pendingAILogsFile)

                let events = AppGroup.readJSON([TypingHabitEventPayload].self, from: Self.allEventsFile) ?? []
                let profile = Self.computeProfile(events: events, aiLogs: allAI)
                _ = AppGroup.writeJSON(profile, to: Self.profileFile)
                return profile
            }
        }
        return updatedProfile ?? currentProfile()
    }

    public func currentProfile() -> UserTypingHabitProfile {
        queue.sync {
            if let saved = AppGroup.readJSON(UserTypingHabitProfile.self, from: Self.profileFile) {
                return saved
            }
            let events = AppGroup.readJSON([TypingHabitEventPayload].self, from: Self.allEventsFile) ?? []
            let aiLogs = AppGroup.readJSON([AIAPIUsagePayload].self, from: Self.allAILogsFile) ?? []
            return Self.computeProfile(events: events, aiLogs: aiLogs)
        }
    }

    public func saveServerProfile(_ profile: UserTypingHabitProfile) {
        queue.sync {
            _ = Self.withHabitMutationLock {
                _ = AppGroup.writeJSON(profile, to: Self.profileFile)
            }
        }
    }

    public func pendingEvents() -> [TypingHabitEventPayload] {
        queue.sync {
            AppGroup.readJSON([TypingHabitEventPayload].self, from: Self.pendingEventsFile) ?? []
        }
    }

    /// P1-5：为待上传事件补齐并持久化稳定 eventID（兼容旧版无 eventID 的 pending 文件），
    /// 上传失败重试时复用同一 ID 供服务端去重。
    public func pendingEventsWithStableEventIDs() -> [TypingHabitEventPayload] {
        queue.sync {
            Self.withHabitMutationLock {
                var pending = AppGroup.readJSON([TypingHabitEventPayload].self, from: Self.pendingEventsFile) ?? []
                var changed = false
                for idx in pending.indices where pending[idx].eventID == nil || pending[idx].eventID?.isEmpty == true {
                    pending[idx].eventID = TypingHabitEventPayload.newEventID()
                    changed = true
                }
                if changed {
                    _ = AppGroup.writeJSON(pending, to: Self.pendingEventsFile)
                }
                return pending
            } ?? []
        }
    }

    /// 仅移除本次已成功上传的 pending 事件，保留上传期间键盘扩展新追加的事件。
    public func removePendingEvents(withIDs ids: Set<String>) {
        guard !ids.isEmpty else { return }
        queue.sync {
            Self.withHabitMutationLock {
                var pending = AppGroup.readJSON([TypingHabitEventPayload].self, from: Self.pendingEventsFile) ?? []
                let before = pending.count
                pending.removeAll { item in
                    guard let eventID = item.eventID, !eventID.isEmpty else { return false }
                    return ids.contains(eventID)
                }
                if pending.count != before {
                    _ = AppGroup.writeJSON(pending, to: Self.pendingEventsFile)
                }
            }
        }
    }

    public func clearPendingEvents() {
        queue.sync {
            Self.withHabitMutationLock {
                _ = AppGroup.writeJSON([TypingHabitEventPayload](), to: Self.pendingEventsFile)
            }
        }
    }

    public func pendingAILogs() -> [AIAPIUsagePayload] {
        queue.sync {
            AppGroup.readJSON([AIAPIUsagePayload].self, from: Self.pendingAILogsFile) ?? []
        }
    }

    /// P1-5：为待上传 AI 调用日志补齐并持久化稳定 eventID，重试复用同一 ID。
    public func pendingAILogsWithStableEventIDs() -> [AIAPIUsagePayload] {
        queue.sync {
            Self.withHabitMutationLock {
                var pending = AppGroup.readJSON([AIAPIUsagePayload].self, from: Self.pendingAILogsFile) ?? []
                var changed = false
                for idx in pending.indices where pending[idx].eventID == nil || pending[idx].eventID?.isEmpty == true {
                    pending[idx].eventID = AIAPIUsagePayload.newEventID()
                    changed = true
                }
                if changed {
                    _ = AppGroup.writeJSON(pending, to: Self.pendingAILogsFile)
                }
                return pending
            } ?? []
        }
    }

    /// 仅移除本次已成功上传的 pending AI 调用日志，保留上传期间新追加的记录。
    public func removePendingAILogs(withIDs ids: Set<String>) {
        guard !ids.isEmpty else { return }
        queue.sync {
            Self.withHabitMutationLock {
                var pending = AppGroup.readJSON([AIAPIUsagePayload].self, from: Self.pendingAILogsFile) ?? []
                let before = pending.count
                pending.removeAll { item in
                    guard let eventID = item.eventID, !eventID.isEmpty else { return false }
                    return ids.contains(eventID)
                }
                if pending.count != before {
                    _ = AppGroup.writeJSON(pending, to: Self.pendingAILogsFile)
                }
            }
        }
    }

    public func clearPendingAILogs() {
        queue.sync {
            Self.withHabitMutationLock {
                _ = AppGroup.writeJSON([AIAPIUsagePayload](), to: Self.pendingAILogsFile)
            }
        }
    }

    public func clearAllLocalHabits() {
        queue.sync {
            Self.withHabitMutationLock {
                _ = AppGroup.writeJSON([TypingHabitEventPayload](), to: Self.allEventsFile)
                _ = AppGroup.writeJSON([TypingHabitEventPayload](), to: Self.pendingEventsFile)
                _ = AppGroup.writeJSON([AIAPIUsagePayload](), to: Self.allAILogsFile)
                _ = AppGroup.writeJSON([AIAPIUsagePayload](), to: Self.pendingAILogsFile)
                let empty = Self.computeProfile(events: [], aiLogs: [])
                _ = AppGroup.writeJSON(empty, to: Self.profileFile)
            }
        }
    }

    /// 端云同构的打字习惯画像分析算法（与 Server/lingxi_server.py 严格一致）。
    public static func computeProfile(
        events: [TypingHabitEventPayload],
        aiLogs: [AIAPIUsagePayload],
        userID: String = "local-user"
    ) -> UserTypingHabitProfile {
        var p = UserTypingHabitProfile()
        p.userID = userID
        p.totalSessions = events.count
        p.totalChars = events.reduce(0) { $0 + $1.committedChars }
        p.totalWords = events.reduce(0) { $0 + $1.committedWords }
        p.totalDurationSeconds = events.reduce(0) { $0 + $1.durationSeconds }

        let totalDeletes = events.reduce(0) { $0 + $1.deleteCount }
        let totalUndos = events.reduce(0) { $0 + $1.undoLearnCount }
        let totalGlides = events.reduce(0) { $0 + $1.glideWords }
        let totalTypos = events.reduce(0) { $0 + $1.typoCorrectedCount }

        if p.totalDurationSeconds > 0 {
            p.avgCPM = ((Double(p.totalChars) * 60.0 / Double(p.totalDurationSeconds)) * 10).rounded() / 10
        }
        var maxSessionCPM: Double = 0
        var schemeCounts: [String: Int] = [:]
        var layoutCounts: [String: Int] = [:]
        var hourCounts: [String: Int] = [:]
        var confMatrix: [String: Int] = [:]

        for ev in events {
            if ev.durationSeconds >= 5 {
                let cpm = Double(ev.committedChars) * 60.0 / Double(ev.durationSeconds)
                if cpm > maxSessionCPM { maxSessionCPM = cpm }
            }
            schemeCounts[ev.schemeID, default: 0] += ev.committedChars
            layoutCounts[ev.layoutID, default: 0] += ev.committedChars
            let hKey = String(ev.activeHour)
            hourCounts[hKey, default: 0] += ev.committedChars
            for (k, v) in ev.confusionCounts where v > 0 {
                confMatrix[k, default: 0] += v
            }
        }

        p.peakCPM = (maxSessionCPM * 10).rounded() / 10
        p.avgWordLength = p.totalWords > 0 ? ((Double(p.totalChars) / Double(p.totalWords)) * 100).rounded() / 100 : 0
        p.backspaceRate = p.totalChars > 0 ? ((Double(totalDeletes) / Double(p.totalChars)) * 10000).rounded() / 10000 : 0
        p.undoLearnRate = p.totalWords > 0 ? ((Double(totalUndos) / Double(p.totalWords)) * 10000).rounded() / 10000 : 0
        p.glideRatio = p.totalWords > 0 ? ((Double(totalGlides) / Double(p.totalWords)) * 10000).rounded() / 10000 : 0
        p.typoCorrectionRate = p.totalWords > 0 ? ((Double(totalTypos) / Double(p.totalWords)) * 10000).rounded() / 10000 : 0
        p.confusionMatrix = confMatrix

        let personalWords = UserLexicon().allEntries(limit: 40).map(\.word) + CustomWordStore.load().map(\.word)
        p.domainAffinity = analyzeLexiconDomains(words: personalWords)

        p.schemeBreakdown = schemeCounts
        p.hourlyRhythm = hourCounts
        if let topScheme = schemeCounts.max(by: { $0.value < $1.value })?.key {
            p.primaryScheme = topScheme
        }
        if let topLayout = layoutCounts.max(by: { $0.value < $1.value })?.key {
            p.primaryLayout = topLayout
        }

        var aiStats: [String: (calls: Int, inC: Int, outC: Int, totalLat: Int)] = [:]
        for log in aiLogs {
            var cur = aiStats[log.feature] ?? (0, 0, 0, 0)
            cur.calls += 1
            cur.inC += log.inputChars
            cur.outC += log.outputChars
            cur.totalLat += log.latencyMs
            aiStats[log.feature] = cur
        }
        p.aiFeatureBreakdown = aiStats.mapValues { v in
            AIUsageFeatureStat(
                calls: v.calls,
                inputChars: v.inC,
                outputChars: v.outC,
                avgLatencyMs: v.calls > 0 ? v.totalLat / v.calls : 0
            )
        }

        var tags: [String] = []
        var recs: [TypingTuningRecommendation] = []

        let fuzzyMeta: [String: (label: String, key: String)] = [
            "zh_z": ("zh ↔ z 平翘舌", "fuzzy.zhZ"),
            "ch_c": ("ch ↔ c 平翘舌", "fuzzy.chC"),
            "sh_s": ("sh ↔ s 平翘舌", "fuzzy.shS"),
            "n_l": ("n ↔ l 鼻边音", "fuzzy.nl"),
            "an_ang": ("an ↔ ang 前后鼻音", "fuzzy.anAng"),
            "en_eng": ("en ↔ eng 前后鼻音", "fuzzy.enEng"),
            "in_ing": ("in ↔ ing 前后鼻音", "fuzzy.inIng"),
            "f_h": ("f ↔ h 唇齿音", "fuzzy.fh"),
            "huang_wang": ("huang ↔ wang 介音", "fuzzy.huangWang")
        ]
        for (pairKey, count) in confMatrix.sorted(by: { $0.value > $1.value }) {
            if count >= 2, let meta = fuzzyMeta[pairKey] {
                recs.append(TypingTuningRecommendation(
                    id: "fuzzy_\(pairKey)",
                    title: "建议专属开启『\(meta.label)模糊音』",
                    reason: "实时分析检测到您已累计出现 \(count) 次 \(meta.label) 混淆输入，开启后可直接首选命中。",
                    settingKey: meta.key
                ))
            }
        }

        if p.domainAffinity.primaryDomain != "综合通用" {
            tags.append("\(p.domainAffinity.primaryDomain)词库偏好")
        }

        let schemeDisplay = InputScheme(rawValue: p.primaryScheme)?.displayName ?? "全拼"
        if p.primaryScheme == "wubi86" {
            tags.append("五笔字根极客")
        } else if p.primaryScheme != "quanpin" {
            tags.append("\(schemeDisplay)高阶用户")
        } else {
            tags.append("全拼流式输入")
        }

        if p.avgCPM >= 150 || p.peakCPM >= 200 {
            tags.append("高速击键达人")
        } else if p.totalChars > 0 && p.backspaceRate <= 0.05 {
            tags.append("零误触精准派")
        }

        if p.avgWordLength >= 2.1 {
            tags.append("长句整输习惯")
            recs.append(TypingTuningRecommendation(
                id: "keep_bigram_prediction",
                title: "已适配『长句连打』习惯",
                reason: "您的平均上屏词长达 \(p.avgWordLength) 字/次，二元语法与上下文消歧可显著提升整句首选命中率。",
                settingKey: "bigramPredictionEnabled"
            ))
        } else if p.totalWords >= 5 {
            tags.append("短词快选节奏")
        }

        if p.glideRatio >= 0.15 {
            tags.append("滑行轨迹玩家")
        } else if p.primaryLayout == "qwerty26" && p.totalWords >= 10 {
            recs.append(TypingTuningRecommendation(
                id: "try_glide_typing",
                title: "建议尝试 26 键滑行输入",
                reason: "检测到您习惯 26 键点按输入，单手打字时在字母间连续滑行可提升约 25% 造句速度。",
                settingKey: "glideTypingEnabled"
            ))
        }

        if p.backspaceRate >= 0.10 || p.typoCorrectionRate >= 0.08 {
            tags.append("快节奏纠错依赖")
            let pct = ((p.backspaceRate * 1000).rounded() / 10)
            recs.append(TypingTuningRecommendation(
                id: "enable_dynamic_hitbox_and_fuzzy",
                title: "建议开启『动态热区防误触』与『模糊音兜底』",
                reason: "当前退格修改率为 \(pct)%，开启键缝动态吸附与 4 路错拼容错能减少约 35% 返工。",
                settingKey: "dynamicKeyHitBoxEnabled"
            ))
        }

        if p.undoLearnRate >= 0.05 {
            recs.append(TypingTuningRecommendation(
                id: "raise_auto_learn_threshold",
                title: "建议将『自造词学习阈值』调至 2 次",
                reason: "检测到您频繁使用『退格重选撤学』，将学习阈值设为 2 次可避免偶发误触词进入个人词库。",
                settingKey: "autoLearnThreshold"
            ))
        }

        let nightChars = [22, 23, 0, 1, 2, 3, 4].reduce(0) { $0 + (hourCounts[String($1)] ?? 0) }
        if p.totalChars > 0 && Double(nightChars) / Double(p.totalChars) >= 0.35 {
            tags.append("深夜高产创作者")
        } else if p.totalChars > 0 {
            tags.append("日间高效表达者")
        }

        let totalAICalls = p.aiFeatureBreakdown.values.reduce(0) { $0 + $1.calls }
        if totalAICalls > 0 {
            tags.append("AI 协同写作者")
            if let topFeature = p.aiFeatureBreakdown.max(by: { $0.value.calls < $1.value.calls })?.key {
                recs.append(TypingTuningRecommendation(
                    id: "ai_workflow_habit",
                    title: "高频 AI 技能偏好：\(topFeature)",
                    reason: "已累计分析 \(totalAICalls) 次 AI/翻译 API 交互，云端已记住您的语言与文风习惯。",
                    settingKey: "translateTargetLang"
                ))
            }
        }

        if recs.isEmpty {
            recs.append(TypingTuningRecommendation(
                id: "optimal_state",
                title: "当前输入引擎参数已处于最佳平衡态",
                reason: "您的击键准确率与上屏节奏表现优异，继续保持当前配置即可。",
                settingKey: "userLearningEnabled"
            ))
        }

        p.habitTags = tags
        p.tuningRecommendations = recs
        p.updatedAt = Int(Date().timeIntervalSince1970)
        return p
    }

    /// 分析个人词库与高频短语的领域偏好（与服务端 analyze_lexicon_habits 算法同构）。
    public static func analyzeLexiconDomains(words: [String], preferredTone: String = "自然流畅") -> LexiconDomainAffinity {
        let domainKeywords: [String: [String]] = [
            "科技与研发": ["代码", "接口", "部署", "服务器", "数据库", "算法", "模型", "前端", "后端", "架构", "测试", "编译", "函数", "并发", "灵犀"],
            "商务与职场": ["收到", "会议", "汇报", "方案", "进度", "合作", "排期", "辛苦", "确认", "合同", "客户", "需求", "复盘", "对齐"],
            "日常与社交": ["哈哈", "吃饭", "开心", "下班", "火锅", "奶茶", "周末", "晚安", "摸鱼", "快递", "朋友", "明天", "休息"],
            "学术与创作": ["研究", "分析", "论文", "文献", "逻辑", "结构", "实验", "论证", "摘要", "引用", "叙事", "章节"]
        ]
        let cleaned = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var scores: [String: Int] = [:]
        for w in cleaned {
            for (dom, kws) in domainKeywords where kws.contains(where: { w.contains($0) }) {
                scores[dom, default: 0] += 1
            }
        }
        let primary = scores.max(by: { $0.value < $1.value })?.key ?? "综合通用"
        let avgLen = cleaned.isEmpty ? 0.0 : ((Double(cleaned.reduce(0) { $0 + $1.count }) / Double(cleaned.count)) * 100).rounded() / 100
        return LexiconDomainAffinity(
            primaryDomain: primary,
            domainScores: scores,
            analyzedWordCount: cleaned.count,
            avgLexiconWordLength: avgLen,
            preferredTone: preferredTone,
            topTerms: Array(cleaned.prefix(12))
        )
    }

    /// 检测用户输入的原始拼音串与最终上屏词条标准拼音之间的易混音对（zh_z / an_ang / in_ing / n_l 等）。
    public static func detectPinyinConfusions(rawInput: String, resolvedPinyin: String) -> [String: Int] {
        let rawFlat = rawInput.lowercased().replacingOccurrences(of: "'", with: "")
        let targetSyls = resolvedPinyin.lowercased().split(separator: "'").map(String.init)
        let targetFlat = targetSyls.joined()
        // U 前缀属于拆字/笔画反查，不能作为拼音易混音样本。
        guard !rawFlat.isEmpty, !rawFlat.hasPrefix("u"), !targetFlat.isEmpty, rawFlat != targetFlat else { return [:] }

        var counts: [String: Int] = [:]
        if (targetFlat.contains("zh") && !rawFlat.contains("zh") && rawFlat.contains("z"))
            || (rawFlat.contains("zh") && !targetFlat.contains("zh") && targetFlat.contains("z")) {
            counts["zh_z", default: 0] += 1
        }
        if (targetFlat.contains("ch") && !rawFlat.contains("ch") && rawFlat.contains("c"))
            || (rawFlat.contains("ch") && !targetFlat.contains("ch") && targetFlat.contains("c")) {
            counts["ch_c", default: 0] += 1
        }
        if (targetFlat.contains("sh") && !rawFlat.contains("sh") && rawFlat.contains("s"))
            || (rawFlat.contains("sh") && !targetFlat.contains("sh") && targetFlat.contains("s")) {
            counts["sh_s", default: 0] += 1
        }
        if (targetFlat.contains("ang") && !rawFlat.contains("ang") && rawFlat.contains("an"))
            || (rawFlat.contains("ang") && !targetFlat.contains("ang") && targetFlat.contains("an")) {
            counts["an_ang", default: 0] += 1
        }
        if (targetFlat.contains("eng") && !rawFlat.contains("eng") && rawFlat.contains("en"))
            || (rawFlat.contains("eng") && !targetFlat.contains("eng") && targetFlat.contains("en")) {
            counts["en_eng", default: 0] += 1
        }
        if (targetFlat.contains("ing") && !rawFlat.contains("ing") && rawFlat.contains("in"))
            || (rawFlat.contains("ing") && !targetFlat.contains("ing") && targetFlat.contains("in")) {
            counts["in_ing", default: 0] += 1
        }
        if (targetFlat.hasPrefix("n") && rawFlat.hasPrefix("l"))
            || (targetFlat.hasPrefix("l") && rawFlat.hasPrefix("n")) {
            counts["n_l", default: 0] += 1
        }
        if (targetFlat.hasPrefix("f") && rawFlat.hasPrefix("h"))
            || (targetFlat.hasPrefix("h") && rawFlat.hasPrefix("f")) {
            counts["f_h", default: 0] += 1
        }
        if (targetFlat.contains("huang") && rawFlat.contains("wang"))
            || (targetFlat.contains("wang") && rawFlat.contains("huang")) {
            counts["huang_wang", default: 0] += 1
        }
        return counts
    }

    /// 生成供 AI 写作助手与边打边译自动注入的「用户个人打字与用词习惯画像」上下文。
    public func personalHabitSystemPromptSuffix() -> String {
        let settings = LingxiSettings.load()
        guard PrivacyGate.allowsTypingHabitTracking(
            isFullAccess: true,
            isIncognito: settings.incognitoModeEnabled,
            isSecureField: false,
            isTypingStatsEnabled: settings.typingStatsEnabled,
            userLearningEnabled: settings.userLearningEnabled
        ) else { return "" }
        let p = currentProfile()
        var parts: [String] = []
        if !p.habitTags.isEmpty {
            parts.append("用户打字画像标签：\(p.habitTags.joined(separator: "、"))")
        }
        if p.domainAffinity.primaryDomain != "综合通用" {
            parts.append("常用词汇领域偏好：\(p.domainAffinity.primaryDomain)")
        }
        if !p.domainAffinity.topTerms.isEmpty {
            parts.append("个人高频习惯词汇：\(p.domainAffinity.topTerms.prefix(6).joined(separator: "、"))")
        }
        if p.avgWordLength >= 2.2 {
            parts.append("句式节奏偏好：习惯连贯长句表达")
        } else if p.totalWords >= 5 {
            parts.append("句式节奏偏好：习惯短促精炼表达")
        }
        guard !parts.isEmpty else { return "" }
        return "【灵犀打字习惯数据库画像】" + parts.joined(separator: "；") + "。请在生成或润色时自然贴合该用户的用词习惯与表达节奏。"
    }
}
