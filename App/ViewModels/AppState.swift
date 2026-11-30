import Combine
import SwiftUI
import UIKit

@MainActor
final class AppState: ObservableObject {
    private var isApplyingAutopilotSettings = false
    @Published var settings: LingxiSettings {
        didSet {
            guard !isRefreshingState, settings != oldValue else { return }
            if !isApplyingAutopilotSettings {
                var changed = AIAutopilotController.settingTitles.keys.filter {
                    AIAutopilotController.readSettingValue($0, from: settings)
                        != AIAutopilotController.readSettingValue($0, from: oldValue)
                }
                if settings.heightPreset != oldValue.heightPreset || settings.handedness != oldValue.handedness {
                    changed += ["keyboardHeightOffset", "keySpacingScale"]
                }
                settings.aiAutopilotPausedKeys = Array(Set(settings.aiAutopilotPausedKeys + changed)).sorted()
            }
            guard settings.save() else {
                isRefreshingState = true
                settings = oldValue
                isRefreshingState = false
                globalErrorMessage = "输入设置保存失败，已恢复原值，请检查可用空间后重试。"
                return
            }
            refreshConfigurationDeliveryStatus()
            scheduleAutoSyncIfNeeded()
        }
    }
    @Published var theme: ThemeCustomization {
        didSet {
            guard !isRefreshingState, theme != oldValue else { return }
            guard theme.save() else {
                isRefreshingState = true
                theme = oldValue
                isRefreshingState = false
                globalErrorMessage = "外观保存失败，已恢复原值，请检查可用空间后重试。"
                return
            }
            refreshConfigurationDeliveryStatus()
            scheduleAutoSyncIfNeeded()
        }
    }
    @Published var aiConfig: AIConfig {
        didSet {
            guard !isRefreshingState, aiConfig != oldValue else { return }
            guard aiConfig.save() else {
                isRefreshingState = true
                aiConfig = oldValue
                isRefreshingState = false
                globalErrorMessage = "模型配置保存失败，请检查可用空间后重试；请勿将密钥贴到反馈里。"
                return
            }
            refreshConfigurationDeliveryStatus()
            scheduleAutoSyncIfNeeded()
        }
    }
    @Published var cloudConfig: CloudBackendConfig {
        didSet {
            guard !isRefreshingState, cloudConfig != oldValue else { return }
            cloudConfig.save()
        }
    }
    @Published var habitProfile: UserTypingHabitProfile = TypingHabitTracker.shared.currentProfile()
    @Published var aiInsightReport: AIAutoInsightReport? = AIAutoInsightService.loadCachedReport()
    @Published var isRunningAIInsight: Bool = false
    @Published var isRunningAutopilot: Bool = false
    @Published var isRunningObsidianLearn: Bool = false
    @Published var lastAutopilotOutcome: AutopilotRunOutcome? = nil
    @Published var lastObsidianOutcome: ObsidianLearningOutcome? = nil
    @Published var cognitiveStats: CognitiveDBStats = .empty
    @Published var isFetchingAIModels: Bool = false
    @Published var isCloningStyleDNA: Bool = false
    @Published var aiUsageLedger: [AIUsageLedgerEntry] = []
    @Published var secureVaultItems: [SecureVaultItem] = []
    /// true 仅表示已真实连接云端账号（排除本机离线档案）
    @Published var isCloudAuthenticated: Bool = false
    /// true 表示当前处于纯本机离线档案（旧版登录回退或用户显式选择离线模式）
    @Published var isLocalOfflineAccount: Bool = false
    @Published var activeCustomerAPIKey: String = ""
    @Published var clipboardItems: [ClipboardItem] = []
    @Published var quickPhrases: [QuickPhrase] = []
    @Published var customWords: [CustomWordEntry] = []
    @Published var userWords: [UserWordEntry] = []
    @Published var isKeyboardEnabled: Bool = false
    @Published var keyboardHeartbeat: KeyboardPermissionHeartbeat? = KeyboardPermissionHeartbeat.load()
    @Published var configTransferState = KeyboardConfigTransfer.load() {
        didSet { refreshConfigurationDeliveryStatus() }
    }
    @Published private(set) var configTransferStatus: KeyboardConfigTransfer.Status = .notTransferred
    @Published var requestedTab: Int? = nil
    @Published var showPermissionsCenter: Bool = false
    @Published var showConfigurationTransfer: Bool = false
    @Published var showVoiceTranslator: Bool = false
    @Published var voiceTranslatorAutoStart: Bool = false
    @Published var voiceTranslatorInitialMode: VoiceTranslateMode? = nil
    @Published var showScreenshotVision: Bool = false
    @Published var screenshotAutoAnalyze: Bool = false
    @Published var pendingDeleteScreenshotAssetID: String? = nil
    @Published var voiceEngineBannerMessage: String? = nil
    /// 不属于某个具体页面的结果提示（例如从浏览器回到 App 完成登录），在首页底部显示
    @Published var globalToastMessage: String? = nil
    @Published var globalErrorMessage: String? = nil
    @Published var typingStatsSummary: TypingStatsStore.Summary = TypingStatsStore.shared.summary()
    @Published var customBgPreview: UIImage?
    @Published var userAvatarImage: UIImage?

    /// 键盘已通过心跳回传确认「允许完全访问」处于开启状态
    var isKeyboardFullAccessConfirmed: Bool {
        if let heartbeat = keyboardHeartbeat { return heartbeat.hasFullAccess }
        return !AppGroup.isAvailable && configTransferState.receipt?.hasFullAccess == true
    }

    func refreshConfigurationDeliveryStatus() {
        configTransferStatus = configTransferState.status(currentFingerprint: KeyboardConfigTransfer.configurationFingerprint())
    }

    static let userAvatarFileName = "lingxi_user_avatar.jpg"

    let lexicon = UserLexicon()
    private var autoSyncTask: Task<Void, Never>?
    private var isRefreshingState = false
    private var themeDarwinObserver: AppGroupNotifications.Observer?
    private var settingsDarwinObserver: AppGroupNotifications.Observer?
    private var statsDarwinObserver: AppGroupNotifications.Observer?
    private var permissionsDarwinObserver: AppGroupNotifications.Observer?

    init() {
        var recoveryError: String?
        do { _ = try LingxiBackup.recoverInterruptedRestore(lexicon: UserLexicon()) }
        catch { recoveryError = "上次恢复未完成，请保留备份并重试：" + error.localizedDescription }
        self.settings = LingxiSettings.load(force: true)
        self.theme = ThemeCustomization.load(force: true)
        self.aiConfig = AIConfig.load()
        self.cloudConfig = CloudBackendConfig.load()
        refreshAll()
        if let recoveryError { globalErrorMessage = recoveryError }
        registerSharedContainerObservers()
        Task { @MainActor [weak self] in
            self?.runLocalAutopilotIfNeeded(force: false)
        }
    }

    private func registerSharedContainerObservers() {
        themeDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.themeChanged) { [weak self] in
            Task { @MainActor in
                self?.reloadSharedThemeAndSettingsIfNeeded()
            }
        }
        settingsDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.settingsChanged) { [weak self] in
            Task { @MainActor in
                self?.reloadSharedThemeAndSettingsIfNeeded()
            }
        }
        statsDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.statsChanged) { [weak self] in
            Task { @MainActor in
                self?.reloadTypingStatsSummary()
            }
        }
        permissionsDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.permissionsChanged) { [weak self] in
            Task { @MainActor in
                self?.keyboardHeartbeat = KeyboardPermissionHeartbeat.load()
                self?.isKeyboardEnabled = self?.checkKeyboardEnabled() ?? false
            }
        }
    }

    func reloadTypingStatsSummary() {
        TypingStatsStore.shared.reloadFromDisk()
        typingStatsSummary = TypingStatsStore.shared.summary()
        habitProfile = TypingHabitTracker.shared.currentProfile()
    }

    /// 本机交接不等待云端：复制成功只代表待接收，确认由对应批次的键盘回执决定。
    func copySideloadBridgeTokenAndSync() async -> (ok: Bool, message: String) {
        guard let transfer = SideloadConfigBridge.exportLocalTransferToken() else {
            return (false, "无法生成配置口令，资料可能过大或存储不可写；请先备份并重试。")
        }
        ConcealedPasteboard.copyConfiguration(transfer.token)
        configTransferState = KeyboardConfigTransfer.load()
        return (true, "已复制本机配置，90 秒内切到灵犀键盘，打开快捷设置并点「接收 App 配置」。无需登录或联网；收到回执后才能确认生效。")
    }

    @discardableResult
    func acceptKeyboardReceipt(_ receipt: KeyboardConfigTransfer.Receipt) -> Bool {
        guard KeyboardConfigTransfer.accept(receipt) else { return false }
        configTransferState = KeyboardConfigTransfer.load()
        isKeyboardEnabled = true
        return true
    }

    /// 响应键盘扩展发出的 Darwin 跨进程变更通知或切 Tab 时静默拉平 App 与键盘的外观/设置/字数状态，绝不反向覆盖写盘。
    func reloadSharedThemeAndSettingsIfNeeded() {
        configTransferState = KeyboardConfigTransfer.load()
        let diskSettings = LingxiSettings.load(force: true)
        let diskTheme = ThemeCustomization.load(force: true)
        reloadTypingStatsSummary()
        guard diskSettings != settings || diskTheme != theme else { return }
        isRefreshingState = true
        defer { isRefreshingState = false }
        if diskSettings != settings {
            settings = diskSettings
        }
        if diskTheme != theme {
            theme = diskTheme
            loadCustomBackgroundPreview()
        }
    }

    func refreshAll() {
        isRefreshingState = true
        defer { isRefreshingState = false }
        settings = LingxiSettings.load(force: true)
        theme = ThemeCustomization.load(force: true)
        aiConfig = AIConfig.load()
        var loadedCloud = CloudBackendConfig.load()
        if loadedCloud.serverBaseURL != loadedCloud.normalizedBaseURL {
            loadedCloud.serverBaseURL = loadedCloud.normalizedBaseURL
            loadedCloud.save()
        }
        cloudConfig = loadedCloud
        TypingStatsStore.shared.reloadFromDisk()
        typingStatsSummary = TypingStatsStore.shared.summary()
        habitProfile = TypingHabitTracker.shared.currentProfile()
        aiInsightReport = AIAutoInsightService.loadCachedReport()
        isCloudAuthenticated = CloudBackendClient.shared.isRealCloudAuthenticated
        isLocalOfflineAccount = CloudBackendClient.shared.isLocalOfflineSession
        activeCustomerAPIKey = CloudCredentialStore.loadAPIKey() ?? ""
        clipboardItems = ClipboardStore.items()
        quickPhrases = QuickPhraseStore.load()
        customWords = CustomWordStore.load(force: true)
        userWords = lexicon.allEntries(limit: 250)
        secureVaultItems = SecureSnippetVault.loadAll()
        aiUsageLedger = AIUsageLedgerStore.load()
        isKeyboardEnabled = checkKeyboardEnabled()
        keyboardHeartbeat = KeyboardPermissionHeartbeat.load()
        configTransferState = KeyboardConfigTransfer.load()
        cognitiveStats = AICognitiveMemoryDB.shared.loadStats()
        loadCustomBackgroundPreview()
        loadUserAvatar()
    }

    /// 当已真实登录云端且开启自动同步时，按当前激活的同步层实现（LocalNoop / LAN / E2EE Cloud）防抖触发后台无感同步
    func scheduleAutoSyncIfNeeded() {
        let relayCfg = ClipboardRelayConfig.load()
        guard !isRefreshingState,
              cloudConfig.autoSyncEnabled,
              relayCfg.syncTransportMode != .localNoop else {
            return
        }
        if relayCfg.syncTransportMode == .e2eeCloud && !CloudBackendClient.shared.isRealCloudAuthenticated {
            return
        }
        autoSyncTask?.cancel()
        autoSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self else { return }
            if relayCfg.syncTransportMode == .lan {
                _ = try? await LANSyncService.shared.performPeerSync(
                    peerHost: relayCfg.lanPeerHost,
                    peerPort: UInt16(relayCfg.lanPort),
                    pairCode: relayCfg.pairCode
                )
            } else {
                _ = try? await CloudBackendClient.shared.syncAllImportantDataAndHabits()
            }
            self.habitProfile = TypingHabitTracker.shared.currentProfile()
            self.cloudConfig = CloudBackendConfig.load()
        }
    }

    private func checkKeyboardEnabled() -> Bool {
        let keyboards = UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String] ?? []
        if let appBundleID = Bundle.main.bundleIdentifier {
            let expectedExtID = "\(appBundleID).keyboard"
            if keyboards.contains(expectedExtID) {
                return true
            }
        }
        return keyboards.contains { $0.lowercased().contains("lingxi") } ||
            (!AppGroup.isAvailable && KeyboardConfigTransfer.load().receipt != nil)
    }

    func saveCustomBackgroundImage(_ image: UIImage) {
        let maxDimension: CGFloat = 1080
        let size = image.size
        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let targetSize = CGSize(width: size.width * scale, height: size.height * scale)

        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let jpegData = resized.jpegData(compressionQuality: 0.82) else { return }
        let fileName = ThemeCustomization.customBackgroundImageName
        let url = AppGroup.fileURL(fileName)
        do {
            try jpegData.write(to: url, options: [.atomic])
            theme.customBackgroundFileName = fileName
            customBgPreview = resized
        } catch {
            // 写入失败时保持原样
        }
    }

    func removeCustomBackgroundImage() {
        if let fileName = theme.customBackgroundFileName {
            try? FileManager.default.removeItem(at: AppGroup.fileURL(fileName))
        }
        theme.customBackgroundFileName = nil
        customBgPreview = nil
    }

    private func loadCustomBackgroundPreview() {
        if let url = theme.customBackgroundURL, let data = try? Data(contentsOf: url) {
            customBgPreview = UIImage(data: data)
        } else {
            customBgPreview = nil
        }
    }

    // MARK: - Apple 风格用户头像持久化

    func saveUserAvatarImage(_ image: UIImage) {
        let targetSide: CGFloat = 256
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetSide, height: targetSide))
        let square = renderer.image { _ in
            let minSide = min(image.size.width, image.size.height)
            let scale = targetSide / max(1, minSide)
            let drawW = image.size.width * scale
            let drawH = image.size.height * scale
            let drawRect = CGRect(x: (targetSide - drawW) / 2, y: (targetSide - drawH) / 2, width: drawW, height: drawH)
            image.draw(in: drawRect)
        }
        guard let jpeg = square.jpegData(compressionQuality: 0.85) else { return }
        let url = AppGroup.fileURL(Self.userAvatarFileName)
        if (try? jpeg.write(to: url, options: [.atomic])) != nil {
            userAvatarImage = square
        }
    }

    func removeUserAvatarImage() {
        try? FileManager.default.removeItem(at: AppGroup.fileURL(Self.userAvatarFileName))
        userAvatarImage = nil
    }

    private func loadUserAvatar() {
        let url = AppGroup.fileURL(Self.userAvatarFileName)
        if let data = try? Data(contentsOf: url) {
            userAvatarImage = UIImage(data: data)
        } else {
            userAvatarImage = nil
        }
    }

    // MARK: - 剪贴板与短语操作

    func reloadClipboard() {
        clipboardItems = ClipboardStore.items()
    }

    @discardableResult
    func addClipboardEntry(_ text: String) -> Bool {
        let recorded = ClipboardStore.record(text) != nil
        reloadClipboard()
        return recorded
    }

    func togglePinClipboard(id: UUID) {
        ClipboardStore.togglePin(id: id)
        reloadClipboard()
    }

    func deleteClipboard(id: UUID) {
        ClipboardStore.delete(id: id)
        reloadClipboard()
    }

    func clearUnpinnedClipboard() {
        ClipboardStore.clearUnpinned()
        reloadClipboard()
    }

    @discardableResult
    func addQuickPhrase(title: String, content: String, category: String) -> Bool {
        saveQuickPhrase(QuickPhrase(title: title, content: content, category: category))
    }

    @discardableResult
    func saveQuickPhrase(_ phrase: QuickPhrase) -> Bool {
        guard !phrase.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !phrase.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !phrase.content.hasPrefix(SideloadConfigBridge.tokenPrefix),
              !phrase.content.hasPrefix(KeyboardConfigTransfer.receiptPrefix),
              QuickPhraseStore.upsert(phrase) else {
            globalErrorMessage = "短语未保存，请检查内容与可用空间；配置口令不能存为短语。"
            return false
        }
        quickPhrases = QuickPhraseStore.load()
        refreshConfigurationDeliveryStatus()
        return true
    }

    @discardableResult
    func deleteQuickPhrase(id: UUID) -> Bool {
        let remaining = QuickPhraseStore.load().filter { $0.id != id }
        guard QuickPhraseStore.save(remaining) else {
            globalErrorMessage = "短语删除失败，原资料已保留。"
            return false
        }
        quickPhrases = remaining
        refreshConfigurationDeliveryStatus()
        return true
    }

    // MARK: - 用户词库管理

    func togglePinUserWord(_ entry: UserWordEntry) {
        lexicon.togglePin(word: entry.word, py: entry.py)
        userWords = lexicon.allEntries(limit: 250)
        refreshConfigurationDeliveryStatus()
    }

    func forgetUserWord(_ entry: UserWordEntry) {
        lexicon.forget(word: entry.word, py: entry.py)
        AICognitiveMemoryDB.shared.forgetVocab(word: entry.word)
        userWords = lexicon.allEntries(limit: 250)
        refreshConfigurationDeliveryStatus()
    }

    func clearUserLexicon() {
        lexicon.clearAll()
        AICognitiveMemoryDB.shared.clearVocab()
        userWords = []
        refreshConfigurationDeliveryStatus()
    }

    func exportUserLexiconTSV() -> String {
        lexicon.exportTSV()
    }

    func importUserLexiconTSV(_ text: String) -> Int {
        let count = lexicon.importTSV(text)
        userWords = lexicon.allEntries(limit: 250)
        refreshConfigurationDeliveryStatus()
        return count
    }

    func savePersonalPronunciation(word: String, pinyin: String) -> Bool {
        guard let py = LexiconTSVParser.normalizedPersonalPinyin(word: word, pinyin: pinyin),
              lexicon.savePersonalPronunciation(word: word, py: py) else { return false }
        userWords = lexicon.allEntries(limit: 250)
        refreshConfigurationDeliveryStatus()
        return true
    }

    // MARK: - 自定义短语 (custom.tsv)

    func addCustomWord(code: String, word: String) {
        CustomWordStore.add(code: code, word: word)
        customWords = CustomWordStore.load(force: true)
    }

    func deleteCustomWord(id: UUID) {
        CustomWordStore.delete(id: id)
        customWords = CustomWordStore.load(force: true)
    }

    func importCustomWordsTSV(_ text: String) -> Int {
        let count = CustomWordStore.importTSV(text)
        customWords = CustomWordStore.load(force: true)
        return count
    }

    func exportCustomWordsTSV() -> String {
        CustomWordStore.exportTSV()
    }

    // MARK: - 云端账号、重要数据同步与 API 打字习惯分析

    func registerCloudAccount(email: String, username: String, password: String) async throws {
        _ = try await CloudBackendClient.shared.register(email: email, username: username, password: password)
        refreshAll()
        _ = try? await syncCloudNow()
    }

    func loginCloudAccount(account: String, password: String) async throws {
        _ = try await CloudBackendClient.shared.login(account: account, password: password)
        refreshAll()
        _ = try? await syncCloudNow()
    }

    func signInWithAppleAccount(identityToken: Data, user: String) async throws {
        _ = try await CloudBackendClient.shared.signInWithApple(identityToken: identityToken, user: user)
        refreshAll()
        _ = try? await syncCloudNow()
    }

    func completeApplePasskeySignIn(callbackURL: URL) async throws {
        _ = try CloudBackendClient.shared.completeApplePasskeyCallback(url: callbackURL)
        refreshAll()
        _ = try? await syncCloudNow()
    }

    func signInWithAppleFaceIDHardwareKey(username: String = "Apple 用户") async throws {
        _ = try await CloudBackendClient.shared.signInWithAppleHardwareKey(username: username)
        refreshAll()
        _ = try? await syncCloudNow()
    }

    // MARK: - AI 模型拉取、多渠道配置、文风 DNA 与上下文卡

    @discardableResult
    func fetchAvailableAIModels() async throws -> [AIModelInfo] {
        isFetchingAIModels = true
        defer { isFetchingAIModels = false }
        let snapshot = aiConfig
        let models = try await AIClient(timeout: 35).fetchModels(config: snapshot)
        aiConfig.fetchedModels = models
        aiConfig.fetchedModelsSourceKey = snapshot.currentModelsSourceKey
        if let aid = aiConfig.activeProfileID,
           let idx = aiConfig.profiles.firstIndex(where: { $0.id == aid }) {
            aiConfig.profiles[idx].fetchedModels = models
        }
        return models
    }

    @discardableResult
    func cloneStyleDNA(fromSamples samples: String) async -> PersonalStyleDNA {
        let res = await cloneStyleDNAWithStatus(fromSamples: samples)
        return res.dna
    }

    @discardableResult
    func cloneStyleDNAWithStatus(fromSamples samples: String) async -> (dna: PersonalStyleDNA, usedLLM: Bool, fallbackReason: String?) {
        isCloningStyleDNA = true
        defer { isCloningStyleDNA = false }
        let res = await AIAutoInsightService.cloneStyleDNAWithStatus(fromSamples: samples, config: aiConfig)
        aiConfig.styleDNA = res.dna
        return res
    }

    func upsertContextCard(_ card: PersonalContextCard) {
        if let idx = aiConfig.contextCards.firstIndex(where: { $0.id == card.id }) {
            aiConfig.contextCards[idx] = card
        } else {
            aiConfig.contextCards.insert(card, at: 0)
        }
    }

    func deleteContextCard(id: String) {
        aiConfig.contextCards.removeAll { $0.id == id }
    }

    func clearAIUsageLedger() {
        AIUsageLedgerStore.clear()
        aiUsageLedger = []
    }

    // MARK: - 本地 Face ID 加密保险箱（绝不上云）

    func upsertVaultItem(_ item: SecureVaultItem) {
        SecureSnippetVault.upsert(item)
        secureVaultItems = SecureSnippetVault.loadAll()
    }

    func deleteVaultItem(id: String) {
        SecureSnippetVault.delete(id: id)
        secureVaultItems = SecureSnippetVault.loadAll()
    }

    func createQuickLocalAccount(username: String = "灵犀用户") {
        _ = CloudBackendClient.shared.createQuickLocalAccount(username: username)
        refreshAll()
    }

    func connectCustomerAPIKey(_ rawKey: String) async throws {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CloudBackendError.badRequest("请输入有效的 API Key (如 lx_live_...)")
        }
        CloudCredentialStore.saveAPIKey(trimmed)
        var cfg = CloudBackendConfig.load()
        cfg.apiKeyPrefix = String(trimmed.prefix(16)) + "..."
        cfg.isLocalOnlyAccount = false
        cfg.save()
        var relayCfg = ClipboardRelayConfig.load()
        if relayCfg.syncTransportMode == .localNoop {
            relayCfg.syncTransportMode = .e2eeCloud
            relayCfg.save()
        }
        let profile = try await CloudBackendClient.shared.syncTypingHabitsWithServer()
        habitProfile = profile
        refreshAll()
    }

    func rotateCloudAPIKey() async throws -> String {
        let newKey = try await CloudBackendClient.shared.rotateAPIKey()
        refreshAll()
        return newKey
    }

    func signOutCloudAccount() async {
        await CloudBackendClient.shared.signOut()
        refreshAll()
    }

    @discardableResult
    func syncCloudNow() async throws -> SyncRunReport {
        var relayCfg = ClipboardRelayConfig.load()
        // 若用户已真实登录云端但历史配置仍停留在 localNoop，自动升格为 e2eeCloud
        if CloudBackendClient.shared.isRealCloudAuthenticated && relayCfg.syncTransportMode == .localNoop {
            relayCfg.syncTransportMode = .e2eeCloud
            relayCfg.save()
        }
        let report: SyncRunReport
        switch relayCfg.syncTransportMode {
        case .localNoop:
            let engine = SyncEngine(sync: LocalNoopSyncService(), source: SyncEngine.makeFullSyncSource())
            report = try await engine.syncNow()
        case .lan:
            report = try await LANSyncService.shared.performPeerSync(
                peerHost: relayCfg.lanPeerHost,
                peerPort: UInt16(relayCfg.lanPort),
                pairCode: relayCfg.pairCode
            )
        case .e2eeCloud:
            report = try await CloudBackendClient.shared.syncAllImportantDataAndHabits()
        }
        refreshAll()
        return report
    }

    func refreshHabitProfile() async {
        if CloudBackendClient.shared.isRealCloudAuthenticated {
            if let remote = try? await CloudBackendClient.shared.syncTypingHabitsWithServer() {
                habitProfile = remote
                return
            }
        }
        habitProfile = TypingHabitTracker.shared.currentProfile()
        aiInsightReport = AIAutoInsightService.loadCachedReport()
    }

    func clearAllHabitAnalytics() async {
        if let cleared = try? await CloudBackendClient.shared.deleteServerHabits() {
            habitProfile = cleared
        } else {
            TypingHabitTracker.shared.clearAllLocalHabits()
            habitProfile = TypingHabitTracker.shared.currentProfile()
            aiInsightReport = AIAutoInsightService.loadCachedReport()
        }
    }

    /// 一键应用智能习惯分析引擎给出的参数调优建议（含专属模糊音配对）
    func applyTuningRecommendation(_ rec: TypingTuningRecommendation) {
        switch rec.settingKey {
        case "dynamicKeyHitBoxEnabled":
            settings.dynamicKeyHitBoxEnabled = true
            settings.typoCorrectionEnabled = true
            settings.fuzzyFallbackEnabled = true
        case "autoLearnThreshold":
            settings.autoLearnThreshold = max(2, settings.autoLearnThreshold)
        case "bigramPredictionEnabled":
            settings.bigramPredictionEnabled = true
        case "glideTypingEnabled":
            settings.glideTypingEnabled = true
        case "userLearningEnabled":
            settings.userLearningEnabled = true
        case "fuzzy.zhZ":
            settings.fuzzy.zhZ = true
        case "fuzzy.chC":
            settings.fuzzy.chC = true
        case "fuzzy.shS":
            settings.fuzzy.shS = true
        case "fuzzy.nl":
            settings.fuzzy.nl = true
        case "fuzzy.anAng":
            settings.fuzzy.anAng = true
        case "fuzzy.enEng":
            settings.fuzzy.enEng = true
        case "fuzzy.inIng":
            settings.fuzzy.inIng = true
        case "fuzzy.fh":
            settings.fuzzy.fh = true
        case "fuzzy.huangWang":
            settings.fuzzy.huangWang = true
        default:
            break
        }
    }

    // MARK: - AI 自动分析诊断与专属提示词工坊

    @discardableResult
    func runAIAutoAnalysis() async -> AIAutoInsightReport {
        isRunningAIInsight = true
        defer { isRunningAIInsight = false }
        let currentHabit = TypingHabitTracker.shared.currentProfile()
        habitProfile = currentHabit
        let report = await AIAutoInsightService.runAutoAnalysis(
            config: aiConfig,
            profile: currentHabit,
            stats: TypingStatsStore.shared.summary(),
            settings: settings
        )
        aiInsightReport = report
        return report
    }

    func addOrUpdateCustomPrompt(_ template: CustomAIPromptTemplate) {
        if let idx = aiConfig.customPrompts.firstIndex(where: { $0.id == template.id }) {
            aiConfig.customPrompts[idx] = template
        } else {
            aiConfig.customPrompts.insert(template, at: 0)
        }
    }

    func deleteCustomPrompt(id: String) {
        aiConfig.customPrompts.removeAll { $0.id == id }
    }

    func togglePinCustomPrompt(id: String) {
        if let idx = aiConfig.customPrompts.firstIndex(where: { $0.id == id }) {
            aiConfig.customPrompts[idx].isPinned.toggle()
        }
    }

    @discardableResult
    func importSuggestedPrompts(_ prompts: [CustomAIPromptTemplate]) -> Int {
        var added = 0
        var existingTitles = Set(aiConfig.customPrompts.map(\.title))
        for item in prompts {
            if existingTitles.insert(item.title).inserted {
                aiConfig.customPrompts.insert(item, at: 0)
                added += 1
            }
        }
        return added
    }

    @discardableResult
    func importSuggestedPhrases(_ phrases: [AISuggestedPhrase]) -> Int {
        var added = 0
        var existingContents = Set(QuickPhraseStore.load().map(\.content))
        for phrase in phrases where !phrase.content.isEmpty {
            if existingContents.insert(phrase.content).inserted {
                QuickPhraseStore.add(title: phrase.title, content: phrase.content, category: phrase.category)
                added += 1
            }
        }
        quickPhrases = QuickPhraseStore.load()
        return added
    }

    @discardableResult
    func applySuggestedFuzzyKeys(_ keys: [String]) -> Int {
        var copy = settings
        let count = AIAutoInsightService.applyFuzzyKeys(keys, to: &copy)
        if count > 0 {
            settings = copy
        }
        return count
    }

    // MARK: - AI 全权托管与本地 SQLite 认知学习数据库

    func refreshCognitiveStats() {
        cognitiveStats = AICognitiveMemoryDB.shared.loadStats()
    }

    /// 本地习惯分析（默认 10 分钟节流，force=true 立即执行）。
    @discardableResult
    func runLocalAutopilotIfNeeded(force: Bool = false) -> AutopilotRunOutcome? {
        guard settings.aiAutopilotMode != .off, settings.userLearningEnabled, !settings.incognitoModeEnabled else {
            refreshCognitiveStats()
            return nil
        }
        let now = Int(Date().timeIntervalSince1970)
        let lastRun = Int(AICognitiveMemoryDB.shared.getMeta("last_autopilot_run_at") ?? "0") ?? 0
        if !force && lastRun > 0 && (now - lastRun) < 600 {
            refreshCognitiveStats()
            return nil
        }
        var copy = settings
        let original = settings
        habitProfile = TypingHabitTracker.shared.currentProfile()
        let topWords = userWords.prefix(24).map(\.word)
        let outcome = AIAutopilotController.evaluateAndApplyLocal(
            settings: &copy,
            db: .shared,
            habitProfile: habitProfile,
            topUserWords: topWords,
            applyChanges: false
        )
        _ = ObsidianMemoryVaultEngine.seedAndRefreshLocalVault(
            db: .shared,
            habitProfile: habitProfile,
            topUserWords: topWords
        )
        let savedOutcome = persistAutopilotOutcome(outcome, original: original)
        lastAutopilotOutcome = savedOutcome
        refreshCognitiveStats()
        return savedOutcome
    }

    /// 调用用户自填 API 执行 Obsidian 风格双链记忆库自学习、自动建链与个性化调优
    @discardableResult
    func runObsidianAPISelfLearning(rawInboxText: String? = nil) async -> ObsidianLearningOutcome {
        isRunningObsidianLearn = true
        defer { isRunningObsidianLearn = false }
        var copy = settings
        let cfg = aiConfig
        let currentHabit = TypingHabitTracker.shared.currentProfile()
        habitProfile = currentHabit
        let topWords = lexicon.allEntries(limit: 40).map(\.word)
        let outcome = await ObsidianMemoryVaultEngine.consolidateWithUserAPI(
            rawInboxText: rawInboxText,
            settings: &copy,
            aiConfig: cfg,
            db: .shared,
            habitProfile: currentHabit,
            topUserWords: topWords,
            applySettingChanges: false,
            authorization: { [weak self] in
                await MainActor.run { self?.allowsAutopilotLearning == true }
            }
        )
        _ = runLocalAutopilotIfNeeded(force: true)
        lastObsidianOutcome = outcome
        refreshCognitiveStats()
        return outcome
    }

    func saveManualVaultNote(
        title: String,
        folder: VaultNoteFolder,
        summary: String,
        bodyMarkdown: String,
        tags: [String],
        isPinned: Bool = true
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        let note = ObsidianVaultNote(
            title: cleanTitle,
            folder: folder,
            summary: summary.isEmpty ? String(bodyMarkdown.prefix(50)) : summary,
            bodyMarkdown: bodyMarkdown,
            tags: tags,
            strength: 0.95,
            source: "user_manual",
            isPinned: isPinned
        )
        AICognitiveMemoryDB.shared.upsertVaultNote(note)
        AICognitiveMemoryDB.shared.appendEvolutionLog(
            action: "user_teach",
            noteTitle: cleanTitle,
            detail: note.summary,
            source: "user_manual"
        )
        refreshCognitiveStats()
    }

    func recordAcceptedAIInteractionAndMaybeLearn(featureTag: String, scene: String, outcome: String = "accepted", deltaNote: String = "") {
        guard !settings.incognitoModeEnabled else { return }
        AICognitiveMemoryDB.shared.recordAIInteraction(
            featureTag: featureTag,
            scene: scene,
            outcome: outcome,
            deltaNote: deltaNote
        )
        ObsidianMemoryVaultEngine.maybeRunPassiveAPISelfLearning(
            settings: settings,
            aiConfig: aiConfig,
            db: .shared
        )
    }

    /// 调用用户自己的大模型深度读取 SQLite 学习数据库并全权调优打字功能 + 沉淀「懂你」认知记忆
    @discardableResult
    func runDeepAIAutopilot() async -> AutopilotRunOutcome {
        guard !isRunningAutopilot else {
            return .init(usedLLM: false, appliedCount: 0, suggestedChanges: [], newMemoriesCount: 0,
                         summary: "分析正在进行，请等待本次结果。")
        }
        isRunningAutopilot = true
        defer { isRunningAutopilot = false }
        var copy = settings
        let original = settings
        let cfg = aiConfig
        let currentHabit = TypingHabitTracker.shared.currentProfile()
        habitProfile = currentHabit
        let topWords = lexicon.allEntries(limit: 40).map(\.word)
        let outcome = await AIAutopilotController.runDeepLLMAutopilot(
            settings: &copy,
            aiConfig: cfg,
            db: .shared,
            habitProfile: currentHabit,
            topUserWords: topWords,
            applyChanges: false,
            authorization: { [weak self] in
                await MainActor.run { self?.allowsAutopilotLearning == true }
            }
        )
        let savedOutcome = persistAutopilotOutcome(outcome, original: original)
        lastAutopilotOutcome = savedOutcome
        refreshCognitiveStats()
        return savedOutcome
    }

    private var allowsAutopilotLearning: Bool {
        settings.aiAutopilotMode != .off && settings.userLearningEnabled && !settings.incognitoModeEnabled
    }

    private func persistAutopilotOutcome(_ outcome: AutopilotRunOutcome, original: LingxiSettings) -> AutopilotRunOutcome {
        guard allowsAutopilotLearning else {
            return .init(usedLLM: outcome.usedLLM, appliedCount: 0, suggestedChanges: [],
                         newMemoriesCount: outcome.newMemoriesCount, summary: "学习已暂停，未修改键盘设置。")
        }
        guard settings.aiAutopilotMode == .fullAutopilot else { return outcome }
        let db = AICognitiveMemoryDB.shared
        let eligible = outcome.suggestedChanges.filter {
            AIAutopilotController.canAdjust($0.settingKey, settings: settings, db: db)
        }
        var proposed = original
        for change in eligible {
            _ = AIAutopilotController.writeSettingValue(change.settingKey, value: change.targetValue, into: &proposed)
        }
        let before = settings
        var merged = AIAutopilotController.mergingChanges(from: original, proposed: proposed, into: before)
        for change in eligible where change.isTrialRollback
            && AIAutopilotController.readSettingValue(change.settingKey, from: merged) == change.targetValue {
            merged.aiAutopilotPausedKeys = Array(Set(merged.aiAutopilotPausedKeys + [change.settingKey])).sorted()
        }
        isApplyingAutopilotSettings = true
        settings = merged
        isApplyingAutopilotSettings = false
        let applied = eligible.filter {
            AIAutopilotController.readSettingValue($0.settingKey, from: before) == $0.currentValue
                && AIAutopilotController.readSettingValue($0.settingKey, from: settings) == $0.targetValue
        }
        for change in applied {
            AIAutopilotController.recordAppliedChange(change, db: db, source: outcome.usedLLM ? "ai_llm" : "local_auto", settings: settings)
        }
        return .init(usedLLM: outcome.usedLLM, appliedCount: applied.count, suggestedChanges: [],
                     newMemoriesCount: outcome.newMemoriesCount,
                     summary: applied.isEmpty ? "分析完成，未修改设置。样本不足、手动锁定或设置已变化时会保持原样。"
                        : "已保存 \(applied.count) 项调整，更新 \(outcome.newMemoriesCount) 项习惯记录。可在下方撤销；键盘下次打开时使用新尺寸。")
    }

    func resumeAutopilotAdjustments() {
        settings.aiAutopilotPausedKeys = []
        for key in AIAutopilotController.settingTitles.keys {
            AICognitiveMemoryDB.shared.setMeta("autopilot_paused_\(key)", value: "0")
        }
    }

    @discardableResult
    func applyProposedAutopilotChange(_ change: AutopilotProposedChange) -> Bool {
        var copy = settings
        guard allowsAutopilotLearning,
              AIAutopilotController.canAdjust(change.settingKey, settings: settings, db: .shared),
              AIAutopilotController.readSettingValue(change.settingKey, from: settings) == change.currentValue,
              AIAutopilotController.writeSettingValue(change.settingKey, value: change.targetValue, into: &copy) else {
            return false
        }
        if change.isTrialRollback {
            copy.aiAutopilotPausedKeys = Array(Set(copy.aiAutopilotPausedKeys + [change.settingKey])).sorted()
        }
        isApplyingAutopilotSettings = true
        settings = copy
        isApplyingAutopilotSettings = false
        guard settings == copy else { return false }
        AIAutopilotController.recordAppliedChange(change, db: .shared, source: "user_approved", settings: settings)
        if let prev = lastAutopilotOutcome {
            let remaining = prev.suggestedChanges.filter { $0.id != change.id }
            lastAutopilotOutcome = AutopilotRunOutcome(
                usedLLM: prev.usedLLM,
                appliedCount: prev.appliedCount + 1,
                suggestedChanges: remaining,
                newMemoriesCount: prev.newMemoriesCount,
                summary: prev.summary
            )
        }
        refreshCognitiveStats()
        return true
    }

    @discardableResult
    func revertAutopilotDecision(_ rec: AutopilotDecisionRecord) -> Bool {
        var copy = settings
        guard AIAutopilotController.revertDecision(rec, in: &copy, db: .shared, recordRevert: false) else {
            return false
        }
        isApplyingAutopilotSettings = true
        settings = copy
        isApplyingAutopilotSettings = false
        guard settings == copy else { return false }
        AICognitiveMemoryDB.shared.markDecisionReverted(id: rec.id)
        refreshCognitiveStats()
        return true
    }

    func addManualCognitiveMemory(category: String, content: String) {
        let clean = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let fact = CognitiveMemoryFact(
            category: category,
            memoryKey: "manual_\(UUID().uuidString.prefix(8))",
            content: clean,
            confidence: 1.0,
            evidenceCount: 1,
            source: "user_manual",
            isPinned: true
        )
        AICognitiveMemoryDB.shared.upsertMemory(fact)
        // 同步沉淀为 Obsidian 置顶常青原子笔记，立即融入双链图谱
        let noteTitle = String(clean.prefix(12)).replacingOccurrences(of: "\n", with: " ")
        saveManualVaultNote(
            title: noteTitle.isEmpty ? category : noteTitle,
            folder: .persona,
            summary: clean,
            bodyMarkdown: "\(clean)\n\n相关节点：[[AI 个人记忆总览]]\n#\(category) #手动录入",
            tags: [category, "手动录入"],
            isPinned: true
        )
    }

    func clearCognitiveDatabase() {
        AICognitiveMemoryDB.shared.clearAllData()
        lastAutopilotOutcome = nil
        lastObsidianOutcome = nil
        refreshCognitiveStats()
    }
}
