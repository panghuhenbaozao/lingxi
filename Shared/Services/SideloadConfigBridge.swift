import Compression
import Foundation
import ImageIO

/// 个人签名下的配置交接：优先共享容器；容器不可用时支持不登录、不联网的本机粘贴传递。
/// 口令含配置及可能的密钥，使用 ConcealedPasteboard 仅本机、限时保存，不能进入正文或 AI 提示词。
/// 已配对云端的用户仍可主动使用加密云同步；复制本机配置不会等待网络。
public enum SideloadConfigBridge {
    public static let tokenPrefix = "LXBRIDGE1:"
    static let pasteboardType = "com.lingxi.configuration-transfer"
    static let maxDecodedBytes = 4 * 1024 * 1024
    static let maxTokenBytes = 6 * 1024 * 1024
    private static let stateFileName = "lingxi_sideload_bridge.json"
    private(set) static var lastImportErrorMessage: String?

    public struct PairingPayload: Codable, Equatable {
        public let schemaVersion: Int?
        public let transferID: UUID?
        public let createdAt: Date?
        public let expiresAt: Date?
        public let quickPhrasesJSON: Data?
        public let backgroundImageData: Data?
        public let serverBaseURL: String
        public let userID: String
        public let username: String
        public let email: String
        public let apiKey: String
        public let e2eeSalt: String
        /// 本机剪贴板直传快照（仅在同机主 App → 键盘扩展间一次性中转，不经服务器明文传输）
        public let aiConfigJSON: Data?
        public let themeJSON: Data?
        public let settingsJSON: Data?
        /// 免费侧载无 App Group 时的跨沙盒核心资料快照：个人速填名片、自定义短语与 Obsidian 个人记忆笔记
        public let personalCardsJSON: Data?
        public let customWordsJSON: Data?
        public let vaultNotesJSON: Data?
        public let confirmedPronunciationsJSON: Data?
        /// 本机手动填写的「个人理解与偏好」快照（含称呼/表达偏好/避免用语/已确认条目）。
        public let personalUnderstandingJSON: Data?

        public init(
            serverBaseURL: String,
            userID: String,
            username: String,
            email: String,
            apiKey: String,
            e2eeSalt: String,
            aiConfigJSON: Data? = nil,
            themeJSON: Data? = nil,
            settingsJSON: Data? = nil,
            personalCardsJSON: Data? = nil,
            customWordsJSON: Data? = nil,
            vaultNotesJSON: Data? = nil,
            confirmedPronunciationsJSON: Data? = nil,
            quickPhrasesJSON: Data? = nil,
            backgroundImageData: Data? = nil,
            schemaVersion: Int? = nil,
            transferID: UUID? = nil,
            createdAt: Date? = nil,
            expiresAt: Date? = nil,
            personalUnderstandingJSON: Data? = nil
        ) {
            self.schemaVersion = schemaVersion
            self.transferID = transferID
            self.createdAt = createdAt
            self.expiresAt = expiresAt
            self.quickPhrasesJSON = quickPhrasesJSON
            self.backgroundImageData = backgroundImageData
            self.serverBaseURL = serverBaseURL
            self.userID = userID
            self.username = username
            self.email = email
            self.apiKey = apiKey
            self.e2eeSalt = e2eeSalt
            self.aiConfigJSON = aiConfigJSON
            self.themeJSON = themeJSON
            self.settingsJSON = settingsJSON
            self.personalCardsJSON = personalCardsJSON
            self.customWordsJSON = customWordsJSON
            self.vaultNotesJSON = vaultNotesJSON
            self.confirmedPronunciationsJSON = confirmedPronunciationsJSON
            self.personalUnderstandingJSON = personalUnderstandingJSON
        }
    }

    public struct BridgeState: Codable, Equatable {
        public var isPaired: Bool = false
        public var lastSyncedAt: Date?
        public var lastSummary: String = ""
        var receipt: KeyboardConfigTransfer.Receipt?
    }

    public static func loadState() -> BridgeState {
        AppGroup.readJSON(BridgeState.self, from: stateFileName) ?? BridgeState()
    }

    private static func saveState(_ state: BridgeState) {
        _ = AppGroup.writeJSON(state, to: stateFileName, protected: true)
    }

    public static var isPairedInThisProcess: Bool {
        loadState().isPaired && CloudBackendClient.shared.isRealCloudAuthenticated
    }

    /// 主 App 生成供键盘一键认领的加密云同步 + 本机 AI/外观/设置直传配对串（含云端凭证时同时打通持续云同步）。
    public static func exportPairingTokenFromMainApp() -> String? {
        guard CloudBackendClient.shared.isRealCloudAuthenticated,
              let apiKey = CloudCredentialStore.loadAPIKey(),
              !apiKey.isEmpty else {
            return nil
        }
        let cfg = CloudBackendConfig.load()
        guard !cfg.userID.isEmpty else { return nil }
        return encodePairingToken(
            serverBaseURL: cfg.normalizedBaseURL,
            userID: cfg.userID,
            username: cfg.username,
            email: cfg.email,
            apiKey: apiKey,
            e2eeSalt: cfg.e2eeSalt,
            includeLocalSnapshots: true
        )
    }

    /// 即使未登录云端，也支持将主 App 的 AI 密钥/模型 + 外观 + 设置打包为同机一次性直传口令（供免费侧载键盘零门槛同步 AI）。
    public static func exportLocalConfigHandoffTokenFromMainApp() -> String? {
        if let full = exportPairingTokenFromMainApp() {
            return full
        }
        return encodePairingToken(
            serverBaseURL: "",
            userID: "",
            username: "",
            email: "",
            apiKey: "",
            e2eeSalt: "",
            includeLocalSnapshots: true
        )
    }

    private static func encodePairingToken(
        serverBaseURL: String,
        userID: String,
        username: String,
        email: String,
        apiKey: String,
        e2eeSalt: String,
        includeLocalSnapshots: Bool
    ) -> String? {
        var aiData: Data?
        var themeData: Data?
        var settingsData: Data?
        var cardsData: Data?
        var customWordsData: Data?
        var vaultNotesData: Data?
        var pronunciationData: Data?
        var personalUnderstandingData: Data?
        var quickPhrasesData: Data?
        var backgroundData: Data?
        if includeLocalSnapshots {
            let encoder = JSONEncoder()
            var aiSnap = AIConfig.load()
            // 键盘需要全部 AI 服务才能切换；拉取到的模型列表体积大，不放进口令
            aiSnap.fetchedModels = []
            aiSnap.profiles = aiSnap.profiles.map { service in
                var trimmed = service
                trimmed.fetchedModels = []
                return trimmed
            }
            aiData = try? encoder.encode(aiSnap)
            themeData = try? encoder.encode(ThemeCustomization.load(force: true))
            settingsData = try? encoder.encode(LingxiSettings.load(force: true))

            let cards = PersonalFillCardStore.load()
            cardsData = try? encoder.encode(cards)
            let cWords = CustomWordStore.load(force: true)
            customWordsData = try? encoder.encode(cWords)
            let pronunciations = exportablePronunciations()
            pronunciationData = try? encoder.encode(pronunciations)
            let understanding = PersonalUnderstandingStore.load()
            if understanding.hasContent {
                personalUnderstandingData = try? encoder.encode(understanding)
            }
            quickPhrasesData = try? encoder.encode(QuickPhraseStore.load())
            if let imageURL = ThemeCustomization.load(force: true).customBackgroundURL {
                guard let imageData = try? Data(contentsOf: imageURL), imageData.count <= 2 * 1024 * 1024 else { return nil }
                backgroundData = imageData
            }
            let vaultNotes = AICognitiveMemoryDB.shared.fetchVaultNotes(limit: 40)
            if !vaultNotes.isEmpty {
                guard let encodedNotes = try? encoder.encode(vaultNotes) else { return nil }
                vaultNotesData = encodedNotes
            }
            guard aiData != nil, themeData != nil, settingsData != nil,
                  cardsData != nil, customWordsData != nil, pronunciationData != nil, quickPhrasesData != nil else { return nil }
        }
        let createdAt = Date()
        let payload = PairingPayload(
            serverBaseURL: serverBaseURL,
            userID: userID,
            username: username,
            email: email,
            apiKey: apiKey,
            e2eeSalt: e2eeSalt,
            aiConfigJSON: aiData,
            themeJSON: themeData,
            settingsJSON: settingsData,
            personalCardsJSON: cardsData,
            customWordsJSON: customWordsData,
            vaultNotesJSON: vaultNotesData,
            confirmedPronunciationsJSON: pronunciationData,
            quickPhrasesJSON: quickPhrasesData,
            backgroundImageData: backgroundData,
            schemaVersion: 2,
            transferID: UUID(),
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(KeyboardConfigTransfer.lifetime),
            personalUnderstandingJSON: personalUnderstandingData
        )
        guard let rawJSON = try? JSONEncoder().encode(payload), rawJSON.count <= maxDecodedBytes else { return nil }
        // 超 2KB 时启用苹果原生零依赖 LZFSE 压缩（带 4 字节 LZFS 魔数），使携带 40 篇 Obsidian 笔记与名片的口令依旧短小轻快
        let wireData: Data
        if rawJSON.count > 2048,
           let compressed = try? (rawJSON as NSData).compressed(using: .lzfse) as Data,
           compressed.count + 4 < rawJSON.count {
            var framed = Data("LZFS".utf8)
            framed.append(compressed)
            wireData = framed
        } else {
            wireData = rawJSON
        }
        let b64u = wireData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return tokenPrefix + b64u
    }

    /// 本机确认读音快照（置顶且拼音合法，最多 512 条），供口令导出与配置指纹共用。
    /// 先取全量再过滤置顶/合法，避免非置顶学习词把低频置顶读音挤出 512 上限。
    static func exportablePronunciations() -> [ConfirmedPronunciation] {
        Array(UserLexicon().allEntries(limit: -1).filter {
            $0.isPinned && LexiconTSVParser.normalizedPersonalPinyin(word: $0.word, pinyin: $0.py) == $0.py
        }.prefix(512)).map { ConfirmedPronunciation(word: $0.word, pinyin: $0.py) }
    }

    /// 配置交接指纹使用的本机快照摘要：与口令实际携带的有界笔记 / 确认读音 / 个人理解保持一致，
    /// 不再把整个 SQLite/WAL 文件或临时交接文件算进指纹。
    static func localSnapshotFingerprintData() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        if let notes = try? encoder.encode(AICognitiveMemoryDB.shared.fetchVaultNotes(limit: 40)) {
            data.append(notes)
        }
        data.append(0)
        if let pronunciations = try? encoder.encode(exportablePronunciations()) {
            data.append(pronunciations)
        }
        data.append(0)
        if let understanding = try? encoder.encode(PersonalUnderstandingStore.load()) {
            data.append(understanding)
        }
        return data
    }

    /// 主 App 生成一次性本机传递口令，同时记录批次，只有键盘回执后才显示已生效。
    public static func exportLocalTransferToken() -> (token: String, transferID: UUID)? {
        guard let token = exportLocalConfigHandoffTokenFromMainApp(),
              token.utf8.count <= maxTokenBytes,
              let payload = decodePayload(token), let transferID = payload.transferID,
              let createdAt = payload.createdAt, let expiresAt = payload.expiresAt,
              KeyboardConfigTransfer.begin(id: transferID, createdAt: createdAt, expiresAt: expiresAt) else { return nil }
        return (token, transferID)
    }


    /// 新版本口令带着 App 的完整服务列表：键盘以 App 为准，同 id 服务保留已拉取的模型列表。
    /// 旧版本口令先整理成服务，再按 id 合并，不删除键盘已有的服务。
    static func mergeIncomingAI(_ incoming: AIConfig, existing: AIConfig) -> AIConfig {
        var result = incoming
        let isFullServiceList = incoming.servicesSchemaVersion >= AIConfig.currentServicesSchemaVersion
        if !isFullServiceList { result.migrateServicesIfNeeded() }
        let existingByID = Dictionary(existing.profiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if isFullServiceList {
            result.profiles = result.profiles.map { service in
                guard service.fetchedModels.isEmpty, let cached = existingByID[service.id],
                      cached.provider == service.provider, cached.baseURL == service.baseURL,
                      cached.apiKeys == service.apiKeys, cached.customHeaders == service.customHeaders else { return service }
                var restored = service
                restored.fetchedModels = cached.fetchedModels
                return restored
            }
        } else {
            let incomingIDs = Set(result.profiles.map(\.id))
            result.profiles += existing.profiles.filter { !incomingIDs.contains($0.id) }
        }
        // 工作副本也必须来自认证身份匹配的服务缓存，不能仅按协议和 URL 借用另一把 Key 的模型列表。
        if let current = result.activeService { result.activateProfile(current) }
        return result
    }

    private static func decodePayload(_ rawText: String) -> PairingPayload? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(tokenPrefix), trimmed.utf8.count <= maxTokenBytes else { return nil }
        var b64 = String(trimmed.dropFirst(tokenPrefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let rawWire = Data(base64Encoded: b64), rawWire.count <= maxDecodedBytes else { return nil }
        let jsonData: Data
        if rawWire.count > 4 && rawWire.prefix(4) == Data("LZFS".utf8) {
            guard let decompressed = decompressLZFSE(rawWire, offset: 4, maxBytes: maxDecodedBytes) else {
                return nil
            }
            jsonData = decompressed
        } else {
            jsonData = rawWire
        }
        return try? JSONDecoder().decode(PairingPayload.self, from: jsonData)
    }

    /// 64 KB 流式 LZFSE 解压，避免在键盘扩展里为小口令无条件预分配 4 MB 连续缓冲区并二次拷贝。
    private static func decompressLZFSE(_ rawWire: Data, offset: Int, maxBytes: Int) -> Data? {
        let compressedCount = rawWire.count - offset
        guard compressedCount > 0 else { return nil }
        return rawWire.withUnsafeBytes { rawBuf -> Data? in
            guard let basePtr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            defer { dummyDst.deallocate() }
            var stream = compression_stream(
                dst_ptr: dummyDst, dst_size: 0,
                src_ptr: basePtr.advanced(by: offset), src_size: 0,
                state: nil
            )
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZFSE) == COMPRESSION_STATUS_OK else {
                return nil
            }
            defer { compression_stream_destroy(&stream) }

            // libcompression 的 compression_stream_init 会重置 src_ptr/src_size，必须在初始化成功后再绑定输入缓冲区。
            stream.src_ptr = basePtr.advanced(by: offset)
            stream.src_size = compressedCount

            let chunkSize = 64 * 1024
            let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
            defer { chunk.deallocate() }

            var output = Data()
            while true {
                stream.dst_ptr = chunk
                stream.dst_size = chunkSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > maxBytes { return nil }
                    output.append(chunk, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    return output.isEmpty ? nil : output
                }
                if status != COMPRESSION_STATUS_OK || (produced == 0 && stream.src_size == 0) {
                    return nil
                }
            }
        }
    }

    static func isValidBackground(_ data: Data) -> Bool {
        guard data.count <= 2 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return false }
        let w = width.intValue
        let h = height.intValue
        return w > 0 && h > 0 && w <= 4096 && h <= 4096 && w * h <= 4_194_304
    }

    /// 键盘端解析并落地主 App 复制过来的配对串；拒绝过期、未来版本和超大输入。
    @discardableResult
    public static func importPairingToken(_ rawText: String) -> Bool {
        lastImportErrorMessage = nil
        guard let payload = decodePayload(rawText) else {
            lastImportErrorMessage = "配置口令损坏或体积过大，请回到 App 重新复制。"
            return false
        }
        let now = Date()
        if let version = payload.schemaVersion {
            guard version == 2, let id = payload.transferID,
                  let createdAt = payload.createdAt, let expiresAt = payload.expiresAt,
                  createdAt <= now.addingTimeInterval(5), expiresAt >= now,
                  expiresAt > createdAt, expiresAt.timeIntervalSince(createdAt) <= 95 else {
                lastImportErrorMessage = "配置已过期或版本不兼容，请回到 App 重新复制。"
                return false
            }
            if loadState().receipt?.transferID == id { return true }
        }
        let decoder = JSONDecoder()
        let incomingAI = payload.aiConfigJSON.flatMap { try? decoder.decode(AIConfig.self, from: $0) }
        let incomingSettings = payload.settingsJSON.flatMap { try? decoder.decode(LingxiSettings.self, from: $0) }
        let incomingTheme = payload.themeJSON.flatMap { try? decoder.decode(ThemeCustomization.self, from: $0) }
        let incomingCards = payload.personalCardsJSON.flatMap { try? decoder.decode([PersonalFillCard].self, from: $0) }
        let incomingWords = payload.customWordsJSON.flatMap { try? decoder.decode([CustomWordEntry].self, from: $0) }
        let incomingPhrases = payload.quickPhrasesJSON.flatMap { try? decoder.decode([QuickPhrase].self, from: $0) }
        let incomingNotes = payload.vaultNotesJSON.flatMap { try? decoder.decode([ObsidianVaultNote].self, from: $0) }
        let incomingPronunciations = payload.confirmedPronunciationsJSON.flatMap {
            try? decoder.decode([ConfirmedPronunciation].self, from: $0)
        }
        let incomingUnderstanding = payload.personalUnderstandingJSON.flatMap {
            try? decoder.decode(PersonalUnderstandingProfile.self, from: $0)
        }
        guard (payload.aiConfigJSON == nil || incomingAI != nil),
              (payload.settingsJSON == nil || incomingSettings != nil),
              (payload.themeJSON == nil || incomingTheme != nil),
              (payload.personalCardsJSON == nil || incomingCards != nil),
              (payload.customWordsJSON == nil || incomingWords != nil),
              (payload.quickPhrasesJSON == nil || incomingPhrases != nil),
              (payload.vaultNotesJSON == nil || incomingNotes != nil),
              (payload.personalUnderstandingJSON == nil || (incomingUnderstanding.map {
                  PersonalUnderstandingStore.isValidProfile($0)
              } ?? false)),
              (payload.confirmedPronunciationsJSON == nil || (incomingPronunciations.map {
                  $0.count <= 512 && $0.allSatisfy { LexiconTSVParser.normalizedPersonalPinyin(word: $0.word, pinyin: $0.pinyin) == $0.pinyin }
              } ?? false)),
              (payload.backgroundImageData.map { isValidBackground($0) } ?? true) else {
            lastImportErrorMessage = "配置中有无法读取的资料，未导入；请更新 App 后重新复制。"
            return false
        }

        let hasCloudCreds = !payload.apiKey.isEmpty && !payload.userID.isEmpty
        var importedParts: [String] = []
        var failedParts: [String] = []

        if hasCloudCreds {
            CloudCredentialStore.saveAPIKey(payload.apiKey)
            var cfg = CloudBackendConfig.load()
            cfg.serverBaseURL = payload.serverBaseURL
            cfg.userID = payload.userID
            cfg.username = payload.username
            cfg.email = payload.email
            cfg.e2eeSalt = payload.e2eeSalt
            cfg.apiKeyPrefix = String(payload.apiKey.prefix(14)) + "..."
            cfg.isLocalOnlyAccount = false
            let configSaved = cfg.save()

            var relay = ClipboardRelayConfig.load()
            relay.syncTransportMode = .e2eeCloud
            let relaySaved = relay.save()
            if configSaved && relaySaved && CloudCredentialStore.loadAPIKey() == payload.apiKey {
                importedParts.append("云端桥接")
            } else {
                failedParts.append("云端桥接")
            }
        }

        if let incomingAI {
            let merged = mergeIncomingAI(incomingAI, existing: AIConfig.load())
            if merged.save() { importedParts.append("AI配置") } else { failedParts.append("AI配置") }
        }
        if var incomingTheme {
            var imageReady = true
            if let data = payload.backgroundImageData {
                do {
                    try data.write(
                        to: AppGroup.fileURL(ThemeCustomization.customBackgroundImageName),
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                    )
                    incomingTheme.customBackgroundFileName = ThemeCustomization.customBackgroundImageName
                } catch {
                    imageReady = false
                    failedParts.append("背景图片")
                }
            } else {
                incomingTheme.customBackgroundFileName = nil
            }
            if imageReady && incomingTheme.save() { importedParts.append("外观") }
            else if imageReady { failedParts.append("外观") }
        }
        if let incomingCards {
            var merged = PersonalFillCardStore.load()
            for card in incomingCards {
                if let idx = merged.firstIndex(where: { $0.id == card.id }) {
                    merged[idx] = card
                } else {
                    merged.insert(card, at: 0)
                }
            }
            if PersonalFillCardStore.save(merged) { importedParts.append("名片(\(incomingCards.count))") }
            else { failedParts.append("名片") }
        }
        if let incomingWords {
            var merged = CustomWordStore.load(force: true)
            var seen = Set(merged.map { "\($0.code)|\($0.word)" })
            for item in incomingWords where seen.insert("\(item.code)|\(item.word)").inserted {
                merged.append(item)
            }
            if CustomWordStore.save(merged) { importedParts.append("短语(\(incomingWords.count))") }
            else { failedParts.append("短语") }
        }
        if let incomingPhrases {
            var merged = QuickPhraseStore.load()
            for phrase in incomingPhrases {
                if let index = merged.firstIndex(where: { $0.id == phrase.id }) { merged[index] = phrase }
                else { merged.append(phrase) }
            }
            if QuickPhraseStore.save(merged) { importedParts.append("常用语(\(incomingPhrases.count))") }
            else { failedParts.append("常用语") }
        }
        // 先于 incomingSettings（可能包含 incognitoModeEnabled = true）导入读音与笔记，避免中途落盘无痕开关导致后续写入全部被门禁拒绝
        if let incomingPronunciations, !incomingPronunciations.isEmpty {
            let lexicon = UserLexicon()
            let saved = incomingPronunciations.map { lexicon.savePersonalPronunciation(word: $0.word, py: $0.pinyin) }
            if saved.allSatisfy({ $0 }) { importedParts.append("专用读音(\(saved.count))") }
            else { failedParts.append("专用读音") }
        }
        if let incomingNotes, !incomingNotes.isEmpty {
            let db = AICognitiveMemoryDB.shared
            var notesSaved = true
            for note in incomingNotes {
                db.upsertVaultNote(note)
                let stored = db.fetchVaultNote(slug: note.slug)
                if stored?.bodyMarkdown != note.bodyMarkdown { notesSaved = false }
            }
            db.appendEvolutionLog(
                action: "strengthen",
                noteTitle: "侧载桥接同步",
                detail: "从主 App 同步 \(incomingNotes.count) 篇 Obsidian 记忆笔记至键盘端",
                source: "sideload_bridge"
            )
            if notesSaved { importedParts.append("记忆库(\(incomingNotes.count))") }
            else { failedParts.append("记忆库") }
        }
        if let incomingUnderstanding, incomingUnderstanding.hasContent {
            // 合并键盘端已有条目（按 id 去重，主 App 为准），避免覆盖键盘侧新增内容。
            let existing = PersonalUnderstandingStore.load()
            var merged = incomingUnderstanding
            let incomingIDs = Set(incomingUnderstanding.items.map(\.id))
            let localOnly = existing.items.filter { !incomingIDs.contains($0.id) }
            if !localOnly.isEmpty {
                merged.items = Array((incomingUnderstanding.items + localOnly).prefix(PersonalUnderstandingStore.maxItems))
            }
            if PersonalUnderstandingStore.save(merged) { importedParts.append("个人理解") }
            else { failedParts.append("个人理解") }
        }
        if let incomingSettings {
            if incomingSettings.save() {
                importedParts.append("设置")
                // 仅在设置成功保存后同步执行清除时间点，避免部分失败后不可逆清库
                if let cutoff = incomingSettings.typingStatsClearedBefore {
                    TypingStatsStore.shared.clear(before: cutoff)
                }
                if let cutoff = incomingSettings.aiUsageClearedBefore {
                    AIUsageLedgerStore.clear(before: cutoff)
                }
            } else {
                failedParts.append("设置")
            }
        }

        guard !importedParts.isEmpty else {
            lastImportErrorMessage = "口令中没有可接收的配置。"
            return false
        }
        guard failedParts.isEmpty else {
            lastImportErrorMessage = "部分资料已导入，但\(failedParts.joined(separator: "、"))保存失败，请重试；本批次未确认。"
            return false
        }

        var st = loadState()
        if hasCloudCreds { st.isPaired = true }
        st.lastSyncedAt = now
        st.lastSummary = "已导入 \(importedParts.joined(separator: "、"))"
        if let transferID = payload.transferID {
            st.receipt = KeyboardConfigTransfer.Receipt(
                transferID: transferID, importedAt: now, hasFullAccess: true,
                aiConfigured: incomingAI?.isConfigured ?? AIConfig.load().isConfigured
            )
        }
        guard AppGroup.writeJSON(st, to: stateFileName) else {
            lastImportErrorMessage = "配置已写入，但接收记录保存失败，请重试确认。"
            return false
        }
        return true
    }

    /// 供键盘扩展在 `!AppGroup.isAvailable && isPairedInThisProcess` 时执行的轻量双向配置/字数同步
    /// （仅同步主题/设置/脱敏字数统计/自定义短语，绝不包含输入原文）。
    private static let syncQueue = DispatchQueue(label: "com.lingxi.sideload.bridge")
    private static var lastSyncTimestamp: TimeInterval = 0
    private static var isSyncInFlight = false

    public static func makeBridgeSyncSource() -> SyncDataSource {
        SnapshotSyncSource(entries: [
            .init(namespace: .theme, fileName: "lingxi_theme.json"),
            .init(namespace: .settings, fileName: "lingxi_settings.json"),
            .init(namespace: .typingStats, fileName: "typing_stats.json"),
            .init(namespace: .phrases, fileName: "lingxi_custom_words.json"),
            .init(namespace: .quickPhrases, fileName: "lingxi_phrases.json")
        ])
    }

    @discardableResult
    public static func syncIfNeeded(force: Bool = false, minInterval: TimeInterval = 6.0) async -> SyncRunReport? {
        guard !AppGroup.isAvailable, isPairedInThisProcess else { return nil }
        let now = Date().timeIntervalSince1970
        let shouldProceed: Bool = syncQueue.sync {
            if isSyncInFlight { return false }
            if !force && (now - lastSyncTimestamp) < minInterval { return false }
            isSyncInFlight = true
            return true
        }
        guard shouldProceed else { return nil }
        defer {
            syncQueue.sync {
                isSyncInFlight = false
                lastSyncTimestamp = Date().timeIntervalSince1970
            }
        }

        let engine = SyncEngine(
            sync: CloudBackendClient.shared,
            source: makeBridgeSyncSource(),
            ledgerStore: SyncLedgerStore(fileName: "lingxi_bridge_ledger.json")
        )
        guard let report = try? await engine.syncNow() else { return nil }
        var st = loadState()
        st.lastSyncedAt = Date()
        st.lastSummary = "推 \(report.pushed) · 拉 \(report.pulled) · 应用 \(report.applied)"
        saveState(st)
        return report
    }
}
