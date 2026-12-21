import Foundation

/// 仅由用户手动录入；「假设」与已确认事实始终分开。
enum PersonalMemoryKind: String, Codable, CaseIterable, Identifiable {
    case preference, fact, project, hypothesis

    var id: String { rawValue }
    var title: String {
        switch self {
        case .preference: return "偏好"
        case .fact: return "事实"
        case .project: return "项目"
        case .hypothesis: return "假设"
        }
    }
}

struct PersonalMemoryItem: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var kind: PersonalMemoryKind
    var title: String
    var content: String
    var source: String
    var confirmed: Bool = false
    var includeInAI: Bool = false
    var updatedAt: Date = Date()
    var expiresAt: Date? = nil

    init(id: String = UUID().uuidString, kind: PersonalMemoryKind, title: String,
         content: String, source: String, confirmed: Bool = false,
         includeInAI: Bool = false, updatedAt: Date = Date(), expiresAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.content = content
        self.source = source
        self.confirmed = confirmed
        self.includeInAI = includeInAI
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
    }
}

/// Tracks unsaved inline edits independently from the profile-wide save snapshot.
enum PersonalUnderstandingDraftPolicy {
    static func hasChanges(
        draft: PersonalMemoryItem?,
        baseline: PersonalMemoryItem?,
        expiryEnabled: Bool,
        expiryDate: Date
    ) -> Bool {
        guard let draft else { return false }
        guard let baseline else { return true }
        guard draft == baseline else { return true }
        guard expiryEnabled == (baseline.expiresAt != nil) else { return true }
        return expiryEnabled && expiryDate != baseline.expiresAt
    }
}

struct PersonalUnderstandingProfile: Codable, Equatable {
    var schemaVersion: Int = 1
    var preferredName: String = ""
    var preferredStyle: String = ""
    var avoidPhrases: String = ""
    var personalizationEnabled: Bool = false
    var items: [PersonalMemoryItem] = []

    init() {}

    /// 是否包含任何用户填写或确认过的内容（用于决定是否随配置口令导出）。
    var hasContent: Bool {
        personalizationEnabled
            || !items.isEmpty
            || !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !preferredStyle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !avoidPhrases.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 可选的本机手动资料补充，不读取认知数据库，不学习、不调用 AI、不上传。
/// load 无缓存且不修复文件；失败返回默认资料，save 仍拒绝覆盖损坏/未知版本文件。
/// 明确 clear 可以删除这样的文件。deleteItem 只使用磁盘快照，不接受 UI 草稿。
enum PersonalUnderstandingStore {
    static let fileName = "lingxi_personal_understanding.json"
    static let maxFileBytes = 512 * 1024
    static let maxItems = 100
    static let maxNameCharacters = 80
    static let maxStyleCharacters = 600
    static let maxAvoidCharacters = 600
    static let maxTitleCharacters = 120
    static let maxContentCharacters = 1200
    static let maxSourceCharacters = 240
    static let maxContextCharacters = 3000
    static let maxContextItemCharacters = 600
    private static let lock = NSLock()

    private enum DiskState {
        case missing
        case valid(PersonalUnderstandingProfile)
        case unreadable
    }

    static func load() -> PersonalUnderstandingProfile {
        lock.lock()
        defer { lock.unlock() }
        let url = AppGroup.fileURL(fileName)
        var profile = PersonalUnderstandingProfile()
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { coordinatedURL in
            if case .valid(let stored) = read(at: coordinatedURL) { profile = stored }
        }
        return error == nil ? profile : PersonalUnderstandingProfile()
    }

    @discardableResult
    static func save(_ profile: PersonalUnderstandingProfile) -> Bool {
        // Local user-entered data does not require an AI key. Reuse the history privacy
        // action with isAIConfigured=true, as the other explicit local history stores do.
        guard canSave() else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard isValid(profile) else { return false }
        let url = AppGroup.fileURL(fileName)
        var saved = false
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { coordinatedURL in
            switch read(at: coordinatedURL) {
            case .unreadable: return
            case .missing, .valid: break
            }
            // Recheck current on-disk settings immediately before writing, not a cached UI value.
            guard canSave() else { return }
            saved = write(profile, to: coordinatedURL)
        }
        return error == nil && saved
    }

    @discardableResult
    static func deleteItem(id: String) -> Bool {
        guard validText(id, limit: 128, required: true),
              id == id.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        lock.lock()
        defer { lock.unlock() }
        let url = AppGroup.fileURL(fileName)
        var deleted = false
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { coordinatedURL in
            switch read(at: coordinatedURL) {
            case .missing: deleted = true
            case .unreadable: break
            case .valid(var stored):
                let originalCount = stored.items.count
                stored.items.removeAll { $0.id == id }
                // An idempotent deletion does not create a file or rewrite metadata.
                deleted = stored.items.count == originalCount || write(stored, to: coordinatedURL)
            }
        }
        return error == nil && deleted
    }

    @discardableResult
    static func clear() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let url = AppGroup.fileURL(fileName)
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { coordinatedURL in
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: coordinatedURL.path)
                let type = attributes[.type] as? FileAttributeType
                // Never recursively remove a directory in the filename's place. A symlink
                // is removed itself, not followed to another user's data.
                guard type == .typeRegular || type == .typeSymbolicLink else { return }
                try FileManager.default.removeItem(at: coordinatedURL)
            } catch {
                // A missing item is the idempotent success case; other failures leave it.
                _ = error
            }
        }
        // Success is defined by the resulting on-disk state, not by the coordinator's
        // error: an absent file (including a coordinator no-such-file error) is a
        // no-op success, while a refused directory or a failed removal stays false.
        return !isPresent(at: url)
    }

    /// Whether the profile path currently holds a regular file, symlink, or directory.
    /// A missing item is absent; any other lookup failure is treated as present so a
    /// failed removal is never reported as a successful clear.
    private static func isPresent(at url: URL) -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let type = attributes[.type] as? FileAttributeType
            return type == .typeRegular || type == .typeSymbolicLink || type == .typeDirectory
        } catch {
            return !isMissing(error)
        }
    }

    /// Pure, explicit context selection: the caller passes the current incognito state.
    /// No global/background context is appended. JSON quotes keep user text as visible data.
    static func context(for profile: PersonalUnderstandingProfile, now: Date = Date(),
                        isIncognito: Bool = false) -> String {
        guard profile.personalizationEnabled, !isIncognito, now.timeIntervalSince1970.isFinite,
              isValid(profile) else { return "" }
        var lines: [String] = []
        var characterCount = 0
        func append(_ line: String) {
            let addedCount = line.count + (lines.isEmpty ? 0 : 1)
            guard characterCount + addedCount <= maxContextCharacters else { return }
            lines.append(line)
            characterCount += addedCount
        }
        func addField(_ label: String, _ value: String, limit: Int) {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, let quoted = quote(bounded(clean, limit: limit)) else { return }
            append("\(label)：\(quoted)")
        }
        addField("用户填写的称呼", profile.preferredName, limit: maxNameCharacters)
        addField("用户填写的表达偏好", profile.preferredStyle, limit: 400)
        addField("用户填写的避免用语", profile.avoidPhrases, limit: 400)
        var selectedCount = 0
        for item in profile.items {
            guard selectedCount < 12, item.kind != .hypothesis,
                  item.confirmed, item.includeInAI,
                  item.expiresAt.map({ $0 > now }) ?? true else { continue }
            let source = item.source.trimmingCharacters(in: .whitespacesAndNewlines)
            let record = [
                "类型": item.kind.title,
                "标题": item.title,
                "内容": bounded(item.content, limit: maxContextItemCharacters),
                "来源": source.isEmpty ? "未填写来源" : source
            ]
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(record),
                  let json = String(data: data, encoding: .utf8) else { continue }
            let before = lines.count
            append("用户确认且允许参考的条目：\(json)")
            if lines.count > before { selectedCount += 1 }
        }
        return lines.joined(separator: "\n")
    }

    private static func canSave() -> Bool {
        PrivacyGate.enforce(.recordAIHistory, in: PrivacyContext(
            isFullAccess: true,
            isIncognito: LingxiSettings.load(force: true).incognitoModeEnabled,
            isAIConfigured: true
        ))
    }

    /// 供配置交接等外部入口在写入前先校验资料是否合法，避免部分应用后才失败。
    static func isValidProfile(_ profile: PersonalUnderstandingProfile) -> Bool {
        isValid(profile)
    }

    private static func read(at url: URL) -> DiskState {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber,
                  size.int64Value > 0, size.int64Value <= Int64(maxFileBytes) else { return .unreadable }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // Bound the read itself, even if another writer grows the file after stat.
            guard let data = try handle.read(upToCount: maxFileBytes + 1),
                  !data.isEmpty, data.count <= maxFileBytes,
                  hasKnownShape(data),
                  let profile = try? JSONDecoder().decode(PersonalUnderstandingProfile.self, from: data),
                  isValid(profile) else { return .unreadable }
            return .valid(profile)
        } catch {
            return isMissing(error) ? .missing : .unreadable
        }
    }

    /// Reject unknown fields too: an older app must not silently discard newer data
    /// even if its author forgot to bump schemaVersion. Optional expiry may be absent.
    private static func hasKnownShape(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == Set(["schemaVersion", "preferredName", "preferredStyle",
                                     "avoidPhrases", "personalizationEnabled", "items"]),
              let items = root["items"] as? [[String: Any]], items.count <= maxItems else { return false }
        let required: Set<String> = ["id", "kind", "title", "content", "source", "confirmed", "includeInAI", "updatedAt"]
        let allowed = required.union(["expiresAt"])
        return items.allSatisfy {
            let keys = Set($0.keys)
            return keys.isSuperset(of: required) && keys.isSubset(of: allowed)
        }
    }

    private static func isValid(_ profile: PersonalUnderstandingProfile) -> Bool {
        guard profile.schemaVersion == 1, profile.items.count <= maxItems,
              validText(profile.preferredName, limit: maxNameCharacters),
              validText(profile.preferredStyle, limit: maxStyleCharacters),
              validText(profile.avoidPhrases, limit: maxAvoidCharacters) else { return false }
        var identifiers = Set<String>()
        let entries = profile.items
        return entries.allSatisfy { item in
            validText(item.id, limit: 128, required: true) &&
                item.id == item.id.trimmingCharacters(in: .whitespacesAndNewlines) &&
                identifiers.insert(item.id).inserted &&
                validText(item.title, limit: maxTitleCharacters, required: true) &&
                validText(item.content, limit: maxContentCharacters, required: true) &&
                validText(item.source, limit: maxSourceCharacters) &&
                item.updatedAt.timeIntervalSince1970.isFinite &&
                (item.expiresAt.map { $0.timeIntervalSince1970.isFinite } ?? true)
        }
    }

    private static func validText(_ text: String, limit: Int, required: Bool = false) -> Bool {
        // A grapheme can contain arbitrarily many combining scalars. Bound bytes as well.
        guard text.utf8.count <= limit * 32, text.count <= limit,
              !required || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" && $0 != "\t"
              }) else { return false }
        return !containsCredential(text)
    }

    private static let credentialRegexes: [NSRegularExpression] = [
        #"(?i)(?:password|passwd|pwd|密码|口令|api[_ -]?key|access[_ -]?token|refresh[_ -]?token|secret[_ -]?key)\s*[:=：]\s*\S+"#,
        #"(?i)\bauthorization\s*[:=]\s*\S+"#,
        #"(?i)\bbearer\s+[a-z0-9._~+/\-]{8,}"#,
        #"\bsk-[A-Za-z0-9_-]{12,}"#,
        #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#,
        #"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#,
        #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#,
        #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
        #"(?i)https?://[^/\s:@]+:[^/\s@]+@"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Recognizable credential forms are not a personal-memory field. This does not
    /// inspect configuration/keychain or pretend to classify arbitrary private facts.
    private static func containsCredential(_ text: String) -> Bool {
        let upper = text.uppercased()
        if ["LXBRIDGE1:", "LXRECEIPT1:", "LXRECEIPT2:", "LXRL1:", "LXRL2:", "LXR2."].contains(where: { upper.contains($0) }) {
            return true
        }
        if upper.contains("-----BEGIN ") && upper.contains("PRIVATE KEY-----") { return true }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return credentialRegexes.contains { $0.firstMatch(in: text, options: [], range: range) != nil }
    }

    private static func write(_ profile: PersonalUnderstandingProfile, to url: URL) -> Bool {
        guard isValid(profile) else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(profile), data.count <= maxFileBytes else { return false }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    private static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }

    private static func bounded(_ text: String, limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    private static func quote(_ text: String) -> String? {
        guard let data = try? JSONEncoder().encode(text) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
