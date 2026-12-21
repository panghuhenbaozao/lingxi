import AVFoundation
import Speech
import UIKit

/// 键盘内嵌「🎙️ 实时语音转换」面板（v5.7.0 真正键盘内免跳转直录版）：
/// - 支持 6 种实时模式：说中文→英语 / 说英语→中文 / 中→日 / 日→中 / 中文速记 / 英文速记；
/// - 真正无需跳出微信/抖音、不依赖 App Group、不依赖 127.0.0.1 回环的键盘内直录架构：
///   1. 优先复用已预热的后台引擎（若 App Group 后台已在线）；
///   2. 否则直接启动内嵌 1×1 `WebKitAudioCaptureEngine`（`WKWebView` + `getUserMedia` + `AudioContext` 16kHz PCM，绕过 `AVAudioEngine` `561017449` 沙盒拦截！）；
///   3. 实时 16kHz PCM 流同时送入 Apple `SFSpeechAudioBufferRecognitionRequest`（边说边出字 + 实时流式双语翻译），并在停止后若端侧未授权/未出字时自动把 WAV 音频交给 Gemini / Whisper 云端直译兜底！
///   4. 任何权限不足或系统限制均即时给出明确原因与一键「全屏同传」「✨ 译框内听写」兜底，绝不静默没反应！
final class VoiceInputPanelView: UIView {
    var onInsertText: ((String) -> Void)?
    var onReplaceBeforeCursor: ((Int, String) -> Void)?
    var onFetchHostInputContext: (() -> String)?
    var onWarmUpHostVoiceEngine: ((@escaping (Bool) -> Void) -> Void)?
    var onOpenFullVoiceWorkbench: ((VoiceTranslateMode, @escaping (Bool) -> Void) -> Void)?
    var onOpenPermissions: ((@escaping (Bool) -> Void) -> Void)?
    var onClose: (() -> Void)?
    /// 隐私上下文提供者（含 isFullAccess / isIncognito / isSecureField），由宿主控制器注入。
    var clipboardPrivacyContextProvider: (() -> PrivacyContext)?

    private var theme: ResolvedTheme?
    private var hasFullAccess = false
    private var mode: VoiceTranslateMode = .zhToEn

    // 录音与转写状态
    private enum ActiveCaptureSource {
        case none
        case webKitDirect
        case hostBridge
    }
    private var captureSource: ActiveCaptureSource = .none
    private var isRecording: Bool { captureSource != .none }
    private var isStartingMic = false
    private var isCancellingHostStart = false
    /// 单调递增的采集会话 generation：每次开启新会话、取消/清空/切换会话都会递增。
    /// 所有异步回调（WebKit 引擎、SFSpeech、翻译流、防抖、看门狗、宿主桥接轮询）都携带创建时的
    /// generation，只有仍等于当前 generation 时才允许修改面板状态。
    private var captureGeneration = 0
    /// SFSpeech 回调 token：stopSpeechRecognizer(finish:) 会立即递增使其失效，
    /// 迟到的 final result / error 无法覆盖 transcriptText 或触发重复翻译/云端兜底。
    private var speechRecognitionToken = 0
    /// 当前宿主桥接会话对应的 sessionID（发送给宿主并在 VoiceIPCState.sessionID 中回传校验；0 = 旧版宿主）。
    private var hostBridgeSessionID = 0
    /// 隐私护盾开启时，云端语音兜底需要用户明确确认才能把原始 WAV 发给服务商；这里暂存本次待确认请求。
    private struct PendingAudioFallback {
        let pcm16Data: Data
        let durationSec: Double
        let generation: Int
        let providerLabel: String
    }
    private var pendingAudioFallback: PendingAudioFallback?
    private var hostEngineWarm = false
    private var isProbing = false
    private var isPollingBridge = false
    private var transcriptText = ""
    private var translatedText = ""
    private var pendingReplaceCount = 0
    private var statusMessage = "点击左下「🎙️ 开始说话」，直接在键盘内实时语音转换"
    /// Apple SFSpeech 端侧隐私策略结果提示：被拦截时显示拦截原因，在线兜底时显示披露文案。
    private var speechPolicyNotice: String?

    // Tier 1: 键盘内免跳转 WKWebView 麦克风 + SFSpeechAudioBufferRecognitionRequest（零 AVAudioEngine，彻底绕过 561017449）
    private var webCaptureEngine: WebKitAudioCaptureEngine?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var speechTask: SFSpeechRecognitionTask?
    private let pcmFormat16k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
    private var liveTranslateDebounceTask: Task<Void, Never>?
    private var liveTranslateStreamTask: Task<Void, Never>?
    private var lastTranslatedSourceSnapshot = ""
    private var recordedDurationStart: CFTimeInterval = 0

    // 通用 AI 翻译 / 音频云端识别客户端
    private let aiClient = AIClient(timeout: 30)

    // Tier 2: 后台语音桥接监听（App Group 已通时复用）
    private var stateObserver: AppGroupNotifications.Observer?
    private var bridgePollTimer: Timer?
    private var bridgePollTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var hostStartTask: Task<Void, Never>?
    private var bridgeStopTask: Task<Void, Never>?

    // UI 控件
    private let modeScroll = LingxiScrollView()
    private let modeStack = UIStackView()
    private let flipButton = ActionClosureButton(type: .system)
    private let closeButton = ActionClosureButton(type: .system)

    private let statusPillLabel = UILabel()
    private let levelBarTrack = UIView()
    private let levelBarFill = UIView()
    private var currentAudioLevel: CGFloat = 0

    private let sourceCard = UIView()
    private let sourceLabel = UILabel()
    private let resultTextView = UITextView()

    private let utilityBar = UIStackView()
    private let dictationConvertBtn = ActionClosureButton(type: .system)
    private let offlineCleanBtn = ActionClosureButton(type: .system)
    private let fullWorkbenchBtn = ActionClosureButton(type: .system)

    private let bottomBar = UIStackView()
    private let recordButton = ActionClosureButton(type: .system)
    private let clearButton = ActionClosureButton(type: .system)
    private let copyButton = ActionClosureButton(type: .system)
    private let insertButton = ActionClosureButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        stateObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.voiceState) { [weak self] in
            self?.syncFromSharedStateIfAvailable()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        bridgePollTimer?.invalidate()
        bridgePollTask?.cancel()
        probeTask?.cancel()
        hostStartTask?.cancel()
        bridgeStopTask?.cancel()
        liveTranslateDebounceTask?.cancel()
        liveTranslateStreamTask?.cancel()
        speechRequest?.endAudio()
        speechTask?.cancel()
        webCaptureEngine?.teardown()
    }

    private func scaledFont(_ size: CGFloat, weight: UIFont.Weight) -> UIFont {
        // P2-3：支持动态字体（放大上限 1.45x），避免固定字号在辅助字号下不可读。
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return UIFontMetrics.default.scaledFont(for: base, maximumPointSize: size * 1.45)
    }

    private func configureTitleFont(_ button: UIButton, size: CGFloat, weight: UIFont.Weight) {
        button.titleLabel?.font = scaledFont(size, weight: weight)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
    }

    private func setupViews() {
        modeScroll.showsHorizontalScrollIndicator = false
        addSubview(modeScroll)
        modeStack.axis = .horizontal
        modeStack.spacing = 6
        modeStack.alignment = .center
        modeScroll.addSubview(modeStack)

        flipButton.setTitle("⇄", for: .normal)
        configureTitleFont(flipButton, size: 14, weight: .bold)
        flipButton.layer.cornerRadius = 10
        flipButton.layer.cornerCurve = .continuous
        flipButton.accessibilityLabel = "一键互换语种方向"
        flipButton.accessibilityHint = "交换原文与译文的语言方向"
        flipButton.actionHandler = { [weak self] in
            guard let self else { return }
            self.selectMode(self.mode.flipped)
        }
        addSubview(flipButton)

        closeButton.setTitle("返回", for: .normal)
        configureTitleFont(closeButton, size: 12, weight: .semibold)
        closeButton.layer.cornerRadius = 10
        closeButton.layer.cornerCurve = .continuous
        closeButton.accessibilityLabel = "返回"
        closeButton.accessibilityHint = "停止录音并关闭语音面板"
        closeButton.actionHandler = { [weak self] in
            self?.stopAllRecording(runFinalTranslate: false)
            self?.teardownWebAudio()
            self?.onClose?()
        }
        addSubview(closeButton)

        statusPillLabel.font = scaledFont(11.5, weight: .semibold)
        statusPillLabel.adjustsFontForContentSizeCategory = true
        statusPillLabel.numberOfLines = 1
        statusPillLabel.lineBreakMode = .byTruncatingTail
        statusPillLabel.isAccessibilityElement = true
        statusPillLabel.accessibilityLabel = "语音状态"
        statusPillLabel.accessibilityTraits = .staticText
        addSubview(statusPillLabel)

        levelBarTrack.layer.cornerRadius = 2.5
        levelBarTrack.clipsToBounds = true
        levelBarTrack.isAccessibilityElement = true
        levelBarTrack.accessibilityLabel = "麦克风音量"
        levelBarTrack.accessibilityTraits = .updatesFrequently
        addSubview(levelBarTrack)
        levelBarFill.layer.cornerRadius = 2.5
        levelBarTrack.addSubview(levelBarFill)

        sourceCard.layer.cornerRadius = 9
        sourceCard.layer.cornerCurve = .continuous
        addSubview(sourceCard)

        sourceLabel.font = scaledFont(12.5, weight: .medium)
        sourceLabel.adjustsFontForContentSizeCategory = true
        sourceLabel.numberOfLines = 2
        sourceLabel.lineBreakMode = .byTruncatingHead
        sourceLabel.accessibilityLabel = "识别原文"
        sourceCard.addSubview(sourceLabel)

        resultTextView.isEditable = false
        resultTextView.isSelectable = true
        resultTextView.font = scaledFont(14, weight: .medium)
        resultTextView.adjustsFontForContentSizeCategory = true
        resultTextView.accessibilityLabel = "识别与翻译结果"
        resultTextView.layer.cornerRadius = 11
        resultTextView.layer.cornerCurve = .continuous
        resultTextView.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        addSubview(resultTextView)

        utilityBar.axis = .horizontal
        utilityBar.spacing = 6
        utilityBar.distribution = .fill
        addSubview(utilityBar)

        dictationConvertBtn.setTitle("✨ 译框内听写", for: .normal)
        configureTitleFont(dictationConvertBtn, size: 12, weight: .bold)
        dictationConvertBtn.accessibilityHint = "对结果框内已有文本重新听写并翻译"
        dictationConvertBtn.layer.cornerRadius = 9
        dictationConvertBtn.layer.cornerCurve = .continuous
        dictationConvertBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        dictationConvertBtn.actionHandler = { [weak self] in
            self?.handleDictationConvertTap()
        }
        utilityBar.addArrangedSubview(dictationConvertBtn)

        offlineCleanBtn.setTitle("⚡ 离线去口水", for: .normal)
        configureTitleFont(offlineCleanBtn, size: 11.5, weight: .semibold)
        offlineCleanBtn.accessibilityHint = "离线清理口语冗余词，不发送网络请求"
        offlineCleanBtn.layer.cornerRadius = 9
        offlineCleanBtn.layer.cornerCurve = .continuous
        offlineCleanBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 9, bottom: 6, right: 9)
        offlineCleanBtn.setContentHuggingPriority(.required, for: .horizontal)
        offlineCleanBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        offlineCleanBtn.actionHandler = { [weak self] in
            self?.handleOfflineVoiceCleanTap()
        }
        utilityBar.addArrangedSubview(offlineCleanBtn)

        fullWorkbenchBtn.setTitle("全屏同传", for: .normal)
        configureTitleFont(fullWorkbenchBtn, size: 11.5, weight: .semibold)
        fullWorkbenchBtn.accessibilityHint = "打开全屏实时同传工作台"
        fullWorkbenchBtn.layer.cornerRadius = 9
        fullWorkbenchBtn.layer.cornerCurve = .continuous
        fullWorkbenchBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        fullWorkbenchBtn.setContentHuggingPriority(.required, for: .horizontal)
        fullWorkbenchBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        fullWorkbenchBtn.actionHandler = { [weak self] in
            self?.triggerFullWorkbenchWithFeedback()
        }
        utilityBar.addArrangedSubview(fullWorkbenchBtn)

        bottomBar.axis = .horizontal
        bottomBar.spacing = 6
        bottomBar.distribution = .fill
        addSubview(bottomBar)

        recordButton.setTitle("🎙️ 开始说话", for: .normal)
        configureTitleFont(recordButton, size: 13.5, weight: .bold)
        recordButton.layer.cornerRadius = 10
        recordButton.layer.cornerCurve = .continuous
        recordButton.accessibilityHint = "开始或停止键盘内语音识别与翻译"
        recordButton.actionHandler = { [weak self] in self?.handlePrimaryRecordTap() }

        clearButton.setTitle("清空", for: .normal)
        configureTitleFont(clearButton, size: 12.5, weight: .semibold)
        clearButton.accessibilityLabel = "清空识别内容"
        clearButton.accessibilityHint = "清空原文和译文"
        clearButton.layer.cornerRadius = 10
        clearButton.layer.cornerCurve = .continuous
        clearButton.widthAnchor.constraint(equalToConstant: 46).isActive = true
        clearButton.actionHandler = { [weak self] in self?.handleClear() }

        copyButton.setTitle("复制", for: .normal)
        configureTitleFont(copyButton, size: 12.5, weight: .semibold)
        copyButton.accessibilityLabel = "复制结果"
        copyButton.accessibilityHint = "复制完整结果到剪贴板"
        copyButton.layer.cornerRadius = 10
        copyButton.layer.cornerCurve = .continuous
        copyButton.widthAnchor.constraint(equalToConstant: 50).isActive = true
        copyButton.actionHandler = { [weak self] in self?.handleCopy() }

        insertButton.setTitle("插入上屏", for: .normal)
        configureTitleFont(insertButton, size: 13, weight: .bold)
        insertButton.accessibilityLabel = "插入上屏"
        insertButton.accessibilityHint = "把译文插入到当前输入框"
        insertButton.layer.cornerRadius = 10
        insertButton.layer.cornerCurve = .continuous
        insertButton.widthAnchor.constraint(equalToConstant: 76).isActive = true
        insertButton.actionHandler = { [weak self] in self?.handleInsert() }

        [recordButton, clearButton, copyButton, insertButton].forEach { bottomBar.addArrangedSubview($0) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 10, bounds.height > 10 else { return }
        let compact = bounds.height < 225
        let pad: CGFloat = 8
        let topY: CGFloat = compact ? 4 : 7
        let topH: CGFloat = compact ? 26 : 30
        let vGap: CGFloat = compact ? 3 : 5
        let closeW: CGFloat = 44
        let flipW: CGFloat = 34

        closeButton.frame = CGRect(x: bounds.width - pad - closeW, y: topY, width: closeW, height: topH)
        flipButton.frame = CGRect(x: closeButton.frame.minX - 5 - flipW, y: topY, width: flipW, height: topH)

        let modeW = max(80, flipButton.frame.minX - 6)
        modeScroll.frame = CGRect(x: 0, y: topY, width: modeW, height: topH)
        let natW = ceil(modeStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
        modeStack.frame = CGRect(x: pad, y: 0, width: natW, height: topH)
        modeScroll.contentSize = CGSize(width: max(modeW, natW + pad * 2), height: topH)

        let statusY = modeScroll.frame.maxY + vGap
        let statusH: CGFloat = compact ? 14 : 16
        statusPillLabel.frame = CGRect(x: pad + 2, y: statusY, width: bounds.width - pad * 2 - 4, height: statusH)

        let lvlY = statusPillLabel.frame.maxY + 2
        let lvlH: CGFloat = compact ? 4 : 5
        let trackW = max(40, bounds.width - pad * 2)
        levelBarTrack.frame = CGRect(x: pad, y: lvlY, width: trackW, height: lvlH)
        let fillW = isRecording ? max(8, trackW * min(1, max(0.06, currentAudioLevel))) : 0
        levelBarFill.frame = CGRect(x: 0, y: 0, width: fillW, height: lvlH)

        let bottomH: CGFloat = compact ? 32 : 38
        let bottomPad: CGFloat = compact ? 4 : 7
        bottomBar.frame = CGRect(x: pad, y: bounds.height - bottomH - bottomPad, width: bounds.width - pad * 2, height: bottomH)

        let utilH: CGFloat = compact ? 26 : 32
        utilityBar.frame = CGRect(x: pad, y: bottomBar.frame.minY - utilH - vGap, width: bounds.width - pad * 2, height: utilH)

        let srcY = levelBarTrack.frame.maxY + vGap
        let srcH: CGFloat = compact ? 26 : 34
        sourceCard.frame = CGRect(x: pad, y: srcY, width: bounds.width - pad * 2, height: srcH)
        sourceLabel.frame = sourceCard.bounds.insetBy(dx: 9, dy: compact ? 2 : 4)

        let resY = sourceCard.frame.maxY + vGap
        let availH = max(20, utilityBar.frame.minY - resY - vGap)
        resultTextView.frame = CGRect(x: pad, y: resY, width: bounds.width - pad * 2, height: availH)
    }

    /// P2-3：把视觉高度 < 44pt 的按钮触控热区扩展到至少 44×44pt（不改动视觉布局与面板高度）。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if let hit, hit !== self { return hit }
        let interactiveButtons: [UIButton] = [flipButton, closeButton, dictationConvertBtn, offlineCleanBtn, fullWorkbenchBtn, recordButton, clearButton, copyButton, insertButton]
        var best: (UIButton, CGFloat)?
        for button in interactiveButtons where !button.isHidden && button.isEnabled && button.alpha > 0.05 {
            let frameInSelf = button.convert(button.bounds, to: self)
            let targetW = max(frameInSelf.width, 44)
            let targetH = max(frameInSelf.height, 44)
            let expanded = frameInSelf.insetBy(dx: (frameInSelf.width - targetW) / 2, dy: (frameInSelf.height - targetH) / 2)
            guard expanded.contains(point) else { continue }
            // 热区重叠时选最近的中心点，避免误触。
            let dx = point.x - frameInSelf.midX
            let dy = point.y - frameInSelf.midY
            let dist = dx * dx + dy * dy
            if best == nil || dist < best!.1 { best = (button, dist) }
        }
        if let best { return best.0 }
        return hit
    }

    // MARK: - 生命周期与配置

    func prepare(theme: ResolvedTheme, hasFullAccess: Bool) {
        self.theme = theme
        self.hasFullAccess = hasFullAccess
        let sharedWarm = VoiceIPCBridge.readStateFromShared()?.isHeartbeatFresh == true
        self.hostEngineWarm = sharedWarm
        applyTheme(theme)
        if !hasFullAccess {
            statusMessage = "⚠️ 请先开启「允许完全访问」权限，即可在键盘内直接录音并实时互译"
        } else if !isRecording {
            statusMessage = "🟢 键盘内语音已就绪 · 直接点左下「🎙️ 开始说话」（无需跳出 App）"
        }
        updateRecordButtonStyle()
        refreshDisplays()
        probeHostVoiceEngine()
        // 按需懒加载 WKWebView：仅在点击录音且后台引擎未在线时创建，避免打开语音面板即常驻 10MB+ WebContent 内存
    }

    func refreshEngineStatus(hasFullAccess: Bool) {
        self.hasFullAccess = hasFullAccess
        probeHostVoiceEngine()
        updateRecordButtonStyle()
        refreshDisplays()
    }

    func teardownWebAudio() {
        // 放弃当前会话：递增 generation，使所有在途回调/翻译流/轮询/看门狗全部失效。
        _ = beginNewCaptureGeneration()
        hostBridgeSessionID = 0
        pendingAudioFallback = nil
        speechPolicyNotice = nil
        speechRecognitionToken = VoiceCaptureGeneration.next(speechRecognitionToken)
        speechRequest?.endAudio()
        speechTask?.cancel()
        speechRequest = nil
        speechTask = nil
        liveTranslateDebounceTask?.cancel()
        liveTranslateDebounceTask = nil
        liveTranslateStreamTask?.cancel()
        liveTranslateStreamTask = nil
        isStartingMic = false
        recordButton.isEnabled = !isCancellingHostStart
        bridgePollTimer?.invalidate()
        bridgePollTimer = nil
        bridgePollTask?.cancel()
        bridgePollTask = nil
        probeTask?.cancel()
        probeTask = nil
        isProbing = false
        hostStartTask?.cancel()
        hostStartTask = nil
        bridgeStopTask?.cancel()
        bridgeStopTask = nil
        webCaptureEngine?.teardown()
        webCaptureEngine = nil
    }

    @discardableResult
    private func beginNewCaptureGeneration() -> Int {
        captureGeneration = VoiceCaptureGeneration.next(captureGeneration)
        return captureGeneration
    }

    private func isCurrentGeneration(_ generation: Int) -> Bool {
        VoiceCaptureGeneration.isCurrent(generation, current: captureGeneration)
    }

    func applyTheme(_ theme: ResolvedTheme) {
        self.theme = theme
        backgroundColor = theme.canvasTop.withAlphaComponent(0.98)

        flipButton.backgroundColor = theme.specialKeyFill
        flipButton.setTitleColor(theme.candidateHighlight, for: .normal)
        closeButton.backgroundColor = theme.specialKeyFill
        closeButton.setTitleColor(theme.keyText, for: .normal)

        statusPillLabel.textColor = theme.keyHintText
        levelBarTrack.backgroundColor = theme.specialKeyFill
        levelBarFill.backgroundColor = isRecording ? .systemRed : theme.accentFill

        sourceCard.backgroundColor = theme.specialKeyFill.withAlphaComponent(0.65)
        sourceLabel.textColor = theme.keyText

        resultTextView.backgroundColor = theme.keyFill.withAlphaComponent(0.96)
        resultTextView.textColor = theme.keyText
        resultTextView.tintColor = theme.accentFill

        dictationConvertBtn.backgroundColor = theme.accentFill.withAlphaComponent(0.16)
        dictationConvertBtn.setTitleColor(theme.candidateHighlight, for: .normal)
        offlineCleanBtn.backgroundColor = theme.specialKeyFill
        offlineCleanBtn.setTitleColor(theme.keyText, for: .normal)
        fullWorkbenchBtn.backgroundColor = theme.specialKeyFill
        fullWorkbenchBtn.setTitleColor(theme.keyText, for: .normal)

        updateRecordButtonStyle()
        clearButton.backgroundColor = theme.specialKeyFill
        clearButton.setTitleColor(theme.keyText, for: .normal)
        copyButton.backgroundColor = theme.specialKeyFill
        copyButton.setTitleColor(theme.keyText, for: .normal)
        insertButton.backgroundColor = theme.accentFill
        insertButton.setTitleColor(theme.accentText, for: .normal)
        rebuildModePills()
    }

    func stopAllRecording(runFinalTranslate: Bool = false) {
        let stoppingHostSessionID = hostBridgeSessionID
        if isStartingMic, hostStartTask != nil {
            isCancellingHostStart = true
        }
        if !runFinalTranslate {
            // 放弃当前会话（取消/清空/关闭/切换）：递增 generation 使旧回调与最终翻译结果全部失效。
            _ = beginNewCaptureGeneration()
            pendingAudioFallback = nil
            speechPolicyNotice = nil
        }
        hostBridgeSessionID = 0
        isStartingMic = false
        isPollingBridge = false
        bridgePollTimer?.invalidate()
        bridgePollTimer = nil
        bridgePollTask?.cancel()
        bridgePollTask = nil
        probeTask?.cancel()
        probeTask = nil
        isProbing = false
        hostStartTask?.cancel()
        hostStartTask = nil
        bridgeStopTask?.cancel()
        bridgeStopTask = nil
        liveTranslateDebounceTask?.cancel()
        liveTranslateDebounceTask = nil
        if !runFinalTranslate {
            liveTranslateStreamTask?.cancel()
            liveTranslateStreamTask = nil
        }
        switch captureSource {
        case .hostBridge:
            let cmd = VoiceIPCCommand(action: .stop, modeRaw: mode.rawValue, sessionID: stoppingHostSessionID)
            bridgeStopTask = Task { _ = await VoiceIPCBridge.sendCommandToHost(cmd) }
        case .webKitDirect:
            _ = webCaptureEngine?.stopCapture()
            stopSpeechRecognizer(finish: runFinalTranslate)
        case .none:
            _ = webCaptureEngine?.stopCapture()
            stopSpeechRecognizer(finish: false)
        }
        captureSource = .none
        currentAudioLevel = 0
        recordButton.isEnabled = !isCancellingHostStart
        updateRecordButtonStyle()
        setNeedsLayout()
    }

    private func rebuildModePills() {
        modeStack.arrangedSubviews.forEach {
            modeStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard let theme else { return }
        for m in VoiceTranslateMode.allCases {
            let active = (m == mode)
            let btn = ActionClosureButton(type: .system)
            btn.setTitle(m.pillTitle, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
            btn.backgroundColor = active ? theme.accentFill : theme.keyFill
            btn.setTitleColor(active ? theme.accentText : theme.keyText, for: .normal)
            btn.layer.cornerRadius = 13
            btn.layer.cornerCurve = .continuous
            btn.layer.borderWidth = active ? 0 : 0.5
            btn.layer.borderColor = theme.keyBorder.cgColor
            btn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
            btn.actionHandler = { [weak self] in
                self?.selectMode(m)
            }
            modeStack.addArrangedSubview(btn)
        }
        setNeedsLayout()
    }

    private func selectMode(_ newMode: VoiceTranslateMode) {
        guard mode != newMode else { return }
        // 切模式即放弃旧会话（含已停止但仍可能回写的最终翻译流），并递增 generation。
        stopAllRecording(runFinalTranslate: false)
        mode = newMode
        transcriptText = ""
        translatedText = ""
        lastTranslatedSourceSnapshot = ""
        pendingReplaceCount = 0
        statusMessage = "已切至「\(newMode.shortTitle)」· 点左下「🎙️ 开始说话」直接开口"
        rebuildModePills()
        refreshDisplays()
    }

    // MARK: - 主录音按钮（永不卡死在激活页，点击即真正在键盘内开麦！）

    private func handlePrimaryRecordTap() {
        if let pending = pendingAudioFallback {
            pendingAudioFallback = nil
            if isCurrentGeneration(pending.generation) {
                statusMessage = "✨ 正在发送已确认的原始录音并转换…"
                updateRecordButtonStyle()
                refreshDisplays()
                runCloudAudioFallback(
                    pcm16Data: pending.pcm16Data,
                    durationSec: pending.durationSec,
                    generation: pending.generation,
                    confirmUnredactedAudio: true
                )
            } else {
                statusMessage = "ℹ️ 录音会话已变化，请重新录音后再确认"
                updateRecordButtonStyle()
                refreshDisplays()
            }
            return
        }
        if isRecording || isStartingMic {
            stopCurrentRecording()
            return
        }
        if !hasFullAccess {
            statusMessage = "🔓 正在打开权限设置…"
            refreshDisplays()
            onOpenPermissions? { [weak self] opened in
                guard let self, !opened else { return }
                self.statusMessage = "⚠️ 请前往「设置 → 通用 → 键盘 → 灵犀输入法」打开「允许完全访问」"
                self.refreshDisplays()
            }
            return
        }

        // 若后台主 App 引擎已在线（App Group 已打通），优先复用；否则直接启动键盘内免跳转 WebKit 麦克风！
        if hostEngineWarm {
            startHostBridgeRecording()
        } else {
            startWebKitDirectInKeyboardRecording()
        }
    }

    // MARK: - Tier 1: 键盘内免跳转 WebKit 麦克风 + SFSpeechAudioBuffer + 云端 WAV 双引擎

    private func ensureWebCaptureEngine() -> WebKitAudioCaptureEngine {
        if let existing = webCaptureEngine { return existing }
        let engine = WebKitAudioCaptureEngine(hostView: self)
        engine.onStarted = { [weak self] sessionID in
            DispatchQueue.main.async {
                guard let self,
                      self.isCurrentGeneration(sessionID),
                      self.isStartingMic,
                      self.captureSource == .none else { return }
                self.isStartingMic = false
                self.captureSource = .webKitDirect
                self.recordedDurationStart = CACurrentMediaTime()
                let hasLiveASR = (self.speechRequest != nil)
                if let notice = self.speechPolicyNotice {
                    self.statusMessage = notice
                } else {
                    self.statusMessage = hasLiveASR
                        ? "🎙️ 正在键盘内实时收音「\(self.mode.sourceLanguageLabel)」· 说完点停止"
                        : "🎙️ 正在键盘内录音「\(self.mode.sourceLanguageLabel)」· 说完点停止即自动识别翻译"
                }
                self.updateRecordButtonStyle()
                self.refreshDisplays()
            }
        }
        engine.onPCMChunk = { [weak self] sessionID, pcmData, rms in
            guard let self, self.isCurrentGeneration(sessionID) else { return }
            self.handleWebKitPCMChunk(pcmData, rms: rms, sessionID: sessionID)
        }
        engine.onError = { [weak self] sessionID, code, readable in
            DispatchQueue.main.async {
                guard let self,
                      self.isCurrentGeneration(sessionID),
                      self.isStartingMic || self.captureSource == .webKitDirect else { return }
                self.isStartingMic = false
                self.captureSource = .none
                self.currentAudioLevel = 0
                self.stopSpeechRecognizer(finish: false)
                self.liveTranslateDebounceTask?.cancel()
                self.liveTranslateStreamTask?.cancel()
                // 会话失败：递增 generation，杜绝该会话迟到的翻译/回调再写入状态。
                _ = self.beginNewCaptureGeneration()
                self.statusMessage = "⚠️ \(readable)"
                self.resultTextView.text = "⚠️ 键盘内麦克风未启动（\(code)）：\(readable)\n\n请任选一种立即可用方式：\n1. 点下方「全屏同传」立即在灵犀主界面开麦授权并实时互译（说完自动复制回微信）；\n2. 或点手机右下角苹果系统麦克风 🎙️ 说完话，再点「✨ 译框内听写」免跳转原地秒译！"
                self.resultTextView.textColor = self.theme?.keyText ?? .label
                self.updateRecordButtonStyle()
                self.setNeedsLayout()
            }
        }
        self.webCaptureEngine = engine
        return engine
    }

    private func startWebKitDirectInKeyboardRecording() {
        stopAllRecording(runFinalTranslate: false)
        pendingAudioFallback = nil
        speechPolicyNotice = nil
        let sessionID = beginNewCaptureGeneration()
        isStartingMic = true
        isCancellingHostStart = false
        recordButton.isEnabled = true
        transcriptText = ""
        translatedText = ""
        lastTranslatedSourceSnapshot = ""
        pendingReplaceCount = 0
        currentAudioLevel = 0
        statusMessage = "🎙️ 正在打开键盘内麦克风…"
        updateRecordButtonStyle()
        refreshDisplays()

        // 同时尝试挂载 Apple SFSpeechAudioBufferRecognitionRequest（纯内存推 PCM，不碰 AVAudioEngine 零 561017449！）
        startLiveSpeechRecognizerIfAuthorized(for: sessionID)

        // 启动 WKWebView getUserMedia 16kHz 麦克风采集（携带本次会话 generation）
        ensureWebCaptureEngine().startCapture(sessionID: sessionID)

        // 5 秒启动看门狗：绑定本次会话 ID，避免旧录音的定时器误杀新一轮录音！
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            guard let self, self.isStartingMic, self.isCurrentGeneration(sessionID) else { return }
            self.isStartingMic = false
            _ = self.webCaptureEngine?.stopCapture()
            self.stopSpeechRecognizer(finish: false)
            self.statusMessage = "⚠️ 键盘内麦克风响应超时 · 请点「全屏同传」先授予麦克风权限，或用右下角系统麦+「✨ 译框内听写」"
            self.updateRecordButtonStyle()
            self.refreshDisplays()
        }
    }

    private func startLiveSpeechRecognizerIfAuthorized(for generation: Int) {
        stopSpeechRecognizer(finish: false)
        guard isCurrentGeneration(generation) else { return }
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            attachSpeechRecognitionSession(for: generation)
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { [weak self] newStatus in
                DispatchQueue.main.async {
                    guard let self,
                          newStatus == .authorized,
                          self.isCurrentGeneration(generation),
                          self.isStartingMic || self.captureSource == .webKitDirect else { return }
                    self.attachSpeechRecognitionSession(for: generation)
                }
            }
        default:
            break
        }
    }

    private func attachSpeechRecognitionSession(for generation: Int) {
        guard isCurrentGeneration(generation), isStartingMic || captureSource == .webKitDirect else { return }
        stopSpeechRecognizer(finish: false)
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: mode.sourceLocaleID)),
              recognizer.isAvailable else {
            return
        }
        // 端侧隐私策略：支持离线模型时强制 on-device；隐私护盾开启且无离线模型时 fail closed，
        // 不创建 SFSpeech 请求（音频不会发给 Apple 在线识别），WebKit 录音与云端兜底保持不变。
        let decision = SpeechRecognitionPrivacyPolicy.decision(
            supportsOnDeviceRecognition: recognizer.supportsOnDeviceRecognition,
            privacyShieldEnabled: AIConfig.load().privacyShieldEnabled
        )
        guard case .allowed(let requiresOnDeviceRecognition) = decision else {
            if case .blocked(let reason) = decision {
                let notice = "🛡️ \(reason)"
                speechPolicyNotice = notice
                statusMessage = notice
                refreshDisplays()
            }
            return
        }
        speechPolicyNotice = requiresOnDeviceRecognition
            ? nil
            : "ℹ️ \(SpeechRecognitionPrivacyPolicy.onlineFallbackDisclosure)"
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if #available(iOS 16.0, *) {
            req.addsPunctuation = true
        }
        req.requiresOnDeviceRecognition = requiresOnDeviceRecognition
        let token = speechRecognitionToken
        self.speechRequest = req
        self.speechTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.speechRecognitionToken == token,
                      self.isCurrentGeneration(generation) else { return }
                if let result {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        self.transcriptText = text
                        self.scheduleLiveTranslate(for: text, generation: generation)
                        self.refreshDisplays()
                    }
                    if result.isFinal {
                        // final 回调结束本次识别：立即失效 token，避免随后迟到的 error/result 重复写入或触发翻译。
                        self.speechRecognitionToken = VoiceCaptureGeneration.next(self.speechRecognitionToken)
                        self.speechRequest = nil
                        self.speechTask = nil
                    }
                } else if error != nil {
                    // 端侧流式识别如被扩展沙盒中断，不中断 WKWebView 录音，停止时自动走云端 WAV 识别翻译！
                    self.speechRecognitionToken = VoiceCaptureGeneration.next(self.speechRecognitionToken)
                    self.speechRequest = nil
                    self.speechTask = nil
                }
            }
        }
    }

    private func stopSpeechRecognizer(finish: Bool) {
        // 先递增 token 再 finish/cancel：finish()/cancel() 之后异步送达的 final result / error 全部失效，
        // 不会覆盖 transcriptText 或触发重复的云端兜底 / 翻译。
        speechRecognitionToken = VoiceCaptureGeneration.next(speechRecognitionToken)
        speechRequest?.endAudio()
        if finish {
            speechTask?.finish()
        } else {
            speechTask?.cancel()
        }
        speechRequest = nil
        speechTask = nil
    }

    private func handleWebKitPCMChunk(_ pcm16Data: Data, rms: Float, sessionID: Int) {
        guard isCurrentGeneration(sessionID), isStartingMic || captureSource == .webKitDirect else { return }
        // 1. 实时把 16kHz PCM16 转为 Float32 AVAudioPCMBuffer 灌入 SFSpeechAudioBufferRecognitionRequest
        if let req = speechRequest, let fmt = pcmFormat16k {
            let samples = AudioWAVEncoder.pcm16ToFloat32Samples(pcm16Data)
            if !samples.isEmpty,
               let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)),
               let ch = buf.floatChannelData?[0] {
                buf.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress {
                        ch.initialize(from: base, count: samples.count)
                    }
                }
                req.append(buf)
            }
        }
        // 2. 更新实时音频波形条（直接更新 levelBarFill 宽度，避免 12fps 全树 layoutSubviews / systemLayoutSizeFitting）
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrentGeneration(sessionID), self.captureSource == .webKitDirect else { return }
            self.currentAudioLevel = CGFloat(min(1.0, max(0.05, rms)))
            let trackW = self.levelBarTrack.bounds.width
            let trackH = self.levelBarTrack.bounds.height
            if trackW > 1 && trackH > 0 {
                let fillW = self.isRecording ? max(8, trackW * min(1, max(0.06, self.currentAudioLevel))) : 0
                self.levelBarFill.frame = CGRect(x: 0, y: 0, width: fillW, height: trackH)
            }
        }
    }

    private func stopCurrentRecording() {
        if isStartingMic {
            stopAllRecording(runFinalTranslate: false)
            statusMessage = "已取消启动录音"
            refreshDisplays()
            return
        }
        let generation = captureGeneration
        switch captureSource {
        case .hostBridge:
            let sessionID = hostBridgeSessionID
            captureSource = .none
            currentAudioLevel = 0
            statusMessage = "✨ 正在完成最终转写与翻译…"
            updateRecordButtonStyle()
            refreshDisplays()
            let cmd = VoiceIPCCommand(action: .stop, modeRaw: mode.rawValue, sessionID: sessionID)
            bridgeStopTask?.cancel()
            bridgeStopTask = Task { [weak self] in
                guard let st = await VoiceIPCBridge.sendCommandToHost(cmd), !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    self.applyHostState(st, generation: generation, expectedSessionID: sessionID)
                }
            }
            // 2.8s 兜底：按 generation + session 作用域，只清理本会话的轮询；
            // 若期间已开始新会话（含 isStartingMic 的宿主启动中），绝不误关新会话的 bridgePollTimer。
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                guard let self,
                      self.isCurrentGeneration(generation),
                      self.hostBridgeSessionID == sessionID,
                      !self.isRecording,
                      !self.isStartingMic else { return }
                self.stopBridgePolling()
            }

        case .webKitDirect:
            let pcmData = webCaptureEngine?.stopCapture() ?? Data()
            stopSpeechRecognizer(finish: true)
            speechPolicyNotice = nil
            liveTranslateDebounceTask?.cancel()
            liveTranslateDebounceTask = nil
            captureSource = .none
            currentAudioLevel = 0
            updateRecordButtonStyle()

            let sec = Double(pcmData.count) / 32_000.0
            let existingTranscript = transcriptText.trimmingCharacters(in: .whitespacesAndNewlines)

            if !existingTranscript.isEmpty {
                statusMessage = "✨ 正在完成最终双语校译…"
                refreshDisplays()
                runLiveTranslateNow(for: existingTranscript, generation: generation)
            } else if pcmData.count >= 4_800 {
                // 已经成功录到真实音频（>= 0.15s），但端侧 SFSpeech 尚未返回文字 → 自动打包 WAV 发给多模态/Whisper AI 直译！
                runCloudAudioFallback(pcm16Data: pcmData, durationSec: sec, generation: generation)
            } else {
                statusMessage = "ℹ️ 录音时间过短或未采集到声音，请按住说话清晰发音后点停止"
                refreshDisplays()
            }

        case .none:
            break
        }
    }

    private func runCloudAudioFallback(pcm16Data: Data, durationSec: Double, generation: Int, confirmUnredactedAudio: Bool = false) {
        guard isCurrentGeneration(generation) else { return }
        let cfg = AIConfig.load()
        guard cfg.isConfigured else {
            statusMessage = "⚠️ 已录到 \(String(format: "%.1f", durationSec))s 语音，请先授权「语音识别」或同步 AI 密钥"
            resultTextView.text = "✓ 键盘内已成功录到 \(String(format: "%.1f", durationSec)) 秒语音！\n但尚未授权苹果「语音识别」权限，且未配置 AI 密钥。\n• 点下方「全屏同传」授权一次即可支持本机离线实时转写；\n• 或在灵犀「助手」页配置 Gemini / OpenAI 密钥直接云端语音转换。"
            resultTextView.textColor = theme?.keyText ?? .label
            refreshDisplays()
            return
        }
        if cfg.privacyShieldEnabled && !confirmUnredactedAudio {
            // 隐私护盾开启：原始音频无法脱敏，未获得用户逐次明确确认前绝不外发。
            pendingAudioFallback = PendingAudioFallback(
                pcm16Data: pcm16Data,
                durationSec: durationSec,
                generation: generation,
                providerLabel: cfg.outboundProviderLabel
            )
            statusMessage = "🛡️ 隐私护盾已开启：原始录音需确认后才会发送给 \(cfg.activeServiceName)"
            updateRecordButtonStyle()
            refreshDisplays()
            return
        }
        pendingAudioFallback = nil

        let wav = AudioWAVEncoder.encodePCM16MonoToWAV(pcm16Data: pcm16Data, sampleRate: 16_000)
        let modeSnap = mode
        statusMessage = "✨ 已录到 \(String(format: "%.1f", durationSec))s 语音，正在智能识别并转换…"
        refreshDisplays()

        liveTranslateStreamTask?.cancel()
        let client = self.aiClient
        liveTranslateStreamTask = Task { [weak self] in
            do {
                let res = try await client.transcribeAndTranslateAudio(
                    wavData: wav,
                    mode: modeSnap,
                    config: cfg,
                    confirmUnredactedAudio: confirmUnredactedAudio
                )
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.isCurrentGeneration(generation) else { return }
                    self.transcriptText = res.transcript
                    self.translatedText = AITextSanitizer.clean(res.translated, streaming: false)
                    self.lastTranslatedSourceSnapshot = res.transcript
                    self.statusMessage = "✓ 识别转换完成 · 点右下「插入上屏」直接发送"
                    self.refreshDisplays()
                }
            } catch is CancellationError {
            } catch {
                let errText = AIErrorPresenter.format(error, serviceName: cfg.activeServiceName)
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.isCurrentGeneration(generation) else { return }
                    self.statusMessage = "⚠️ 已录到 \(String(format: "%.1f", durationSec))s 语音，但云端语音接口报错"
                    self.resultTextView.text = "✓ 键盘内已成功录到 \(String(format: "%.1f", durationSec)) 秒声音！\n原因：当前模型（\(cfg.activeModelName)）不支持直接上传 WAV 音频（\(errText)），且尚未开启苹果本机「语音识别」权限。\n\n立即可用解法：\n1. 点下方「全屏同传」授予一次苹果「语音识别」权限（之后回键盘内即可实时免费出字 + 用任意模型翻译！）；\n2. 或切换 Gemini 视觉/音频模型直接云端秒识别。"
                    self.resultTextView.textColor = self.theme?.keyText ?? .label
                    self.setNeedsLayout()
                }
            }
        }
    }

    // MARK: - 边说边实时流式双语翻译

    private func scheduleLiveTranslate(for text: String, generation: Int) {
        liveTranslateDebounceTask?.cancel()
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, isCurrentGeneration(generation) else { return }
        liveTranslateDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 380_000_000)
            guard !Task.isCancelled, let self else { return }
            await MainActor.run {
                guard self.isCurrentGeneration(generation) else { return }
                self.runLiveTranslateNow(for: clean, generation: generation)
            }
        }
    }

    private func runLiveTranslateNow(for source: String, generation: Int) {
        guard isCurrentGeneration(generation) else { return }
        let clean = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if clean == lastTranslatedSourceSnapshot && !translatedText.isEmpty { return }
        let cfg = AIConfig.load()
        guard cfg.isConfigured else {
            if !mode.isTranslationMode {
                translatedText = AITextSanitizer.clean(clean, streaming: false)
                statusMessage = "✓ 语音转文字完成 · 点右下「插入上屏」"
            } else {
                statusMessage = "✓ 语音原文已识别（配置 AI Key 后自动双语互译）"
            }
            refreshDisplays()
            return
        }

        liveTranslateStreamTask?.cancel()
        let modeSnap = mode
        let client = self.aiClient
        liveTranslateStreamTask = Task { [weak self] in
            var acc = ""
            var lastFlush = CACurrentMediaTime()
            do {
                for try await chunk in client.streamText(
                    prompt: clean,
                    systemInstruction: modeSnap.systemPrompt,
                    config: cfg,
                    featureTag: "in_keyboard_voice_live_translate",
                    preferFast: true
                ) {
                    if Task.isCancelled { return }
                    acc += chunk
                    let now = CACurrentMediaTime()
                    if now - lastFlush >= 0.045 {
                        lastFlush = now
                        let cleaned = AITextSanitizer.clean(acc, streaming: true)
                        await MainActor.run { [weak self] in
                            guard let self, !Task.isCancelled, self.isCurrentGeneration(generation) else { return }
                            self.translatedText = cleaned
                            self.refreshDisplays()
                        }
                    }
                }
                if Task.isCancelled { return }
                let finalClean = AITextSanitizer.clean(acc, streaming: false)
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.isCurrentGeneration(generation) else { return }
                    self.translatedText = finalClean
                    self.lastTranslatedSourceSnapshot = clean
                    if !self.isRecording {
                        self.statusMessage = "✓ 语音转换完成 · 点右下「插入上屏」直接发送"
                    }
                    self.refreshDisplays()
                }
            } catch is CancellationError {
            } catch {
                let errText = AIErrorPresenter.format(error, serviceName: cfg.activeServiceName)
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.isCurrentGeneration(generation) else { return }
                    self.statusMessage = "⚠️ 翻译失败：\(errText)"
                    self.refreshDisplays()
                }
            }
        }
    }

    // MARK: - Tier 2: 后台语音引擎复用（当 App Group 后台已在线时）

    private func probeHostVoiceEngine() {
        guard !isProbing else { return }
        isProbing = true
        probeTask?.cancel()
        let probeGeneration = captureGeneration
        probeTask = Task { [weak self] in
            let res = await VoiceIPCBridge.probeHostEngine()
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.isProbing = false
                // 探测期间若已开始/取消/切换会话（generation 变化），丢弃迟到的探测结果。
                guard self.captureGeneration == probeGeneration else { return }
                self.hostEngineWarm = res.isWarm
                if let st = res.state, st.isRecording, !self.isRecording, !self.isStartingMic {
                    // 采纳宿主已在进行中的会话：为其分配新的面板 generation 并绑定其 sessionID。
                    let generation = self.beginNewCaptureGeneration()
                    self.hostBridgeSessionID = st.sessionID
                    self.captureSource = .hostBridge
                    self.applyHostState(st, generation: generation, expectedSessionID: st.sessionID)
                    self.startBridgePollTimer(generation: generation, expectedSessionID: st.sessionID)
                }
            }
        }
    }

    private func startHostBridgeRecording() {
        pendingAudioFallback = nil
        stopBridgePolling()
        liveTranslateDebounceTask?.cancel()
        liveTranslateDebounceTask = nil
        liveTranslateStreamTask?.cancel()
        liveTranslateStreamTask = nil
        let generation = beginNewCaptureGeneration()
        let sessionID = generation
        hostBridgeSessionID = sessionID
        isStartingMic = true
        isCancellingHostStart = false
        recordButton.isEnabled = true
        statusMessage = "🎙️ 正在启动后台语音引擎…"
        transcriptText = ""
        translatedText = ""
        lastTranslatedSourceSnapshot = ""
        pendingReplaceCount = 0
        updateRecordButtonStyle()
        refreshDisplays()

        let modeRaw = mode.rawValue
        hostStartTask?.cancel()
        hostStartTask = Task { [weak self] in
            let cmd = VoiceIPCCommand(action: .start, modeRaw: modeRaw, sessionID: sessionID)
            let updated = await VoiceIPCBridge.sendCommandToHost(cmd)
            guard !Task.isCancelled else {
                let stop = VoiceIPCCommand(action: .stop, modeRaw: modeRaw, sessionID: sessionID)
                // 用独立非取消 Task 发送 stop：当前 Task 已取消，回环通道的取消守卫会跳过 HTTP 发送。
                let stopTask = Task { await VoiceIPCBridge.sendCommandToHost(stop) }
                _ = await stopTask.value
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    // 若期间已开启新的宿主会话（hostBridgeSessionID 指向别的 session），
                    // 不得清掉新会话的取消/启动状态。
                    if self.hostBridgeSessionID == 0 || self.hostBridgeSessionID == sessionID {
                        self.isCancellingHostStart = false
                        self.recordButton.isEnabled = true
                        self.updateRecordButtonStyle()
                    }
                }
                return
            }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.isCurrentGeneration(generation) else { return }
                self.hostStartTask = nil
                self.isStartingMic = false
                self.recordButton.isEnabled = true
                if let updated, updated.engineWarm, updated.isRecording {
                    self.hostEngineWarm = true
                    self.captureSource = .hostBridge
                    // 新会话只接受本会话（或未绑定 session 的旧版宿主）的 transcript/translation；
                    // 明确属于其它会话的旧状态绝不写入，避免上一会话文本串入。
                    let stateMatchesSession = VoiceIPCBridge.accepts(updated, expectedSessionID: sessionID)
                    self.transcriptText = stateMatchesSession ? updated.transcript : ""
                    let cleanedTrans = AITextSanitizer.clean(updated.translatedText, streaming: updated.isTranslating)
                    self.translatedText = stateMatchesSession ? cleanedTrans : ""
                    self.statusMessage = "🎙️ 正在听「\(self.mode.sourceLanguageLabel)」· 说完点停止"
                    self.startBridgePollTimer(generation: generation, expectedSessionID: sessionID)
                    self.updateRecordButtonStyle()
                    self.refreshDisplays()
                } else {
                    // 后台引擎已休眠 → 无缝自动切换键盘内 WebKit 直接录音，绝不报错中断用户！
                    self.hostEngineWarm = false
                    self.hostBridgeSessionID = 0
                    self.startWebKitDirectInKeyboardRecording()
                }
            }
        }
    }

    private func startBridgePollTimer(generation: Int, expectedSessionID: Int) {
        bridgePollTimer?.invalidate()
        bridgePollTask?.cancel()
        bridgePollTask = nil
        isPollingBridge = false
        let timer = Timer(timeInterval: 0.20, repeats: true) { [weak self] t in
            guard let self, self.isCurrentGeneration(generation) else {
                t.invalidate()
                return
            }
            guard !self.isPollingBridge else { return }
            self.isPollingBridge = true
            self.bridgePollTask?.cancel()
            self.bridgePollTask = Task { [weak self] in
                // 读取并校验宿主状态属于当前会话 generation；旧会话状态返回 nil 被丢弃。
                let st = await VoiceIPCBridge.readStateFromHost(expectedSessionID: expectedSessionID)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    self.isPollingBridge = false
                    guard self.isCurrentGeneration(generation),
                          self.hostBridgeSessionID == expectedSessionID else { return }
                    if let st {
                        self.applyHostState(st, generation: generation, expectedSessionID: expectedSessionID)
                    }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        bridgePollTimer = timer
    }

    private func stopBridgePolling() {
        bridgePollTimer?.invalidate()
        bridgePollTimer = nil
        bridgePollTask?.cancel()
        bridgePollTask = nil
        isPollingBridge = false
    }

    private func syncFromSharedStateIfAvailable() {
        guard !isHidden,
              captureSource == .hostBridge,
              isCurrentGeneration(captureGeneration),
              let st = VoiceIPCBridge.readStateFromShared() else { return }
        applyHostState(st, generation: captureGeneration, expectedSessionID: hostBridgeSessionID)
    }

    private func applyHostState(_ st: VoiceIPCState, generation: Int, expectedSessionID: Int) {
        guard isCurrentGeneration(generation) else { return }
        guard VoiceIPCBridge.accepts(st, expectedSessionID: expectedSessionID) else { return }
        hostEngineWarm = st.isHeartbeatFresh
        let wasHostRecording = captureSource == .hostBridge
        if !st.isRecording && wasHostRecording {
            captureSource = .none
        }
        if !st.transcript.isEmpty || st.isRecording {
            transcriptText = st.transcript
        }
        let cleanedTrans = AITextSanitizer.clean(st.translatedText, streaming: st.isTranslating)
        if !cleanedTrans.isEmpty || st.isRecording {
            translatedText = cleanedTrans
        }
        currentAudioLevel = CGFloat(st.audioLevel)
        if let err = st.errorText, !err.isEmpty {
            statusMessage = "⚠️ \(err)"
        } else if !st.statusText.isEmpty {
            statusMessage = st.statusText
        }
        if !st.isRecording && !st.isTranslating {
            // 宿主已自行结束收音（无键盘 stop 或已收尾完成）：停止轮询，避免 200ms 轮询空转/读取上一会话残留。
            stopBridgePolling()
            if wasHostRecording || hostBridgeSessionID == expectedSessionID {
                hostBridgeSessionID = 0
            }
        }
        updateRecordButtonStyle()
        refreshDisplays()
    }

    // MARK: - 辅助工具按钮：✨ 译框内听写 & 全屏同传

    private func handleDictationConvertTap() {
        if !hasFullAccess {
            handlePrimaryRecordTap()
            return
        }
        // 听写是一次新的独立会话：先放弃任何进行中的采集/最终翻译并递增 generation。
        stopAllRecording(runFinalTranslate: false)
        let generation = beginNewCaptureGeneration()
        liveTranslateStreamTask?.cancel()
        let ctx = effectivePrivacyContext()
        if ctx.isSecureField {
            statusMessage = "🔒 密码框内已禁用语音听写外发翻译"
            refreshDisplays()
            return
        }
        let hostText = (onFetchHostInputContext?() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pbText: String
        if PrivacyGate.enforce(.readClipboard, in: ctx) {
            pbText = ConcealedPasteboard.readNonSensitiveString(hasFullAccess: ctx.isFullAccess) ?? ""
        } else {
            pbText = ""
        }

        let source: String
        let replaceLen: Int
        if !hostText.isEmpty {
            let lastPara = hostText.components(separatedBy: .newlines).last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? hostText
            source = String(lastPara.suffix(180))
            replaceLen = source.count
        } else if !pbText.isEmpty {
            source = String(pbText.prefix(240))
            replaceLen = 0
        } else {
            statusMessage = "ℹ️ 可点右下角苹果系统麦 🎙️ 说出中文/英文，再点「✨ 译框内听写」原地秒译！"
            refreshDisplays()
            return
        }

        let cfg = AIConfig.load()
        guard cfg.isConfigured else {
            transcriptText = source
            translatedText = ""
            pendingReplaceCount = 0
            statusMessage = "⚠️ 尚未配置/同步 AI 密钥，请先在灵犀「助手」页填写或同步口令"
            refreshDisplays()
            return
        }

        transcriptText = source
        translatedText = ""
        pendingReplaceCount = replaceLen
        lastTranslatedSourceSnapshot = ""
        statusMessage = "✨ 正在将刚说的话转为「\(mode.targetLanguageLabel)」…"
        refreshDisplays()
        runLiveTranslateNow(for: source, generation: generation)
    }

    private func triggerFullWorkbenchWithFeedback() {
        stopAllRecording(runFinalTranslate: false)
        statusMessage = "🎙️ 正在打开「\(mode.shortTitle)」全屏实时同传…"
        refreshDisplays()
        onOpenFullVoiceWorkbench?(mode) { [weak self] opened in
            guard let self, !opened else { return }
            self.statusMessage = "⚠️ 宿主限制了自动跳转，请直接在键盘内点「🎙️ 开始说话」或切回「灵犀」App"
            self.refreshDisplays()
        }
    }

    // MARK: - UI 刷新与底部按钮动作

    private var preferredOutputText: String {
        let t = AITextSanitizer.clean(translatedText, streaming: false)
        if !t.isEmpty { return t }
        return AITextSanitizer.clean(transcriptText, streaming: false)
    }

    private var lastAnnouncedStatus = ""

    private func updateAccessibilityValues() {
        let recTitle = recordButton.title(for: .normal) ?? "开始说话"
        recordButton.accessibilityLabel = recTitle
        recordButton.accessibilityValue = isRecording ? "正在录音" : (pendingAudioFallback != nil ? "等待确认发送原声" : "未在录音")
        clearButton.accessibilityValue = transcriptText.isEmpty ? "无内容" : "\(transcriptText.count) 字"
        copyButton.accessibilityValue = copyButton.isEnabled ? "可复制" : "暂无可复制结果"
        insertButton.accessibilityValue = insertButton.isEnabled ? "可插入" : "暂无可插入结果"
        resultTextView.accessibilityValue = preferredOutputText.isEmpty ? "空" : "已有结果"
        statusPillLabel.accessibilityValue = isRecording ? "正在录音" : "空闲"
    }

    private func updateRecordButtonStyle() {
        guard let theme else { return }
        if isRecording {
            recordButton.setTitle("⏹ 停止说话", for: .normal)
            recordButton.backgroundColor = .systemRed
            recordButton.setTitleColor(.white, for: .normal)
        } else if isCancellingHostStart {
            recordButton.setTitle("⏳ 正在取消开麦…", for: .normal)
            recordButton.backgroundColor = .systemOrange
            recordButton.setTitleColor(.white, for: .normal)
        } else if isStartingMic {
            recordButton.setTitle("⏳ 取消开麦", for: .normal)
            recordButton.backgroundColor = .systemOrange
            recordButton.setTitleColor(.white, for: .normal)
        } else if pendingAudioFallback != nil {
            recordButton.setTitle("📤 确认发送原声", for: .normal)
            recordButton.backgroundColor = .systemOrange
            recordButton.setTitleColor(.white, for: .normal)
        } else if !hasFullAccess {
            recordButton.setTitle("🔓 开启完全访问", for: .normal)
            recordButton.backgroundColor = theme.accentFill
            recordButton.setTitleColor(theme.accentText, for: .normal)
        } else {
            recordButton.setTitle("🎙️ 开始说话", for: .normal)
            recordButton.backgroundColor = theme.accentFill
            recordButton.setTitleColor(theme.accentText, for: .normal)
        }
        levelBarFill.backgroundColor = isRecording ? .systemRed : theme.accentFill
        updateAccessibilityValues()
    }

    private func refreshDisplays() {
        statusPillLabel.text = statusMessage
        let statusChanged = statusMessage != lastAnnouncedStatus
        if statusChanged {
            lastAnnouncedStatus = statusMessage
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: statusMessage)
            }
        }
        updateAccessibilityValues()
        if transcriptText.isEmpty {
            sourceLabel.text = "🎙️ \(mode.sourceLanguageLabel)原文：点左下「🎙️ 开始说话」直接开口…"
            sourceLabel.textColor = theme?.keyHintText ?? .secondaryLabel
        } else {
            sourceLabel.text = "🎙️ \(transcriptText)"
            sourceLabel.textColor = theme?.keyText ?? .label
        }

        let displayRes = preferredOutputText
        if displayRes.isEmpty {
            if let pending = pendingAudioFallback {
                resultTextView.text = "🛡️ 隐私护盾已开启：原始录音无法在本机脱敏，尚未发送。\n点左下「📤 确认发送原声」会把本次 \(String(format: "%.1f", pending.durationSec)) 秒录音发给 \(pending.providerLabel)；或点「全屏同传」改用本机语音识别。"
            } else if let notice = speechPolicyNotice {
                resultTextView.text = isRecording
                    ? "\(notice)\n\n🎙️ 正在键盘内录音（\(mode.shortTitle)）…\n说完点左下「⏹ 停止说话」。"
                    : notice
            } else if isRecording {
                resultTextView.text = "🎙️ 正在聆听你的声音（\(mode.shortTitle)）…\n说完点左下「⏹ 停止说话」，实时译文会自动出现在这里并可一键插入上屏。"
            } else {
                resultTextView.text = "键盘内免跳转实时语音转换（\(mode.shortTitle)）：\n• 直接点左下「🎙️ 开始说话」即可在当前软件键盘内录音并实时转换（无需跳出 App）\n• 也可点手机右下角苹果系统麦克风说完，再点「✨ 译框内听写」原地替换为目标语种。"
            }
            resultTextView.textColor = theme?.keyHintText ?? .secondaryLabel
        } else {
            resultTextView.text = displayRes
            resultTextView.textColor = theme?.keyText ?? .label
        }

        let hasOut = !displayRes.isEmpty
        insertButton.setTitle(pendingReplaceCount > 0 ? "替换上屏" : "插入上屏", for: .normal)
        copyButton.isEnabled = hasOut
        copyButton.alpha = hasOut ? 1.0 : 0.45
        insertButton.isEnabled = hasOut
        insertButton.alpha = hasOut ? 1.0 : 0.45
        setNeedsLayout()
    }

    private func handleOfflineVoiceCleanTap() {
        stopAllRecording(runFinalTranslate: false)
        let localSource = transcriptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let source: String
        if !localSource.isEmpty {
            source = localSource
        } else {
            let host = (onFetchHostInputContext?() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else {
                statusMessage = "请先说话或先用系统听写输入口述内容，再点「⚡ 离线去口水」"
                refreshDisplays()
                return
            }
            source = host
            transcriptText = host
            pendingReplaceCount = host.count
        }
        let report = VoiceTranscriptCleaner.clean(source)
        translatedText = report.cleaned
        statusMessage = "⚡ 离线去口水（0ms）：\(report.summaryBadge)"
        refreshDisplays()
    }

    private func handleClear() {
        stopAllRecording(runFinalTranslate: false)
        pendingAudioFallback = nil
        transcriptText = ""
        translatedText = ""
        lastTranslatedSourceSnapshot = ""
        pendingReplaceCount = 0
        statusMessage = "已清空 · 点左下「🎙️ 开始说话」重新录入"
        if hostEngineWarm {
            let cmd = VoiceIPCCommand(action: .clear, modeRaw: mode.rawValue, sessionID: captureGeneration)
            bridgeStopTask?.cancel()
            bridgeStopTask = Task { _ = await VoiceIPCBridge.sendCommandToHost(cmd) }
        }
        refreshDisplays()
    }

    private func effectivePrivacyContext() -> PrivacyContext {
        if let provider = clipboardPrivacyContextProvider {
            return provider()
        }
        return PrivacyContext(
            isFullAccess: hasFullAccess,
            isIncognito: LingxiSettings.load().incognitoModeEnabled
        )
    }

    private func handleCopy() {
        let out = preferredOutputText
        guard !out.isEmpty else { return }
        let ctx = effectivePrivacyContext()
        guard PrivacyGate.enforce(.writeClipboard, in: ctx) else {
            let title = ctx.isSecureField ? "密码框禁用" : (ctx.isIncognito ? "无痕禁写" : "需权限")
            copyButton.setTitle(title, for: .normal)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.copyButton.setTitle("复制", for: .normal)
            }
            return
        }
        UIPasteboard.general.string = out
        if PrivacyGate.enforce(.recordClipboardHistory, in: ctx) {
            _ = ClipboardStore.record(out, changeCount: UIPasteboard.general.changeCount)
        }
        copyButton.setTitle("✓已复", for: .normal)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copyButton.setTitle("复制", for: .normal)
        }
    }

    private func handleInsert() {
        let out = preferredOutputText
        guard !out.isEmpty else { return }
        stopAllRecording(runFinalTranslate: false)
        if pendingReplaceCount > 0, let replace = onReplaceBeforeCursor {
            let count = pendingReplaceCount
            pendingReplaceCount = 0
            replace(count, out)
        } else {
            onInsertText?(out)
        }
    }
}
