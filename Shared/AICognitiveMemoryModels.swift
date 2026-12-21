import Foundation

/// SQLite 认知记忆条目（AI 从打字习惯、自学习词库与对话交互中持续沉淀的「懂你」长期记忆）
struct CognitiveMemoryFact: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var category: String
    var memoryKey: String
    var content: String
    var confidence: Double
    var evidenceCount: Int
    var source: String // "local_auto" | "ai_llm" | "user_manual"
    var isPinned: Bool
    var updatedAt: Int

    var sourceDisplayName: String {
        switch source {
        case "ai_llm": return "大模型洞察"
        case "user_manual": return "手动补充"
        default: return "习惯引擎"
        }
    }

    init(
        id: String = UUID().uuidString,
        category: String,
        memoryKey: String,
        content: String,
        confidence: Double = 0.8,
        evidenceCount: Int = 1,
        source: String = "local_auto",
        isPinned: Bool = false,
        updatedAt: Int = Int(Date().timeIntervalSince1970)
    ) {
        self.id = id
        self.category = category
        self.memoryKey = memoryKey
        self.content = content
        self.confidence = min(1.0, max(0.1, confidence))
        self.evidenceCount = max(1, evidenceCount)
        self.source = source
        self.isPinned = isPinned
        self.updatedAt = updatedAt
    }
}

/// AI 自动操控打字功能的单条审计决策记录（支持透明追溯与一键撤回）
struct AutopilotDecisionRecord: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let settingKey: String
    let settingTitle: String
    let oldValue: String
    let newValue: String
    let reason: String
    let evidence: String
    let confidence: Double
    let source: String // "ai_llm" | "local_auto"
    let appliedAt: Int
    var reverted: Bool

    init(
        id: String = UUID().uuidString,
        settingKey: String,
        settingTitle: String,
        oldValue: String,
        newValue: String,
        reason: String,
        evidence: String,
        confidence: Double,
        source: String,
        appliedAt: Int = Int(Date().timeIntervalSince1970),
        reverted: Bool = false
    ) {
        self.id = id
        self.settingKey = settingKey
        self.settingTitle = settingTitle
        self.oldValue = oldValue
        self.newValue = newValue
        self.reason = reason
        self.evidence = evidence
        self.confidence = confidence
        self.source = source
        self.appliedAt = appliedAt
        self.reverted = reverted
    }
}

/// 词汇学习共鸣记录（同步追踪键盘自学习词、领域词频与高频口癖）
struct VocabLearningRecord: Identifiable, Codable, Equatable, Sendable {
    var id: String { word }
    let word: String
    let pinyin: String
    let domain: String
    let learnCount: Int
    let lastUsedAt: Int
}

/// 单次键盘输入习惯采样快照（仅聚合行为指标，不含敏感密码或隐私原文）
struct TypingObservationSample: Sendable {
    var charsCommitted: Int = 0
    var wordsCommitted: Int = 0
    var backspaceCount: Int = 0
    var typoFixHits: Int = 0
    var englishMixWords: Int = 0
    var digitMixCount: Int = 0
    var emojiPickCount: Int = 0
    var bracketPairCount: Int = 0
    var longDraftCount: Int = 0
    var vmodeToolCount: Int = 0
    var glideWordCount: Int = 0
    var traditionalCount: Int = 0
    var fuzzyConfusionKey: String = ""
    var fieldKind: String = "general"

    init(
        charsCommitted: Int = 0,
        wordsCommitted: Int = 0,
        backspaceCount: Int = 0,
        typoFixHits: Int = 0,
        englishMixWords: Int = 0,
        digitMixCount: Int = 0,
        emojiPickCount: Int = 0,
        bracketPairCount: Int = 0,
        longDraftCount: Int = 0,
        vmodeToolCount: Int = 0,
        glideWordCount: Int = 0,
        traditionalCount: Int = 0,
        fuzzyConfusionKey: String = "",
        fieldKind: String = "general"
    ) {
        self.charsCommitted = charsCommitted
        self.wordsCommitted = wordsCommitted
        self.backspaceCount = backspaceCount
        self.typoFixHits = typoFixHits
        self.englishMixWords = englishMixWords
        self.digitMixCount = digitMixCount
        self.emojiPickCount = emojiPickCount
        self.bracketPairCount = bracketPairCount
        self.longDraftCount = longDraftCount
        self.vmodeToolCount = vmodeToolCount
        self.glideWordCount = glideWordCount
        self.traditionalCount = traditionalCount
        self.fuzzyConfusionKey = fuzzyConfusionKey
        self.fieldKind = fieldKind
    }
}

/// Obsidian 风格原子记忆笔记所属目录（对标 Karpathy LLM Wiki / Zettelkasten 5 分区）
enum VaultNoteFolder: String, Codable, CaseIterable, Identifiable, Sendable {
    case index = "index"
    case wiki = "wiki"
    case persona = "persona"
    case habits = "habits"
    case inbox = "inbox"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .index: return "总览索引"
        case .wiki: return "常青知识"
        case .persona: return "人设偏好"
        case .habits: return "打字习惯"
        case .inbox: return "原始收件箱"
        }
    }

    var icon: String {
        switch self {
        case .index: return "map.fill"
        case .wiki: return "doc.text.fill"
        case .persona: return "person.crop.circle.fill"
        case .habits: return "keyboard"
        case .inbox: return "tray.and.arrow.down.fill"
        }
    }
}

/// Obsidian 风格原子记忆笔记（含 YAML Frontmatter 元数据、[[双向链接]] 正文与 Ebbinghaus 记忆强度）
struct ObsidianVaultNote: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let slug: String
    var title: String
    var folder: VaultNoteFolder
    var summary: String
    var bodyMarkdown: String
    var tags: [String]
    var strength: Double
    var recallCount: Int
    var source: String // "ai_llm" | "local_auto" | "user_manual" | "auto_reflect"
    var isPinned: Bool
    let createdAt: Int
    var updatedAt: Int
    var lastRecalledAt: Int

    var sourceDisplayName: String {
        switch source {
        case "ai_llm": return "API 深度提炼"
        case "auto_reflect": return "交互自学习"
        case "user_manual": return "手动笔记"
        default: return "本地习惯引擎"
        }
    }

    init(
        id: String = UUID().uuidString,
        slug: String? = nil,
        title: String,
        folder: VaultNoteFolder = .wiki,
        summary: String,
        bodyMarkdown: String,
        tags: [String] = [],
        strength: Double = 0.72,
        recallCount: Int = 0,
        source: String = "ai_llm",
        isPinned: Bool = false,
        createdAt: Int = Int(Date().timeIntervalSince1970),
        updatedAt: Int = Int(Date().timeIntervalSince1970),
        lastRecalledAt: Int = 0
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.slug = slug ?? AICognitiveMemoryDB.normalizeSlug(cleanTitle)
        self.title = cleanTitle
        self.folder = folder
        self.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bodyMarkdown = bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tags = tags
        self.strength = min(1.0, max(0.1, strength))
        self.recallCount = max(0, recallCount)
        self.source = source
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastRecalledAt = lastRecalledAt
    }
}

/// Obsidian 双向 [[Wikilink]] 知识图谱连边
struct VaultLinkEdge: Identifiable, Codable, Equatable, Sendable {
    var id: String { "\(fromSlug)->\(toSlug)" }
    let fromSlug: String
    let toSlug: String
    let relation: String // "related" | "causes" | "prefers" | "part_of" | "resolves"
    let weight: Double
    let updatedAt: Int
}

/// Obsidian `log.md` 追加式 AI 自学习演化日志
struct VaultEvolutionLogEntry: Identifiable, Codable, Equatable, Sendable {
    let id: Int
    let createdAt: Int
    let action: String
    let noteTitle: String
    let detail: String
    let source: String

    var actionDisplayName: String {
        switch action {
        case "distill": return "提炼笔记"
        case "link": return "建立双链"
        case "merge": return "融合去重"
        case "strengthen": return "记忆强化"
        case "autopilot_tune": return "功能调优"
        case "user_teach": return "手动录入"
        default: return "记忆演化"
        }
    }
}

struct TypingObservationWindow: Sendable {
    let lastID: Int64
    let chars: Int
    let backspaces: Int
}

/// 本地 SQLite 认知数据库汇总指标（供 UI 展示与 AI 托管决策使用）
struct CognitiveDBStats: Equatable, Sendable {
    let dbFileSizeBytes: Int64
    let totalObservations: Int
    let totalCharsObserved: Int
    let totalWordsObserved: Int
    let totalBackspaces: Int
    let totalTypoFixes: Int
    let totalEnglishWords: Int
    let totalDigitMix: Int
    let totalEmojiPicks: Int
    let totalBracketPairs: Int
    let totalLongDrafts: Int
    let totalVModeUses: Int
    let totalGlideWords: Int
    let memoryCount: Int
    let decisionCount: Int
    let activeDecisionCount: Int
    let vocabCount: Int
    let interactionCount: Int
    let vaultNoteCount: Int
    let vaultLinkCount: Int
    let vaultEvolutionCount: Int
    let fuzzyConfusionCounts: [String: Int]
    let nightSessionRatio: Double
    let lastAutopilotRunAt: Int
    let personaDigest: String

    var backspaceRate: Double {
        guard totalCharsObserved > 0 else { return 0 }
        return Double(totalBackspaces) / Double(max(1, totalCharsObserved))
    }

    var englishMixRatio: Double {
        guard totalWordsObserved > 0 else { return 0 }
        return Double(totalEnglishWords) / Double(max(1, totalWordsObserved))
    }

    var formattedSize: String {
        if dbFileSizeBytes < 1024 { return "\(dbFileSizeBytes) B" }
        let kb = Double(dbFileSizeBytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.2f MB", kb / 1024.0)
    }

    static let empty = CognitiveDBStats(
        dbFileSizeBytes: 0, totalObservations: 0, totalCharsObserved: 0, totalWordsObserved: 0,
        totalBackspaces: 0, totalTypoFixes: 0, totalEnglishWords: 0, totalDigitMix: 0,
        totalEmojiPicks: 0, totalBracketPairs: 0, totalLongDrafts: 0, totalVModeUses: 0,
        totalGlideWords: 0, memoryCount: 0, decisionCount: 0, activeDecisionCount: 0,
        vocabCount: 0, interactionCount: 0, vaultNoteCount: 0, vaultLinkCount: 0, vaultEvolutionCount: 0,
        fuzzyConfusionCounts: [:], nightSessionRatio: 0,
        lastAutopilotRunAt: 0, personaDigest: ""
    )
}
