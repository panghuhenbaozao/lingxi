import Foundation

struct WritingProject: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
}

struct ProjectMaterial: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var text: String
    var projectID: UUID
    var allowsAI = false
}

struct WritingDraft: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var text: String
    var projectID: UUID? = nil
    var revision = 0
    var updatedAt = Date()
    var previousTexts: [String]? = nil
}

struct WritingReviewProposal: Equatable {
    let draftID: UUID
    let revision: Int
    let original: String
    let output: String

    init(draft: WritingDraft, output: String) {
        draftID = draft.id
        revision = draft.revision
        original = draft.text
        self.output = output
    }

    func canApply(to draft: WritingDraft) -> Bool {
        draft.id == draftID && draft.revision == revision && draft.text == original &&
            !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct TranslationTerm: Codable, Identifiable, Equatable {
    var id = UUID()
    var source: String
    var target: String
    var targetLanguage: String
    var projectID: UUID? = nil
    var isEnabled = true

    static let languages = ["zh", "en", "ja", "ko", "fr", "de", "es", "ru"]

    static func matches(in text: String, targetLanguage: String, projectID: UUID?, terms: [Self]) -> [Self] {
        var seen = Set<String>()
        let eligible = terms.filter {
            $0.isEnabled && $0.targetLanguage == targetLanguage &&
                ($0.projectID == nil || $0.projectID == projectID)
        }.sorted {
            if ($0.projectID != nil) != ($1.projectID != nil) { return $0.projectID != nil }
            if $0.source.count != $1.source.count { return $0.source.count > $1.source.count }
            return $0.id.uuidString < $1.id.uuidString
        }
        return Array(eligible.filter { term in
            let source = term.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty else { return false }
            // 先用 O(n) 忽略大小写子串快速过滤，非 ASCII 术语直接命中（零正则编译）；
            // ASCII 词项命中子串后再校验词边界，避免短词误命中长词内部。
            guard text.range(of: source, options: .caseInsensitive) != nil else { return false }
            let asciiWord = source.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
            if asciiWord {
                let escaped = NSRegularExpression.escapedPattern(for: source)
                let pattern = "(?<![A-Za-z0-9_])" + escaped + "(?![A-Za-z0-9_])"
                guard text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
            }
            return seen.insert(source.lowercased()).inserted
        }.prefix(40))
    }

    static func translationPrompt(text: String, terms: [Self]) throws -> String {
        struct Pair: Encodable { let source: String; let target: String }
        struct Input: Encodable { let text: String; let glossary: [Pair] }
        let data = try JSONEncoder().encode(Input(text: text, glossary: terms.map { Pair(source: $0.source, target: $0.target) }))
        guard let json = String(data: data, encoding: .utf8) else { throw WritingLibraryError.invalidData }
        return json
    }
}

enum WritingLibraryError: LocalizedError {
    case invalidData, unsupportedVersion, conflict, missingDraft

    var errorDescription: String? {
        switch self {
        case .invalidData: return "资料格式、长度或项目引用无效，未修改本地资料。"
        case .unsupportedVersion: return "资料版本不兼容，请先更新灵犀。"
        case .conflict: return "本地资料已变化，未覆盖。请重新打开或重新预览导入。"
        case .missingDraft: return "文稿已被删除，未重新创建。可将当前正文复制保存。"
        }
    }
}

struct WritingLibrary: Codable, Equatable {
    static let fileName = "lingxi_writing_library.json"
    static let maxBytes = 8 * 1024 * 1024
    static let maxTextChars = 40_000
    var schemaVersion = 1
    var generation = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    var projects: [WritingProject] = []
    var materials: [ProjectMaterial] = []
    var drafts: [WritingDraft] = []
    var terms: [TranslationTerm] = []

    func validate() throws {
        guard schemaVersion == 1 else { throw WritingLibraryError.unsupportedVersion }
        func validText(_ value: String, max: Int, allowEmpty: Bool = false) -> Bool {
            value.count <= max && (allowEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) &&
                !value.contains(SideloadConfigBridge.tokenPrefix) && !value.contains(KeyboardConfigTransfer.receiptPrefix)
        }
        let projectIDs = Set(projects.map(\.id))
        guard projects.count <= 100, materials.count <= 500, drafts.count <= 200, terms.count <= 2000,
              projectIDs.count == projects.count,
              Set(materials.map(\.id)).count == materials.count,
              Set(drafts.map(\.id)).count == drafts.count,
              Set(terms.map(\.id)).count == terms.count,
              projects.allSatisfy({ validText($0.title, max: 120) }),
              materials.allSatisfy({ projectIDs.contains($0.projectID) && validText($0.title, max: 120) && validText($0.text, max: Self.maxTextChars) }),
              drafts.allSatisfy({ ($0.projectID == nil || projectIDs.contains($0.projectID!)) && $0.revision >= 0 && $0.revision < Int.max && $0.updatedAt.timeIntervalSince1970.isFinite && validText($0.title, max: 120) && validText($0.text, max: Self.maxTextChars, allowEmpty: true) }),
              drafts.allSatisfy({ ($0.previousTexts ?? []).count <= 5 && ($0.previousTexts ?? []).allSatisfy { validText($0, max: Self.maxTextChars, allowEmpty: true) } }),
              terms.allSatisfy({ ($0.projectID == nil || projectIDs.contains($0.projectID!)) && Self.validTerm($0) }) else {
            throw WritingLibraryError.invalidData
        }
    }

    private static func validTerm(_ term: TranslationTerm) -> Bool {
        [term.source, term.target].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 160 &&
                !$0.contains(SideloadConfigBridge.tokenPrefix) && !$0.contains(KeyboardConfigTransfer.receiptPrefix)
        } && TranslationTerm.languages.contains(term.targetLanguage)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxBytes else { throw WritingLibraryError.invalidData }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        return value
    }

    func reviewMaterials(projectID: UUID?) -> [ProjectMaterial] {
        guard let projectID else { return [] }
        return Array(materials.filter { $0.projectID == projectID && $0.allowsAI }.prefix(4)).map {
            var limited = $0
            limited.text = String(limited.text.prefix(1600))
            return limited
        }
    }

    struct MergePreview {
        let library: WritingLibrary
        let additions: Int
        let conflicts: Int
    }

    /// Same-ID conflicts keep local data, including project membership. No timestamp-based overwrite.
    func merging(_ incoming: Self) throws -> MergePreview {
        try validate()
        try incoming.validate()
        var merged = self
        var additions = 0
        var conflicts = 0
        func merge<T: Identifiable & Equatable>(_ local: [T], _ remote: [T]) -> [T] {
            var result = local
            for item in remote {
                if let existing = local.first(where: { $0.id == item.id }) {
                    if existing != item { conflicts += 1 }
                } else {
                    result.append(item)
                    additions += 1
                }
            }
            return result
        }
        merged.projects = merge(projects, incoming.projects)
        merged.materials = merge(materials, incoming.materials).map { material in
            guard !materials.contains(where: { $0.id == material.id }) else { return material }
            var imported = material
            imported.allowsAI = false
            return imported
        }
        merged.drafts = merge(drafts, incoming.drafts)
        merged.terms = merge(terms, incoming.terms)
        try merged.validate()
        return MergePreview(library: merged, additions: additions, conflicts: conflicts)
    }
}

final class WritingLibraryStore {
    static let shared = WritingLibraryStore()
    private static let lock = NSLock()
    private let url: URL

    init(url: URL = AppGroup.fileURL(WritingLibrary.fileName)) { self.url = url }

    private func read() throws -> WritingLibrary {
        guard FileManager.default.fileExists(atPath: url.path) else { return WritingLibrary() }
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= WritingLibrary.maxBytes else { throw WritingLibraryError.invalidData }
        return try WritingLibrary.decode(Data(contentsOf: url))
    }

    func load() throws -> WritingLibrary {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try read()
    }

    @discardableResult
    func update(expectedGeneration: UUID? = nil, _ edit: (inout WritingLibrary) throws -> Void) throws -> WritingLibrary {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var library = try read()
        if let expectedGeneration, library.generation != expectedGeneration { throw WritingLibraryError.conflict }
        try edit(&library)
        try library.validate()
        library.generation = UUID()
        let data = try JSONEncoder().encode(library)
        guard data.count <= WritingLibrary.maxBytes else { throw WritingLibraryError.invalidData }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return library
    }

    func saveDraft(_ draft: WritingDraft, expectedRevision: Int, expectedDraft: WritingDraft? = nil) throws -> WritingDraft {
        var saved = draft
        try update { library in
            guard let index = library.drafts.firstIndex(where: { $0.id == draft.id }) else { throw WritingLibraryError.missingDraft }
            guard library.drafts[index].revision == expectedRevision else { throw WritingLibraryError.conflict }
            if let expectedDraft, library.drafts[index] != expectedDraft { throw WritingLibraryError.conflict }
            saved.revision = expectedRevision + 1
            saved.updatedAt = Date()
            library.drafts[index] = saved
        }
        return saved
    }
}

struct WritingSearchEntry: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case draft = "文稿", material = "项目资料", term = "术语", phrase = "短语"
        case card = "知识卡", template = "模板", history = "AI 结果", clipboard = "剪贴板"
    }
    let id: String
    let kind: Kind
    let title: String
    let text: String
    var recordID: String = ""

    static func search(_ query: String, in entries: [Self]) -> [Self] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return entries.filter { entry in
            let haystack = (entry.title + "\n" + entry.text).lowercased()
            guard !haystack.contains(SideloadConfigBridge.tokenPrefix.lowercased()), !haystack.contains(KeyboardConfigTransfer.receiptPrefix.lowercased()) else { return false }
            return words.allSatisfy { haystack.contains($0) }
        }.sorted { a, b in
            let left = !query.isEmpty && a.title.localizedCaseInsensitiveContains(query)
            let right = !query.isEmpty && b.title.localizedCaseInsensitiveContains(query)
            if left != right { return left }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }
}
