import AVFoundation
import Photos
import UIKit

/// 灵犀输入法容器根视图：实现 `UIInputViewAudioFeedback` 以支持系统原生按键音兜底。
final class LingxiInputRootView: UIView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

final class KeyboardViewController: UIInputViewController, PHPhotoLibraryChangeObserver {
    private static let toolbarHeight: CGFloat = 50
    /// 顶部栏实际高度：默认 50，可由设置页候选栏高度调节（44-64）
    var effectiveToolbarHeight: CGFloat { CGFloat(settings.candidateBarHeight) }

    enum ActivePanel {
        case letters
        case numbers
        case emoji
        case clipboard
        case ai
        case voice
        case screenshot
        case quickSettings
        case editPad
    }

    /// 键盘内面板搜索（复用 AI 草稿缓冲：在字母键盘上打字，不抢占宿主 FirstResponder）。
    typealias PanelSearchTarget = PanelSearchFilter.Target

    // 核心引擎与服务
    var engine: PinyinEngine?
    var candidateService: CandidateService?
    var candidateComputeTask: Task<Void, Never>?
    var candidateGeneration: UInt64 = 0
    var candidatePriorityState = CandidatePriorityState()
    let feedback = FeedbackManager()
    let pasteMonitor = PasteboardMonitor()
    /// 懒加载选词轻声播报器（仅在用户开启「长辈选词播报」时实例化，零常驻内存）
    lazy var candidateSpeaker = AVSpeechSynthesizer()
    /// 草稿防丢黑匣子当前会话缓冲（仅缓存普通输入框长草稿，严禁采集密码框/无痕模式/强密码）
    var activeDraftSessionBuffer = ""
    var skipNextDraftCapture = false

    // 配置与外观（冷启动零磁盘 I/O：viewDidLoad 一次性加载并缓存，彻底消除键盘唤起时的多次重复读盘与壁纸解码）
    var settings = LingxiSettings()
    var themeCustomization = ThemeCustomization()
    /// 内存缓存 AI 键盘轻量偏好与自定义斜杠宏，彻底避免 refreshToolbar() 在主线程每键读盘解码 AIConfig
    var cachedAITriggerPrefix: String = "@ai"
    var cachedAIContextCharLimit: Int = 240
    var cachedCustomPrompts: [CustomAIPromptTemplate] = []
    var cachedAIPipelines: [AIPromptPipeline] = []
    /// 功能发现的已看记录：refreshToolbar 位于每键热路径，命中情境后复用本次键盘会话的内存快照，避免反复读 App Group 小文件。
    var featureHintSeenStoreCache = FeatureHintSeenStoreCache()
    var resolvedTheme = ResolvedTheme.resolve(
        customization: ThemeCustomization(),
        isDarkAppearance: false,
        targetSize: CGSize(width: 430, height: 280)
    )
    var lastResolvedDarkAppearance: Bool?
    private var lastConfigLoadedAt: CFTimeInterval = 0
    private var userLexiconStamps: [String?] = []
    private var lastBridgeCheckedChangeCount: Int = -1
    private var postAppearWorkItem: DispatchWorkItem?
    private var hasDisappearedOnce = false
    private var didAutoSwitchToNumbers = false
    private var didAutoSwitchToEnglish = false
    var lastAppliedDockHeight: CGFloat = -1
    private var lastAppliedTotalHeight: CGFloat = -1
    private var lastLaidOutWidth: CGFloat = 0
    private var themeDarwinObserver: AppGroupNotifications.Observer?
    private var settingsDarwinObserver: AppGroupNotifications.Observer?
    private var aiConfigDarwinObserver: AppGroupNotifications.Observer?
    private var cognitiveMemoryDarwinObserver: AppGroupNotifications.Observer?
    private var ambientVaultObserver: NSObjectProtocol?
    private var heightConstraint: NSLayoutConstraint?
    /// 顶部常驻实时输入坞高度约束（实时翻译 88pt / AI 打字框 50pt / 平时 0pt，绝不被候选词遮挡）
    private var liveDockHeightConstraint: NSLayoutConstraint?
    /// 顶部工具栏（候选栏）高度约束：设置页调整候选栏高度后需同步更新，否则键盘总高变了但候选栏区域不变
    var toolbarHeightConstraint: NSLayoutConstraint?

    // 视图层级
    let rootContainer = LingxiInputRootView()
    let backdropView = KeyboardBackdropView()
    let liveDockView = LiveInputDockView()
    lazy var toolbarView = TopToolbarView { [weak self] text in
        self?.handleCapturedPasteFromToolbar(text)
    }
    private let bodyContainer = UIView()
    let lettersCanvas = KeyboardCanvasView()
    let learningQueue = DispatchQueue(label: "com.lingxi.keyboard.learning", qos: .utility)
    var pendingAutopilot: (original: LingxiSettings, changes: [AutopilotProposedChange])?

    // 按需懒加载与懒挂载子面板：冷启动仅实例化当前主键盘画布，彻底砍掉微信唤起键盘时一次性初始化 10 个复杂面板的卡顿与内存开销！
    let panelRegistry = KeyboardPanelRegistry()

    lazy var t9Canvas: T9KeyboardCanvasView = {
        panelRegistry.markCreated(.t9Canvas)
        let v = T9KeyboardCanvasView()
        v.clipsToBounds = false
        v.onEvent = { [weak self] event in self?.handleT9Event(event) }
        v.onConfigureGlobeButton = { [weak self] btn in
            guard let self else { return }
            btn.addTarget(self, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
        }
        return v
    }()
    lazy var numberPad: NumberPadView = {
        panelRegistry.markCreated(.numberPad)
        let v = NumberPadView()
        v.onEvent = { [weak self] event in self?.handleNumberPadEvent(event) }
        return v
    }()
    lazy var expandedCandidates: ExpandedCandidatesView = {
        panelRegistry.markCreated(.expandedCandidates)
        let v = ExpandedCandidatesView()
        v.apply(theme: resolvedTheme)
        v.applyCandidateFontSize(CGFloat(settings.candidateFontSize))
        v.onSelectCandidate = { [weak self] idx in self?.selectCandidate(at: idx) }
        v.onLongPressCandidate = { [weak self] idx, _ in self?.handleLongPressCandidate(at: idx) }
        v.onSelectSyllable = { [weak self] sylIdx in
            guard let self else { return }
            if let sylIdx {
                if self.editingSyllableIndex != sylIdx {
                    self.enterRetroactiveSyllableEdit(at: sylIdx)
                }
            } else if let cur = self.editingSyllableIndex {
                self.enterRetroactiveSyllableEdit(at: cur)
            }
        }
        v.onClose = { [weak self] in
            guard let self else { return }
            self.setCandidatesExpanded(false)
            self.updateVisiblePanel()
            self.refreshToolbar()
        }
        return v
    }()
    lazy var emojiPanel: EmojiSymbolPanelView = {
        panelRegistry.markCreated(.emojiPanel)
        let v = EmojiSymbolPanelView()
        v.onInsertText = { [weak self] text in
            guard let self else { return }
            if let swipeCmd = KeyboardSwipeCommand.parse(text) {
                self.executeSwipeCommand(swipeCmd)
                return
            }
            self.markUserKeystroke()
            self.lastSpaceTapTime = 0
            self.feedback.triggerKeyFeedback(tone: .letter, settings: self.settings, hasFullAccess: self.hasFullAccess)
            self.commitRawIfNeeded()
            self.lastSelectionUndo = nil
            self.clearUndoBuffer()
            self.insertFinalText(text, checkPairing: true)
            self.updateIdleSuggestions()
        }
        v.onBackspace = { [weak self] in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .delete, settings: self.settings, hasFullAccess: self.hasFullAccess)
            self.performBackspace(isRepeat: false)
        }
        v.onSpace = { [weak self] in
            guard let self else { return }
            self.markUserKeystroke()
            self.lastSpaceTapTime = 0
            self.feedback.triggerKeyFeedback(tone: .modifier, settings: self.settings, hasFullAccess: self.hasFullAccess)
            self.commitRawIfNeeded()
            self.lastSelectionUndo = nil
            self.clearUndoBuffer()
            self.insertFinalText(" ", checkPairing: false)
            self.updateIdleSuggestions()
        }
        v.onClose = { [weak self] in
            self?.switchToPanel(.letters)
        }
        v.onRequestSearch = { [weak self] initialQuery in
            self?.beginPanelSearch(.emoji, initialQuery: initialQuery)
        }
        return v
    }()
    lazy var clipboardPanel: ClipboardPanelView = {
        panelRegistry.markCreated(.clipboardPanel)
        let v = ClipboardPanelView()
        wireClipboardPanel(v)
        return v
    }()
    lazy var aiPanel: AIAssistantPanelView = {
        panelRegistry.markCreated(.aiPanel)
        let v = AIAssistantPanelView()
        wireAIPanel(v)
        return v
    }()
    lazy var voicePanel: VoiceInputPanelView = {
        panelRegistry.markCreated(.voicePanel)
        let v = VoiceInputPanelView()
        wireVoicePanel(v)
        return v
    }()
    lazy var screenshotPanel: ScreenshotVisionPanelView = {
        panelRegistry.markCreated(.screenshotPanel)
        let v = ScreenshotVisionPanelView()
        wireScreenshotPanel(v)
        return v
    }()
    lazy var quickSettingsPanel: QuickSettingsSheetView = {
        panelRegistry.markCreated(.quickSettingsPanel)
        let v = QuickSettingsSheetView()
        wireQuickSettingsPanel(v)
        return v
    }()
    lazy var editPadPanel: TextEditingPadView = {
        panelRegistry.markCreated(.editPadPanel)
        let v = TextEditingPadView()
        v.apply(theme: resolvedTheme)
        v.onAction = { [weak self] action in self?.handleEditPadAction(action) }
        v.onClose = { [weak self] in self?.switchToPanel(.letters) }
        return v
    }()

    /// 宿主输入框轻量内存快照：将拼音连续敲键期间的跨进程同步 XPC IPC 调用从 7 次/键直接降至 0 次/键！
    struct HostContextSnapshot {
        var beforeInput: String?
        var selectedText: String?
        var keyboardType: UIKeyboardType = .default
        var returnKeyType: UIReturnKeyType = .default
        var isSecure: Bool = false
        var isValid: Bool = false
    }
    var hostSnapshot = HostContextSnapshot()

    struct PendingDetectedScreenshot {
        let image: UIImage
        let jpegData: Data
        let sourceLabel: String
        let assetID: String?
        let fromPasteboard: Bool
        let detectedAt: Date
    }

    // 截屏检测（PHPhotoLibraryChangeObserver + 剪贴板图片变更：默认仅顶栏轻提示，绝不强行抢占键盘或乱弹删图框）
    var isObservingPhotoLibrary = false
    var lastHandledScreenshotAssetID: String?
    var lastHandledPasteboardImageChangeCount: Int = -1
    var pendingDetectedScreenshot: PendingDetectedScreenshot?
    private var customBackgroundStamp: String?
    var awaitingShortcutScreenshot = false

    // 中文/英文输入状态机（由 KeyboardCompositionState 值类型统一承载，避免散落状态失步）
    var activePanel: ActivePanel = .letters
    var composition = KeyboardCompositionState()
    var lastAIInsertedText: String?

    var isEnglishMode: Bool {
        get { composition.isEnglishMode }
        set { composition.isEnglishMode = newValue }
    }
    var shiftState: ShiftState {
        get { composition.shiftState }
        set { composition.shiftState = newValue }
    }
    var rawComposing: String {
        get { composition.rawComposing }
        set { composition.rawComposing = newValue }
    }
    var englishComposing: String {
        get { composition.englishComposing }
        set { composition.englishComposing = newValue }
    }
    var lockedT9Syllables: [String] {
        get { composition.lockedT9Syllables }
        set { composition.lockedT9Syllables = newValue }
    }
    var t9LeftSyllables: [String] {
        get { composition.t9LeftSyllables }
        set { composition.t9LeftSyllables = newValue }
    }
    var currentTokens: [PinyinToken] {
        get { composition.currentTokens }
        set { composition.currentTokens = newValue }
    }
    var editingSyllableIndex: Int? {
        get { composition.editingSyllableIndex }
        set { composition.editingSyllableIndex = newValue }
    }
    var savedSentenceCandidatesBeforeEdit: [PinyinCandidate] {
        get { composition.savedSentenceCandidatesBeforeEdit }
        set { composition.savedSentenceCandidatesBeforeEdit = newValue }
    }
    var currentCorrectedHint: String? {
        get { composition.currentCorrectedHint }
        set { composition.currentCorrectedHint = newValue }
    }
    var currentCandidates: [PinyinCandidate] {
        get { composition.currentCandidates }
        set { composition.currentCandidates = newValue }
    }
    var isCandidatesExpanded: Bool {
        get { composition.isCandidatesExpanded }
        set { composition.isCandidatesExpanded = newValue }
    }
    var pendingPhraseSegments: [(word: String, py: String)] {
        get { composition.pendingPhraseSegments }
        set { composition.pendingPhraseSegments = newValue }
    }
    var lastCommittedWord: String? {
        get { composition.lastCommittedWord }
        set { composition.lastCommittedWord = newValue }
    }
    /// 精确追踪当前宿主输入框是否存在未上屏的 markedText 及其字符长度，避免空设引起 XPC 抖动或残留幽灵拼音。
    var hasActiveMarkedText: Bool {
        get { composition.hasActiveMarkedText }
        set { composition.hasActiveMarkedText = newValue }
    }
    var activeMarkedTextLength: Int {
        get { composition.activeMarkedTextLength }
        set { composition.activeMarkedTextLength = newValue }
    }

    // 边打边译状态（译：中文边打边流式译为目标语种）
    var isTranslateMode = false
    var translateSourceBuffer = ""
    var translatePreviewText = ""
    var translateIsStreaming = false
    var translateRunGate = AIGenerationGate()
    var translateErrorText: String?
    var translateDebounceWorkItem: DispatchWorkItem?
    var translateTask: Task<Void, Never>?
    var translateCache: [String: String] = [:]
    var translateCacheOrder: [String] = []
    static let maxTranslateCacheEntries = 64
    lazy var translateClient = AIClient(timeout: 20)

    // AI 自由提问本地草稿模式（避免键盘内置 TextField 抢占宿主 FirstResponder）
    var aiPromptDraft: String? {
        didSet {
            if aiPromptDraft?.isEmpty != false { aiPromptDraftContainsClipboard = false }
            if aiPromptDraft == nil {
                panelSearchTarget = nil
            } else if let target = panelSearchTarget {
                applyPanelSearchQuery(aiPromptDraft ?? "", target: target)
            }
        }
    }
    var aiPromptDraftContainsClipboard = false
    /// 非 nil 时 `aiPromptDraft` 承载面板搜索关键词（而非 AI 提问草稿）。
    var panelSearchTarget: PanelSearchTarget?

    var lastSelectionUndo: SelectionUndoRecord? {
        get { composition.lastSelectionUndo }
        set { composition.lastSelectionUndo = newValue }
    }

    // 智能中文弯引号配对状态、五笔 86、U 模式拆字/笔画 & 滑行输入状态
    var openDoubleQuote: Bool {
        get { composition.openDoubleQuote }
        set { composition.openDoubleQuote = newValue }
    }
    var openSingleQuote: Bool {
        get { composition.openSingleQuote }
        set { composition.openSingleQuote = newValue }
    }
    var wubiEmptyCode: Bool {
        get { composition.wubiEmptyCode }
        set { composition.wubiEmptyCode = newValue }
    }
    var wubiDisplayBuffer: String? {
        get { composition.wubiDisplayBuffer }
        set { composition.wubiDisplayBuffer = newValue }
    }
    var uModeDisplayBuffer: String? {
        get { composition.uModeDisplayBuffer }
        set { composition.uModeDisplayBuffer = newValue }
    }
    var isLastInputFromGlide: Bool {
        get { composition.isLastInputFromGlide }
        set { composition.isLastInputFromGlide = newValue }
    }

    // 统一后悔键、双击空格句号与防吞字时序保护；正文只存在于当前进程内存
    var undoHistory = KeyboardUndoHistory()
    var undoHideTimer: Timer?
    var lastSpaceTapTime: CFTimeInterval = 0
    var lastInternalEditTime: CFTimeInterval = 0
    var lastUserKeystrokeTime: CFTimeInterval = 0
    var lastReturnTapTime: CFTimeInterval = 0
    private var lastHostFieldSignature: String = ""
    private var lastAdaptedTraitSignature: String = ""

    // 打字习惯会话聚合器（仅记录数值行为指标到 App Group，绝不含输入原文）
    var habitBuffer = KeyboardSessionHabitBuffer()

    // MARK: - 生命周期

    deinit {
        undoHideTimer?.invalidate()
        postAppearWorkItem?.cancel()
        translateDebounceWorkItem?.cancel()
        translateTask?.cancel()
        candidateComputeTask?.cancel()
        if let ambientVaultObserver {
            NotificationCenter.default.removeObserver(ambientVaultObserver)
        }
        if isObservingPhotoLibrary {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
        }
    }

    override func viewDidLoad() {
        let perfToken = Perf.begin("keyboard.viewDidLoad")
        defer { Perf.end(perfToken) }
        super.viewDidLoad()
        view.backgroundColor = .clear
        settings = LingxiSettings.load(force: false)
        themeCustomization = ThemeCustomization.load(force: false)
        refreshCachedAIPrefs()
        lastConfigLoadedAt = CACurrentMediaTime()
        let darkNow = isDarkInterface
        lastResolvedDarkAppearance = darkNow
        resolvedTheme = ResolvedTheme.resolve(
            customization: themeCustomization,
            isDarkAppearance: darkNow,
            targetSize: CGSize(width: 430, height: 280)
        )
        setupHierarchy()
        wireCallbacks()
        registerSharedContainerObservers()
        ambientVaultObserver = NotificationCenter.default.addObserver(
            forName: AmbientContextRecallEngine.vaultBriefsDidRefresh,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshSuggestionsAfterVaultRefresh()
        }
        applyThemeAndSettings()
        preloadEngine()
    }

    private func registerSharedContainerObservers() {
        themeDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.themeChanged) { [weak self] in
            self?.reloadConfigurationIfNeeded()
        }
        settingsDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.settingsChanged) { [weak self] in
            self?.reloadConfigurationIfNeeded()
        }
        aiConfigDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.aiConfigChanged) { [weak self] in
            guard let self else { return }
            let aiCfg = AIConfig.load()
            self.cachedAITriggerPrefix = aiCfg.aiTriggerPrefix
            self.cachedAIContextCharLimit = aiCfg.aiContextCharLimit
            self.cachedCustomPrompts = aiCfg.customPrompts
            self.cachedAIPipelines = aiCfg.aiPipelines
            KeyboardPermissionHeartbeat.record(hasFullAccess: self.hasFullAccess, aiConfigured: aiCfg.isConfigured)
            if self.activePanel == .ai {
                self.aiPanel.refreshAfterConfigChange(hasFullAccess: self.hasFullAccess)
            }
        }
        cognitiveMemoryDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.cognitiveMemoryChanged) { [weak self] in
            AmbientContextRecallEngine.invalidateCache()
            self?.refreshSuggestionsAfterVaultRefresh()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        postAppearWorkItem?.cancel()
        postAppearWorkItem = nil

        refreshHostContextSnapshot(includeSelection: true)
        let now = CACurrentMediaTime()
        if now - lastConfigLoadedAt >= 0.8 {
            reloadConfigurationIfNeeded()
        }
        applyPendingAutopilotChanges()

        // 重新唤起键盘时清理残留浮层与临时面板，确保每次打开都落到干净稳定的主键盘
        let prevSig = lastHostFieldSignature
        let newSig = currentHostFieldSignature
        let fieldChangedSinceAppear = !prevSig.isEmpty && prevSig != newSig
        lastHostFieldSignature = newSig

        if hasDisappearedOnce {
            toolbarView.dismissTransientOverlays()
            isCandidatesExpanded = false
            if fieldChangedSinceAppear && (!rawComposing.isEmpty || !englishComposing.isEmpty) {
                hasActiveMarkedText = false
                activeMarkedTextLength = 0
                clearAllComposing(clearMarkedInHost: false)
            }
            switch activePanel {
            case .quickSettings, .emoji, .editPad, .screenshot, .voice, .clipboard:
                activePanel = .letters
                updateVisiblePanel()
            case .letters, .numbers, .ai:
                break
            }
        }

        adaptToHostTraits()
        if hasDisappearedOnce && activePanel == .letters && !rawComposing.isEmpty {
            // viewWillDisappear cancels the prior generation; rebuild retained composition before showing it again.
            if editingSyllableIndex == nil {
                recomputeCandidates(preserveCandidatePriority: true)
            }
        }
        updatePreferredHeight()
        updateReturnKeyAppearance()
        autoCapitalizeIfNeeded()
        if activePanel == .ai && panelRegistry.isCreated(.aiPanel) {
            aiPanel.refreshAfterConfigChange(hasFullAccess: hasFullAccess)
        } else if activePanel == .voice && panelRegistry.isCreated(.voicePanel) {
            voicePanel.refreshEngineStatus(hasFullAccess: hasFullAccess)
        }

        // 后台异步记录心跳，绝不阻塞 viewWillAppear 主线程首帧动画
        let fullAccessNow = hasFullAccess
        DispatchQueue.global(qos: .utility).async {
            KeyboardPermissionHeartbeat.record(hasFullAccess: fullAccessNow, aiConfigured: AIConfig.load().isConfigured)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        feedback.prepare()

        // 延迟至键盘完全展示后再执行非关键剪贴板检测（零弹窗 detectPatterns）、相册监听与桥接同步，
        // 彻底根治打开键盘瞬间的「允许粘贴」系统弹窗阻塞、相册 XPC 卡顿与截屏主线程解码崩溃！
        postAppearWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshClipboardState(force: true)
            self.checkPasteboardScreenshotOnAppearIfNeeded()
            if !AppGroup.isAvailable && self.hasFullAccess && SideloadConfigBridge.isPairedInThisProcess {
                self.triggerSideloadBridgeSync(force: false)
            }
        }
        postAppearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.registerPhotoScreenshotObserverIfNeeded()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hasDisappearedOnce = true
        postAppearWorkItem?.cancel()
        postAppearWorkItem = nil
        cancelLiveTranslation()
        invalidateCandidateComputation(preservingCandidatePriority: true)
        // 键盘消失时结束面板搜索，但保留已筛选的面板结果，避免下次唤起看到半截搜索条。
        if panelSearchTarget != nil {
            let searchTarget = panelSearchTarget
            let query = aiPromptDraft ?? ""
            panelSearchTarget = nil
            aiPromptDraft = nil
            if let searchTarget { applyPanelSearchQuery(query, target: searchTarget) }
        }
        // 键盘消失也是输入边界：候选学习撤销与旧输入撤销都不能跨过该边界继续生效。
        lastSelectionUndo = nil
        clearUndoBuffer()
        undoHideTimer?.invalidate()
        undoHideTimer = nil

        lettersCanvas.resetTransientTouches()
        if panelRegistry.isCreated(.t9Canvas) {
            t9Canvas.resetTransientTouches()
        }
        if panelRegistry.isCreated(.numberPad) {
            numberPad.resetTransientTimers()
        }
        if panelRegistry.isCreated(.emojiPanel) {
            emojiPanel.resetTransientTimers()
        }
        toolbarView.dismissTransientOverlays()
        isCandidatesExpanded = false

        if panelRegistry.isCreated(.aiPanel) {
            aiPanel.cancelActiveWork()
        }
        if panelRegistry.isCreated(.screenshotPanel) {
            screenshotPanel.cancelActiveWork()
        }
        if panelRegistry.isCreated(.voicePanel) {
            voicePanel.stopAllRecording(runFinalTranslate: false)
            voicePanel.teardownWebAudio()
        }
        TypingStatsStore.shared.flush()
        flushTypingHabitSessionIfNeeded()
        flushDraftRecoveryIfNeeded()
        TouchOffsetCalibrator.shared.flush()
        if !AppGroup.isAvailable && hasFullAccess && SideloadConfigBridge.isPairedInThisProcess {
            triggerSideloadBridgeSync(force: false)
        }
    }

    @discardableResult
    func tryImportBridgeTokenFromPasteboardIfPresent(force: Bool = true, requireConfigurationType: Bool = true) -> Bool {
        guard hasFullAccess else { return false }
        let pb = UIPasteboard.general
        if requireConfigurationType && !pb.contains(pasteboardTypes: [SideloadConfigBridge.pasteboardType]) { return false }
        let currentCount = pb.changeCount
        if !force && currentCount == lastBridgeCheckedChangeCount {
            return false
        }
        lastBridgeCheckedChangeCount = currentCount
        guard pb.hasStrings,
              let text = pb.string,
              text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(SideloadConfigBridge.tokenPrefix) else {
            return false
        }
        return importBridgeToken(text, pasteboardChangeCount: currentCount)
    }

    @discardableResult
    private func importBridgeToken(_ text: String, pasteboardChangeCount: Int) -> Bool {
        guard hasFullAccess else { return false }
        engine?.releaseMemory()
        let ok: Bool = autoreleasepool {
            SideloadConfigBridge.importPairingToken(text)
        }
        finishBridgeTokenImport(ok: ok, pasteboardChangeCount: pasteboardChangeCount)
        return ok
    }

    func importBridgeTokenAsync(_ text: String, pasteboardChangeCount: Int) {
        guard hasFullAccess else { return }
        engine?.releaseMemory()
        if panelRegistry.isCreated(.quickSettingsPanel) {
            quickSettingsPanel.showBridgeStatus("正在接收配置…", isError: false)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok: Bool = autoreleasepool {
                SideloadConfigBridge.importPairingToken(text)
            }
            DispatchQueue.main.async {
                self?.finishBridgeTokenImport(ok: ok, pasteboardChangeCount: pasteboardChangeCount)
            }
        }
    }

    private func finishBridgeTokenImport(ok: Bool, pasteboardChangeCount: Int) {
        if ok {
            engine?.invalidateCache()
            if let candidateService {
                Task { await candidateService.invalidateCache() }
            }
            let pb = UIPasteboard.general
            ClipboardStore.markChangeCountHandled(pasteboardChangeCount)
            // 仅通过 changeCount 比对清理本批口令，绝不回读 pb.string 以免二次触发 iOS 16+「允许粘贴」系统弹窗。
            if pb.changeCount == pasteboardChangeCount {
                pb.items = []
            }
            lastBridgeCheckedChangeCount = pb.changeCount
            ClipboardStore.markChangeCountHandled(pb.changeCount)
            translateErrorText = nil
            reloadConfigurationIfNeeded()
            KeyboardPermissionHeartbeat.record(hasFullAccess: hasFullAccess, aiConfigured: AIConfig.load().isConfigured)
            if let eng = engine, !settings.incognitoModeEnabled && settings.userLearningEnabled {
                DispatchQueue.global(qos: .utility).async {
                    _ = ObsidianMemoryVaultEngine.syncLearnedVocabToUserLexicon(eng.userLexicon)
                }
            }
            if panelRegistry.isCreated(.aiPanel) {
                aiPanel.refreshAfterConfigChange(hasFullAccess: hasFullAccess)
            }
            if panelRegistry.isCreated(.quickSettingsPanel) {
                quickSettingsPanel.showBridgeStatus(SideloadConfigBridge.loadState().lastSummary, isError: false)
            }
        } else if panelRegistry.isCreated(.quickSettingsPanel) {
            quickSettingsPanel.showBridgeStatus(SideloadConfigBridge.lastImportErrorMessage ?? "配置未接收，请重新复制。", isError: true)
        }
    }

    /// 兼容 iOS 16–18 与 APPLICATION_EXTENSION_API_ONLY=YES 的同步安全 URL 跳转：
    /// 必须在用户点击事件的同步调用栈内直接查找 UIApplication 并调用非弃用 openURL:options:completionHandler:，
    /// 避免异步切线程后丢失用户点击手势上下文导致 iOS 静默拒绝跳转（解决点击语音无法拉起主 App 的问题）。
    func openURLFromExtension(_ url: URL, completion: @escaping (Bool) -> Void) {
        let modernSelector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication,
               current.responds(to: modernSelector),
               let imp = current.method(for: modernSelector) {
                typealias OpenURLIMP = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?) -> Void
                let fn = unsafeBitCast(imp, to: OpenURLIMP.self)
                let callback: @convention(block) (Bool) -> Void = { [weak self] success in
                    DispatchQueue.main.async {
                        if success {
                            completion(true)
                        } else if let ctx = self?.extensionContext {
                            ctx.open(url) { ctxOpened in
                                DispatchQueue.main.async { completion(ctxOpened) }
                            }
                        } else {
                            completion(false)
                        }
                    }
                }
                fn(current, modernSelector, url as NSURL, [:] as NSDictionary, callback)
                return
            }
            responder = current.next
        }
        if let ctx = extensionContext {
            ctx.open(url) { opened in
                DispatchQueue.main.async { completion(opened) }
            }
        } else {
            completion(false)
        }
    }

    func triggerSideloadBridgeSync(force: Bool) {
        // 遵守架构铁律：键盘扩展不自动发起后台云同步网络请求（个人签名隔离下配置走 LXBRIDGE1: 本机交接，统计走 LXRECEIPT2: 回传），
        // 避免无 e2eeMasterSecret 时拉取 LXE2 密文、避免无痕模式泄露网络请求。
        _ = force
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // 注意：绝不在 viewWillLayoutSubviews 内修改 view.heightAnchor，防止触发布局重入抖动与跳帧
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        if w > 10 && abs(w - lastLaidOutWidth) > 2 {
            lastLaidOutWidth = w
            updatePreferredHeight()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let styleChanged = previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
        let sizeClassChanged = previousTraitCollection?.verticalSizeClass != traitCollection.verticalSizeClass
            || previousTraitCollection?.horizontalSizeClass != traitCollection.horizontalSizeClass
        if sizeClassChanged {
            updatePreferredHeight()
        }
        // 仅在「跟随系统」模式下且系统给出了明确的明暗样式（忽略切换过渡时的 .unspecified 抖动）时才切换皮肤，
        // 彻底杜绝锁定浅色/深色主题时在微信/抖音/搜索框之间乱切键盘颜色。
        if styleChanged && traitCollection.userInterfaceStyle != .unspecified {
            let darkNow = isDarkInterface
            if themeCustomization.appearanceMode == .followSystem && darkNow != lastResolvedDarkAppearance {
                lastResolvedDarkAppearance = darkNow
                resolvedTheme = ResolvedTheme.resolve(
                    customization: themeCustomization,
                    isDarkAppearance: darkNow,
                    targetSize: view.bounds.size.width > 10 ? view.bounds.size : CGSize(width: 430, height: 280)
                )
                applyThemeAndSettings()
            } else if lastResolvedDarkAppearance == nil {
                lastResolvedDarkAppearance = darkNow
            }
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.updatePreferredHeight()
        })
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        engine?.releaseMemory()
        if let candidateService {
            Task { await candidateService.clearCache() }
        }
        ImageDownsampler.clearCache()
        pendingDetectedScreenshot = nil
        if panelRegistry.isCreated(.voicePanel) && activePanel != .voice {
            voicePanel.teardownWebAudio()
        }
        if panelRegistry.isCreated(.screenshotPanel) {
            screenshotPanel.releaseTransientMemory()
        }
        translateCache.removeAll(keepingCapacity: false)
        translateCacheOrder.removeAll(keepingCapacity: false)
    }

    func refreshHostContextSnapshot(includeSelection: Bool = false) {
        let proxy = textDocumentProxy
        hostSnapshot.beforeInput = proxy.documentContextBeforeInput
        if includeSelection {
            hostSnapshot.selectedText = proxy.selectedText
        }
        hostSnapshot.keyboardType = proxy.keyboardType ?? .default
        hostSnapshot.returnKeyType = proxy.returnKeyType ?? .default
        hostSnapshot.isSecure = (proxy.isSecureTextEntry == true)
        hostSnapshot.isValid = true
    }

    func invalidateHostContextSnapshot() {
        hostSnapshot.isValid = false
    }

    func ensureHostSnapshot() {
        if !hostSnapshot.isValid {
            refreshHostContextSnapshot(includeSelection: false)
        }
    }

    private var currentHostFieldSignature: String {
        ensureHostSnapshot()
        let kb = hostSnapshot.keyboardType.rawValue
        let ret = hostSnapshot.returnKeyType.rawValue
        return "\(textDocumentProxy.documentIdentifier.uuidString)|\(kb)|\(ret)|\(hostSnapshot.isSecure)"
    }

    func markUserKeystroke() {
        lastUserKeystrokeTime = CACurrentMediaTime()
        if !allowsPersonalLearning { habitBuffer.reset() }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        // 宿主可能在组合输入期间移动光标或插入文本；记录刷新前的上文，
        // 让仍在运行的异步候选结果不会继续使用旧语境。
        let previousContextBefore = hostSnapshot.isValid ? hostSnapshot.beforeInput : nil
        refreshHostContextSnapshot(includeSelection: rawComposing.isEmpty && englishComposing.isEmpty)
        refreshClipboardPrivacyState()
        let composingContextChanged = (!rawComposing.isEmpty || !englishComposing.isEmpty) &&
            previousContextBefore != hostSnapshot.beforeInput
        let now = CACurrentMediaTime()
        let fieldSig = currentHostFieldSignature
        let hostFieldChanged = !lastHostFieldSignature.isEmpty && lastHostFieldSignature != fieldSig
        lastHostFieldSignature = fieldSig
        let sinceInternalEdit = now - lastInternalEditTime
        if hostFieldChanged || sinceInternalEdit >= InputStabilityGuard.internalEditEchoWindow {
            if hostFieldChanged {
                // 切换输入框后，候选学习撤销不能跨宿主正文边界继续生效。
                lastSelectionUndo = nil
            }
            let hadUndo = undoHistory.current != nil
            undoHistory.clearForExternalDocumentChange()
            undoHideTimer?.invalidate()
            undoHideTimer = nil
            if hadUndo { refreshToolbar() }
        }
        let sinceKeystroke = now - lastUserKeystrokeTime
        let sinceReturn = now - lastReturnTapTime

        if aiPromptDraft == nil {
            if hostFieldChanged {
                adaptToHostTraits()
            } else if sinceInternalEdit >= InputStabilityGuard.internalEditEchoWindow {
                adaptToHostTraits()
            }

            let shouldClearComposing = InputStabilityGuard.shouldClearComposingOnTextDidChange(
                hasRawComposing: !rawComposing.isEmpty,
                hasEnglishComposing: !englishComposing.isEmpty,
                hasActiveMarkedText: hasActiveMarkedText,
                hostFieldChanged: hostFieldChanged,
                secondsSinceLastInternalEdit: sinceInternalEdit,
                secondsSinceLastKeystroke: sinceKeystroke,
                secondsSinceLastReturn: sinceReturn
            )

            if shouldClearComposing {
                lastSelectionUndo = nil
                syncSmartQuoteStateFromHost()
                if hostFieldChanged {
                    // 切换到了新输入框：旧框里的 markedText 已不适用，只重置本地标志避免往新框误发空 setMarkedText
                    hasActiveMarkedText = false
                    activeMarkedTextLength = 0
                    clearAllComposing(clearMarkedInHost: false)
                } else {
                    clearAllComposing(clearMarkedInHost: true)
                }
                refreshUI()
                autoCapitalizeIfNeeded()
            } else {
                // 保护正在输入中的中文/拼音不被发送后的异步 textDidChange 误清空（彻底根治点发送后莫名吞字）
                if InputStabilityGuard.shouldClearEnglishComposingOnTextDidChange(
                    englishComposing: englishComposing,
                    documentBeforeInput: hostSnapshot.beforeInput,
                    hostFieldChanged: hostFieldChanged,
                    secondsSinceLastInternalEdit: sinceInternalEdit,
                    secondsSinceLastKeystroke: sinceKeystroke,
                    secondsSinceLastReturn: sinceReturn
                ) {
                    englishComposing = ""
                    currentCandidates = []
                    refreshToolbar()
                }
                if composingContextChanged && !hostFieldChanged &&
                    sinceInternalEdit >= InputStabilityGuard.internalEditEchoWindow {
                    if !rawComposing.isEmpty {
                        // 上文变化会影响二元词频及结构化消歧，必须推进候选代际。
                        recomputeCandidates()
                    } else {
                        recomputeEnglishSuggestions()
                    }
                } else if InputStabilityGuard.shouldRefreshIdleSuggestionsOnTextDidChange(
                    hasRawComposing: !rawComposing.isEmpty,
                    hasEnglishComposing: !englishComposing.isEmpty,
                    hostFieldChanged: hostFieldChanged,
                    secondsSinceLastInternalEdit: sinceInternalEdit,
                    secondsSinceLastKeystroke: sinceKeystroke,
                    secondsSinceLastReturn: sinceReturn
                ) {
                    lastSelectionUndo = nil
                    syncSmartQuoteStateFromHost()
                    updateIdleSuggestions()
                    autoCapitalizeIfNeeded()
                }
            }
        }
        updateReturnKeyAppearance()
        // 打字热路径绝不频繁跨进程查 UIPasteboard，避免每敲一字卡顿
        if rawComposing.isEmpty && englishComposing.isEmpty && sinceKeystroke >= 0.8 {
            refreshClipboardState(force: false)
        }
    }

    // MARK: - 视图初始化

    private func setupHierarchy() {
        rootContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootContainer)
        NSLayoutConstraint.activate([
            rootContainer.topAnchor.constraint(equalTo: view.topAnchor),
            rootContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            rootContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rootContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        backdropView.translatesAutoresizingMaskIntoConstraints = false
        rootContainer.addSubview(backdropView)
        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: rootContainer.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: rootContainer.bottomAnchor),
            backdropView.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
        ])

        liveDockView.translatesAutoresizingMaskIntoConstraints = false
        rootContainer.addSubview(liveDockView)

        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        rootContainer.addSubview(toolbarView)

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.clipsToBounds = false
        lettersCanvas.clipsToBounds = false
        rootContainer.addSubview(bodyContainer)

        // 水平方向严格贴齐 safeAreaLayoutGuide：竖屏与全宽完全一致，横屏刘海/灵动岛自动避让绝不裁切左右边缘键帽！
        let safeGuide = rootContainer.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            liveDockView.topAnchor.constraint(equalTo: rootContainer.topAnchor),
            liveDockView.leadingAnchor.constraint(equalTo: safeGuide.leadingAnchor),
            liveDockView.trailingAnchor.constraint(equalTo: safeGuide.trailingAnchor),
            {
                let c = liveDockView.heightAnchor.constraint(equalToConstant: 0)
                c.priority = UILayoutPriority(998)
                self.liveDockHeightConstraint = c
                return c
            }(),

            toolbarView.topAnchor.constraint(equalTo: liveDockView.bottomAnchor),
            toolbarView.leadingAnchor.constraint(equalTo: safeGuide.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: safeGuide.trailingAnchor),
            {
                let c = toolbarView.heightAnchor.constraint(equalToConstant: effectiveToolbarHeight)
                c.priority = UILayoutPriority(998)
                self.toolbarHeightConstraint = c
                return c
            }(),

            bodyContainer.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            bodyContainer.leadingAnchor.constraint(equalTo: safeGuide.leadingAnchor),
            bodyContainer.trailingAnchor.constraint(equalTo: safeGuide.trailingAnchor),
            bodyContainer.bottomAnchor.constraint(equalTo: rootContainer.bottomAnchor),
        ])

        mountSubpanelIfNeeded(lettersCanvas)
        if isUsingT9Layout {
            mountSubpanelIfNeeded(t9Canvas)
        }

        let totalH = effectiveToolbarHeight + CGFloat(settings.keyboardBodyHeight)
        let hc = view.heightAnchor.constraint(equalToConstant: totalH)
        hc.priority = UILayoutPriority(999)
        hc.isActive = true
        self.heightConstraint = hc

        updateVisiblePanel()
    }

    func mountSubpanelIfNeeded(_ panel: UIView) {
        panelRegistry.mountIfNeeded(panel, inside: bodyContainer)
    }

    private func preloadEngine() {
        let shouldSyncVaultVocab = !settings.incognitoModeEnabled && settings.userLearningEnabled
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let eng = PinyinEngine()
            eng.userLexicon.pruneStaleEntries()
            if shouldSyncVaultVocab {
                _ = ObsidianMemoryVaultEngine.syncLearnedVocabToUserLexicon(eng.userLexicon)
            }
            let service = CandidateService(engine: eng)
            DispatchQueue.main.async {
                self?.engine = eng
                self?.candidateService = service
                if self?.rawComposing.isEmpty == false || self?.englishComposing.isEmpty == false {
                    self?.recomputeCandidates()
                }
            }
        }
    }

    func refreshCachedAIPrefs() {
        let aiCfg = AIConfig.load()
        cachedAITriggerPrefix = aiCfg.aiTriggerPrefix
        cachedAIContextCharLimit = aiCfg.aiContextCharLimit
        cachedCustomPrompts = aiCfg.customPrompts
        cachedAIPipelines = aiCfg.aiPipelines
    }

    func reloadConfigurationIfNeeded() {
        lastConfigLoadedAt = CACurrentMediaTime()
        let lexiconStamps = ["user_dict.sqlite", "user_dict.sqlite-wal"].map { AppGroup.fileStamp(of: $0) }
        if lexiconStamps != userLexiconStamps {
            userLexiconStamps = lexiconStamps
            engine?.invalidateCache()
            if let candidateService {
                Task { await candidateService.invalidateCache() }
            }
        }
        refreshCachedAIPrefs()
        let newSettings = LingxiSettings.load(force: true)
        let newTheme = ThemeCustomization.load(force: true)
        let newBgStamp = newTheme.customBackgroundFileName.flatMap { AppGroup.fileStamp(of: $0) }
        let bgChanged = newBgStamp != customBackgroundStamp
        let darkNow = isDarkInterface
        let darkMismatch = (newTheme.appearanceMode == .followSystem && darkNow != lastResolvedDarkAppearance)
        let settingsChanged = newSettings != settings
        if settingsChanged || newTheme != themeCustomization || bgChanged || darkMismatch {
            let schemeOrLayoutChanged = newSettings.inputScheme != settings.inputScheme || newSettings.layoutMode != settings.layoutMode
            settings = newSettings
            themeCustomization = newTheme
            customBackgroundStamp = newBgStamp
            lastResolvedDarkAppearance = darkNow
            resolvedTheme = ResolvedTheme.resolve(
                customization: themeCustomization,
                isDarkAppearance: darkNow,
                targetSize: view.bounds.size.width > 10 ? view.bounds.size : CGSize(width: 430, height: 280)
            )
            if schemeOrLayoutChanged {
                lastSelectionUndo = nil
                clearUndoBuffer()
                clearAllComposing()
            }
            toolbarHeightConstraint?.constant = effectiveToolbarHeight
            updatePreferredHeight()
            applyThemeAndSettings()
            if settingsChanged {
                if !rawComposing.isEmpty {
                    recomputeCandidates()
                } else if englishComposing.isEmpty {
                    updateIdleSuggestions()
                }
            }
        }
    }

    var isDarkInterface: Bool {
        // 优先尊重宿主输入框显式请求的 keyboardAppearance（例如浅色系统下抖音/B站暗色评论区），再回退系统样式
        if let appearance = textDocumentProxy.keyboardAppearance {
            if appearance == .dark { return true }
            if appearance == .light { return false }
        }
        switch traitCollection.userInterfaceStyle {
        case .dark:
            return true
        case .light:
            return false
        case .unspecified:
            return lastResolvedDarkAppearance ?? false
        @unknown default:
            return lastResolvedDarkAppearance ?? false
        }
    }

    var isUsingT9Layout: Bool {
        settings.layoutMode == .t9Nine && !isEnglishMode && !settings.inputScheme.isWubi
    }

    var activeContextBeforeCursor: String? {
        if let draft = aiPromptDraft { return draft }
        if isTranslateMode { return translateSourceBuffer }
        ensureHostSnapshot()
        return hostSnapshot.beforeInput
    }

    var isSecureField: Bool {
        ensureHostSnapshot()
        return hostSnapshot.isSecure
    }

    var cachedKeyboardType: UIKeyboardType {
        ensureHostSnapshot()
        return hostSnapshot.keyboardType
    }

    var punctuationField: SmartPunctuation.Field {
        if aiPromptDraft != nil || isTranslateMode { return .text }
        switch cachedKeyboardType {
        case .URL: return .url
        case .emailAddress: return .email
        case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad: return .number
        default: return .text
        }
    }

    /// 打字统计只看三件事：统计开关、无痕模式、密码框；不依赖完全访问或个人学习开关。
    /// typed 为 false 表示 AI、语音等整段插入，计入字数但不算到当前输入方案上。
    func typingStatsContext(typed: Bool = true) -> TypingStatsRecordingContext {
        var context = TypingStatsRecordingContext(settings: settings, isSecureField: isSecureField, isEnglish: isEnglishMode)
        if !typed { context.scheme = "other" }
        return context
    }

    var allowsPersonalLearning: Bool {
        PrivacyGate.allows(
            .learnWord,
            in: PrivacyContext(
                isFullAccess: hasFullAccess,
                isIncognito: settings.incognitoModeEnabled,
                isSecureField: isSecureField
            )
        ) && settings.userLearningEnabled
    }

    /// 密码框、邮箱、网址输入框中不自动插入中英/中数盘古空格（对齐 WowType `autospace.rs`）。
    var shouldAllowPanguSpace: Bool {
        guard !isSecureField else { return false }
        switch cachedKeyboardType {
        case .emailAddress, .URL, .webSearch, .twitter, .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
            return false
        default:
            return true
        }
    }

    /// 根据宿主输入框的 `keyboardType` 与密码属性自动适配面板与隐私策略，离开特殊输入框时自动恢复默认中/英与字母键盘。
    private func adaptToHostTraits() {
        lettersCanvas.allowsTouchLearning = allowsPersonalLearning
        let kbType = cachedKeyboardType
        let sig = "\(kbType.rawValue)-\(isSecureField)"
        guard sig != lastAdaptedTraitSignature else { return }
        lastAdaptedTraitSignature = sig

        switch kbType {
        case .numberPad, .phonePad, .decimalPad, .numbersAndPunctuation, .asciiCapableNumberPad:
            if activePanel == .letters {
                didAutoSwitchToNumbers = true
                switchToPanel(.numbers)
            }
        case .emailAddress, .URL, .asciiCapable:
            if didAutoSwitchToNumbers && activePanel == .numbers {
                didAutoSwitchToNumbers = false
                switchToPanel(.letters)
            } else if activePanel == .numbers {
                switchToPanel(.letters)
            }
            if !isEnglishMode {
                didAutoSwitchToEnglish = true
                isEnglishMode = true
                shiftState = .lowercase
                // 切到英文后九宫格会切回 26 键，顶部数字行高度需同步重算。
                updatePreferredHeight()
                refreshUI()
            } else if shiftState == .shifted {
                shiftState = .lowercase
                refreshCanvas()
            }
        default:
            var needsRefresh = false
            if didAutoSwitchToNumbers && activePanel == .numbers {
                didAutoSwitchToNumbers = false
                switchToPanel(.letters)
            }
            if isSecureField {
                if !isEnglishMode {
                    didAutoSwitchToEnglish = true
                    isEnglishMode = true
                    shiftState = .lowercase
                    needsRefresh = true
                }
            } else if didAutoSwitchToEnglish {
                didAutoSwitchToEnglish = false
                if isEnglishMode {
                    isEnglishMode = false
                    shiftState = .lowercase
                    needsRefresh = true
                }
            }
            if needsRefresh {
                updatePreferredHeight()
                refreshUI()
            }
        }
    }

    func updatePreferredHeight() {
        let isCompactLandscape = traitCollection.verticalSizeClass == .compact
        let isRegularPad = traitCollection.horizontalSizeClass == .regular && traitCollection.verticalSizeClass == .regular
        let numRowExtra: CGFloat = (settings.showNumberRow && !isUsingT9Layout) ? (isCompactLandscape ? 22 : 34) : 0
        var baseH = CGFloat(settings.keyboardBodyHeight) + numRowExtra
        if isCompactLandscape {
            // iPhone 横屏自动收紧键盘高度，防止遮挡宿主 App 输入框
            baseH = min(baseH, settings.showNumberRow ? 184 : 168)
        } else if isRegularPad {
            baseH += 26
        }
        let bodyH: CGFloat
        if activePanel == .ai {
            if panelRegistry.isCreated(.aiPanel) && aiPanel.isExpandedReadingHeight {
                bodyH = isCompactLandscape ? max(baseH, 218) : max(baseH, 380)
            } else {
                bodyH = isCompactLandscape ? max(baseH, 194) : max(baseH, 312)
            }
        } else if activePanel == .screenshot {
            if panelRegistry.isCreated(.screenshotPanel) && screenshotPanel.isExpandedReadingHeight {
                bodyH = isCompactLandscape ? max(baseH, 218) : max(baseH, 380)
            } else {
                bodyH = isCompactLandscape ? max(baseH, 194) : max(baseH, 316)
            }
        } else if activePanel == .voice {
            bodyH = isCompactLandscape ? max(baseH, 194) : max(baseH, 296)
        } else if activePanel == .clipboard || activePanel == .emoji {
            bodyH = isCompactLandscape ? max(baseH, 184) : max(baseH, 268)
        } else if activePanel == .editPad {
            // 编辑台为 5 行按钮，保证每行有足够可点高度。
            bodyH = isCompactLandscape ? max(baseH, 214) : max(baseH, 286)
        } else {
            bodyH = baseH
        }
        let dockH = currentLiveDockMode().preferredHeight
        let totalH = dockH + effectiveToolbarHeight + bodyH
        if let lc = liveDockHeightConstraint, abs(lc.constant - dockH) > 0.5 {
            lc.constant = dockH
        }
        if let hc = heightConstraint, abs(hc.constant - totalH) > 0.5 {
            hc.constant = totalH
        }
        lastAppliedDockHeight = dockH
        lastAppliedTotalHeight = totalH
    }

    private var currentLiveComposingPreview: String {
        if !rawComposing.isEmpty {
            if candidateComputeTask != nil { return rawComposing }
            return currentTokens.isEmpty ? rawComposing : PinyinSegmenter.displayPinyin(for: currentTokens)
        }
        return ""
    }

    func currentLiveDockMode() -> LiveInputDockView.Mode {
        if activePanel != .ai, let target = panelSearchTarget, let draft = aiPromptDraft {
            return .panelSearch(title: target.title, query: draft, liveComposing: currentLiveComposingPreview)
        }
        if activePanel != .ai, let draft = aiPromptDraft {
            return .aiDraft(draft: draft, liveComposing: currentLiveComposingPreview)
        }
        if isTranslateMode && activePanel != .ai {
            return .translate(LiveInputDockView.TranslateState(
                targetLanguage: settings.translateTargetLang,
                formalTone: settings.translateFormalTone,
                sourceText: translateSourceBuffer,
                liveComposing: currentLiveComposingPreview,
                translatedText: translatePreviewText,
                isTranslating: translateIsStreaming,
                errorText: translateErrorText
            ))
        }
        return .hidden
    }

    var clipboardPrivacyContext: PrivacyContext {
        PrivacyContext(
            isFullAccess: hasFullAccess,
            isIncognito: settings.incognitoModeEnabled,
            isSecureField: isSecureField
        )
    }

    func refreshClipboardPrivacyState() {
        if aiPromptDraftContainsClipboard,
           !PrivacyGate.allows(.readClipboardHistory, in: clipboardPrivacyContext) {
            aiPromptDraft = ""
            clearAllComposing(clearMarkedInHost: false)
        }
        if panelSearchTarget != nil, isPrivateInputContext {
            // 密码框/无痕边界：结束搜索并清掉面板筛选词，避免私密输入留在搜索状态里。
            discardPanelSearchState(clearPanelQueries: true)
            clearAllComposing(clearMarkedInHost: false)
            refreshToolbar()
        }
        if panelRegistry.isCreated(.aiPanel) {
            aiPanel.refreshClipboardPrivacyContext()
        }
        if panelRegistry.isCreated(.clipboardPanel) {
            clipboardPanel.refreshPrivacyContext()
        }
    }

    private func refreshSuggestionsAfterVaultRefresh() {
        guard viewIfLoaded?.window != nil,
              !settings.incognitoModeEnabled,
              !isSecureField,
              aiPromptDraft == nil,
              !isTranslateMode else { return }
        if !rawComposing.isEmpty {
            recomputeCandidates()
        } else if englishComposing.isEmpty {
            updateIdleSuggestions()
        }
    }

    func readClipboardTextForPaste() -> String? {
        ClipboardHistoryPastePolicy.text(
            context: clipboardPrivacyContext,
            systemText: { ConcealedPasteboard.readNonSensitiveString(hasFullAccess: self.hasFullAccess) },
            historyText: { ClipboardStore.items().first?.text }
        )
    }

    // MARK: - 事件绑定

    func setCandidatesExpanded(_ expanded: Bool) {
        setCandidatesExpanded(expanded, requery: true)
    }

    func setCandidatesExpanded(_ expanded: Bool, requery: Bool) {
        let wasExpanded = isCandidatesExpanded
        guard wasExpanded != expanded else { return }
        isCandidatesExpanded = expanded
        if expanded {
            syncExpandedCandidatesIfVisible()
        } else if !rawComposing.isEmpty {
            // Keep the collapsed bar within its candidate budget while the smaller async query runs.
            currentCandidates = Array(currentCandidates.prefix(CandidateQueryPolicy.collapsedLimit))
        }
        let isEditingSyllable = editingSyllableIndex != nil
        if !requery || isEditingSyllable {
            invalidateCandidateComputation(preservingCandidatePriority: !isEditingSyllable)
        }
        if requery, CandidateQueryPolicy.shouldRecomputeAfterExpansionChange(
            fromExpanded: wasExpanded,
            toExpanded: expanded,
            hasComposition: !rawComposing.isEmpty,
            isEditingSyllable: isEditingSyllable
        ) {
            // Recomputing also cancels any async result captured with the previous limit.
            recomputeCandidates(preserveCandidatePriority: true)
        }
    }

    private func wireCallbacks() {
        toolbarView.onSelectCandidate = { [weak self] idx in
            self?.selectCandidate(at: idx)
        }
        toolbarView.onLongPressCandidate = { [weak self] idx, _ in
            self?.handleLongPressCandidate(at: idx)
        }
        toolbarView.onToggleExpandCandidates = { [weak self] in
            guard let self else { return }
            self.setCandidatesExpanded(!self.isCandidatesExpanded)
            self.updateVisiblePanel()
            self.refreshToolbar()
        }
        toolbarView.onAction = { [weak self] action in
            self?.handleToolbarAction(action)
        }

        lettersCanvas.onEvent = { [weak self] event in
            self?.handleCanvasEvent(event)
        }
        lettersCanvas.onConfigureGlobeButton = { [weak self] btn in
            guard let self else { return }
            btn.addTarget(self, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
        }

        liveDockView.onAction = { [weak self] action in
            guard let self else { return }
            self.feedback.triggerKeyFeedback(tone: .modifier, settings: self.settings, hasFullAccess: self.hasFullAccess)
            switch action {
            case .cycleTranslateTarget:
                self.cycleTranslateTargetLanguage()
            case .toggleTranslateTone:
                self.settings.translateFormalTone.toggle()
                self.settings.save()
                self.translateErrorText = nil
                if !self.translateSourceBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.triggerTranslation(immediately: true)
                } else {
                    self.refreshToolbar()
                }
            case .pasteIntoTranslate:
                if let clip = self.readClipboardTextForPaste(), !clip.isEmpty {
                    self.clearAllComposing()
                    self.translateSourceBuffer = clip
                    self.triggerTranslation(immediately: true)
                } else {
                    self.translateErrorText = self.hasFullAccess ? "剪贴板为空，请先复制要翻译的内容" : "需开启「允许完全访问」才可读取剪贴板"
                    self.refreshToolbar()
                }
            case .openVoiceTranslator:
                self.handleOpenInKeyboardVoicePanel()
            case .clearTranslateSource:
                self.cancelLiveTranslation()
                self.clearAllComposing()
                self.translateSourceBuffer = ""
                self.translatePreviewText = ""
                self.translateIsStreaming = false
                self.translateErrorText = nil
                self.refreshUI()
            case .closeTranslate:
                self.toggleTranslateMode()
            case .commitTranslatedText:
                self.commitTranslatedOutput()
            case .commitTranslateSource:
                self.commitTranslateSourceOutput()
            case .tapTranslateErrorFix:
                if !self.hasFullAccess {
                    if let url = URL(string: "app-settings:") {
                        self.openURLFromExtension(url) { _ in }
                    }
                } else if let url = URL(string: "lingxi://ai-settings") {
                    self.openURLFromExtension(url) { _ in }
                }
            case .pasteIntoAIDraft:
                if let clip = self.readClipboardTextForPaste(), !clip.isEmpty {
                    let existing = self.aiPromptDraft ?? ""
                    self.aiPromptDraft = existing.isEmpty ? clip : (existing + " " + clip)
                    self.aiPromptDraftContainsClipboard = true
                    self.refreshUI()
                }
            case .clearAIDraft:
                self.clearAllComposing()
                self.aiPromptDraft = ""
                self.refreshUI()
            case .sendAIDraft:
                if self.panelSearchTarget != nil {
                    self.commitRawIfNeeded()
                    self.finishPanelSearch()
                } else {
                    self.handleToolbarAction(.sendAIPrompt)
                }
            case .returnToAIPanel:
                if self.panelSearchTarget != nil {
                    self.finishPanelSearch()
                    return
                }
                self.commitRawIfNeeded()
                let draft = self.aiPromptDraft ?? ""
                let draftContainsClipboard = self.aiPromptDraftContainsClipboard
                self.aiPromptDraft = nil
                self.switchToPanel(.ai)
                self.aiPanel.prepare(
                    theme: self.resolvedTheme,
                    hasFullAccess: self.hasFullAccess,
                    beforeCursor: self.hostSnapshot.beforeInput ?? "",
                    clipboardText: nil,
                    preferredAction: nil,
                    preservedDraft: draft,
                    preservedDraftContainsClipboard: draftContainsClipboard
                )
            }
        }
    }

}
