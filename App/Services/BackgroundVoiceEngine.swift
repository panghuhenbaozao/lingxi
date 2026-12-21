import AVFoundation
import Foundation
import Network
import Speech
import UIKit

/// 主 App 后台语音引擎（v5.6.1 真正可后台录音的 讯飞 / 豆包 / Wispr Flow 核心原理版）：
///
/// 关键修复（解决 iOS 16–18+ 后台启动 `AVAudioEngine.start()` 必报 `CannotStartRecording` 的根本原因）：
/// 1. 在前台 `warmUp()` 时就一次性启动 `AVAudioEngine` 并挂好常驻 `inputNode` Tap，切入后台后**永不 stop 引擎**！
/// 2. 未说话期间（`isCapturingSpeech == false`），Tap 内直接丢弃音频帧（近乎 0% CPU）；
/// 3. 键盘发来 `.start` 命令时，无需在后台重新 `setActive` 或 `audioEngine.start()`，只需创建
///    `SFSpeechAudioBufferRecognitionRequest` 并将原子开关置为开启，常驻 Tap 立刻无缝灌入 PCM 音频流！
/// 4. 保活播放器采用极低非零音量（`0.001`）+ 15 分钟无操作自动休眠省电，兼顾稳定性与续航。
@MainActor
final class BackgroundVoiceEngine: ObservableObject {
    static let shared = BackgroundVoiceEngine()

    /// 线程安全的实时音频投递槽：由后台音频渲染线程读取，主线程切换起停，零锁零卡顿。
    private final class CaptureSink {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var active: Bool = false
        private var generation: Int = 0

        func begin(with req: SFSpeechAudioBufferRecognitionRequest, generation: Int) {
            lock.lock()
            request = req
            active = true
            self.generation = generation
            lock.unlock()
        }

        func end() -> SFSpeechAudioBufferRecognitionRequest? {
            lock.lock()
            let prev = request
            request = nil
            active = false
            generation = 0
            lock.unlock()
            return prev
        }

        /// 把音频帧送入当前识别请求，并返回该请求绑定的采集 generation（0 表示当前未采集）。
        func appendIfActive(_ buffer: AVAudioPCMBuffer) -> Int {
            lock.lock()
            let isOn = active
            let req = request
            let gen = generation
            lock.unlock()
            guard isOn, let req else { return 0 }
            req.append(buffer)
            return gen
        }
    }

    @Published private(set) var isWarm: Bool = false
    @Published private(set) var isRecording: Bool = false
    @Published private(set) var liveState: VoiceIPCState = VoiceIPCState()

    private let audioEngine = AVAudioEngine()
    private let captureSink = CaptureSink()
    private let aiClient = AIClient(timeout: 25)
    private var recognitionTask: SFSpeechRecognitionTask?
    /// 当前后台采集会话的 generation（每次 start/stop 递增）；recognitionTask / 翻译回调均绑定此值。
    private var captureGeneration = 0
    /// 翻译流 token：每次开始新翻译或停止会话时递增，迟到的旧翻译 chunk 不得写入新会话状态。
    private var translationToken = 0
    private var translateDebounceTask: Task<Void, Never>?
    private var translateStreamTask: Task<Void, Never>?
    private var heartbeatTimer: Timer?
    private var keepAlivePlayer: AVAudioPlayer?
    private var commandObserver: AppGroupNotifications.Observer?
    private var listener: NWListener?
    private let listenerQueue = DispatchQueue(label: "com.lingxi.voice.loopback", qos: .userInteractive)
    private let stateWriteQueue = DispatchQueue(label: "com.lingxi.voice.stateWrite", qos: .utility)

    private var activeMode: VoiceTranslateMode = .zhToEn
    private var lastTranslatedSnapshot: String = ""
    private var lastHandledRequestID: String = ""
    /// 当前正在收音的宿主会话 sessionID（0 = 未收音或旧版未绑定会话的调用方）。
    /// 键盘扩展进程重启后 generation 可能从 1 重新开始，因此这里只做等值匹配（旧会话的 stop 不能停新会话），
    /// 不做跨进程的大小比较；新 `.start` 始终以最新命令为准。
    private var activeHostSessionID = 0
    /// 最近一次已停止/已取消的宿主会话（sessionID + 命令创建时间）：若该会话的 start 因乱序晚到，
    /// 时间戳不晚于 stop 的 start 一律只回执不录音，避免已取消会话在后台“复活”持续收音。
    private var lastStoppedHostSession: (sessionID: Int, timestamp: TimeInterval)?
    private var lastStateBroadcastTime: CFTimeInterval = 0
    private var lastActivityTime: Date = Date()
    private var tapInstalled = false
    /// 闲置超过 15 分钟自动释放后台音频会话省电
    private static let idleShutdownSeconds: TimeInterval = 15 * 60

    private init() {
        commandObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.voiceCommand) { [weak self] in
            Task { @MainActor in
                self?.handleSharedCommand()
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                self?.handleAudioInterruption(note)
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                self?.handleAudioRouteOrConfigChange(note)
            }
        }
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                self?.handleAudioRouteOrConfigChange(note)
            }
        }
    }

    /// 预热后台语音引擎（必须在主 App 前台执行一次）：申请权限 + 启动常驻 `AVAudioEngine` + 启动双通道 IPC。
    func warmUp() async -> (ok: Bool, message: String) {
        let speechStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            return (false, "请先在系统设置中授予「语音识别」权限，才能使用键盘内语音转换。")
        }

        let micOK = await withCheckedContinuation { cont in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
        guard micOK else {
            return (false, "请先在系统设置中授予「麦克风」权限，才能采集语音。")
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth]
            )
            try session.setActive(true)

            do {
                try ensureAudioEngineRunning()
            } catch {
                // 冷启动通过 lingxi://voice-warmup 切前台时，给系统音频路由 250ms 完成激活后自动重试一次
                try? await Task.sleep(nanoseconds: 250_000_000)
                try session.setActive(true)
                try ensureAudioEngineRunning()
            }
            startSilentKeepAliveIfNeeded()
            startLoopbackServerIfNeeded()

            isWarm = true
            lastActivityTime = Date()
            startHeartbeatTimer()
            liveState.engineWarm = true
            liveState.isRecording = false
            liveState.errorText = nil
            liveState.statusText = "✓ 后台语音引擎已就绪 · 切回微信/抖音即可在键盘内直接说话"
            broadcastState(force: true)
            return (true, "✓ 语音输入已就绪。点左上角返回原来的 App，在键盘里点「开始说话」即可，不用再跳回来。")
        } catch {
            return (false, "激活语音引擎失败：\(error.localizedDescription)")
        }
    }

    func shutdown() {
        stopCapture(runFinalTranslate: false)
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        keepAlivePlayer?.stop()
        keepAlivePlayer = nil
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        listener?.cancel()
        listener = nil
        isWarm = false
        liveState.engineWarm = false
        liveState.isRecording = false
        broadcastState(force: true)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 当主 App 前台打开全屏「实时语音同传」工作台时，先礼让释放音频引擎避免两个 AVAudioEngine 互相抢麦。
    func pauseForForegroundVoice() -> Bool {
        let wasWarm = isWarm
        if wasWarm {
            shutdown()
        }
        return wasWarm
    }

    func resumeAfterForegroundVoiceIfNeeded(wasWarm: Bool) {
        guard wasWarm else { return }
        Task {
            _ = await warmUp()
        }
    }

    /// 核心：在前台启动常驻 `AVAudioEngine` 与 `inputNode` Tap，确保切入后台后随时可无报错收音。
    private func ensureAudioEngineRunning() throws {
        if audioEngine.isRunning && tapInstalled {
            return
        }
        let inputNode = audioEngine.inputNode
        if tapInstalled {
            inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        let format = inputNode.inputFormat(forBus: 0)
        guard format.channelCount > 0 && format.sampleRate > 0 else {
            throw NSError(domain: "LingxiVoice", code: -10, userInfo: [NSLocalizedDescriptionKey: "未检测到可用麦克风输入通道"])
        }
        let sink = self.captureSink
        // 传入 format: nil 自动跟随硬件采样率（蓝牙/听筒切换永不崩溃）
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            let frameGeneration = sink.appendIfActive(buffer)
            guard frameGeneration > 0 else { return }
            let lvl = Self.computeLevel(buffer)
            Task { @MainActor [weak self] in
                guard let self,
                      self.isRecording,
                      VoiceCaptureGeneration.isCurrent(frameGeneration, current: self.captureGeneration) else { return }
                self.liveState.audioLevel = lvl
                self.broadcastState(force: false)
            }
        }
        tapInstalled = true
        audioEngine.prepare()
        try audioEngine.start()
    }

    private func handleAudioInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
        if type == .began {
            stopCapture(runFinalTranslate: false)
        } else if type == .ended, isWarm {
            try? AVAudioSession.sharedInstance().setActive(true)
            try? ensureAudioEngineRunning()
            keepAlivePlayer?.play()
        }
    }

    private func handleAudioRouteOrConfigChange(_ note: Notification) {
        guard isWarm else { return }
        if note.name == AVAudioSession.routeChangeNotification,
           let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
           let reason = AVAudioSession.RouteChangeReason(rawValue: raw) {
            switch reason {
            case .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange, .override, .routeConfigurationChange:
                break
            default:
                return
            }
        }
        if isRecording {
            stopCapture(runFinalTranslate: !liveState.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        try? ensureAudioEngineRunning()
        keepAlivePlayer?.play()
        liveState.engineWarm = isWarm && audioEngine.isRunning
        broadcastState(force: true)
    }

    // MARK: - 极低非零音量保活（volume = 0.001，防止 mediaserverd 将 0.0 静默挂起）

    private func startSilentKeepAliveIfNeeded() {
        if keepAlivePlayer?.isPlaying == true { return }
        let wavData = Self.makeSilentWAVData(durationSeconds: 1.0, sampleRate: 8000)
        if let player = try? AVAudioPlayer(data: wavData) {
            player.numberOfLoops = -1
            player.volume = 0.001
            player.prepareToPlay()
            player.play()
            keepAlivePlayer = player
        }
    }

    private static func makeSilentWAVData(durationSeconds: Double, sampleRate: Int) -> Data {
        let numSamples = Int(Double(sampleRate) * durationSeconds)
        let dataSize = UInt32(numSamples * 2)
        var data = Data()
        data.append("RIFF".data(using: .ascii)!)
        var chunkSize = UInt32(36) + dataSize
        data.append(Data(bytes: &chunkSize, count: 4))
        data.append("WAVEfmt ".data(using: .ascii)!)
        var subchunk1Size: UInt32 = 16
        var audioFormat: UInt16 = 1
        var numChannels: UInt16 = 1
        var sr: UInt32 = UInt32(sampleRate)
        var byteRate: UInt32 = UInt32(sampleRate * 2)
        var blockAlign: UInt16 = 2
        var bitsPerSample: UInt16 = 16
        data.append(Data(bytes: &subchunk1Size, count: 4))
        data.append(Data(bytes: &audioFormat, count: 2))
        data.append(Data(bytes: &numChannels, count: 2))
        data.append(Data(bytes: &sr, count: 4))
        data.append(Data(bytes: &byteRate, count: 4))
        data.append(Data(bytes: &blockAlign, count: 2))
        data.append(Data(bytes: &bitsPerSample, count: 2))
        data.append("data".data(using: .ascii)!)
        var subchunk2Size = dataSize
        data.append(Data(bytes: &subchunk2Size, count: 4))
        // 写入极微弱不可听见的 -90 dBFS 交替抖动底噪（+1 / -1 LSB），
        // 人耳完全 0 感知，但可防止 iOS 17/18 mediaserverd 把全零静音流判定为闲置挂起。
        var samples = Data(capacity: Int(dataSize))
        var posSample = Int16(1).littleEndian
        var negSample = Int16(-1).littleEndian
        for i in 0..<numSamples {
            if i % 2 == 0 {
                withUnsafeBytes(of: &posSample) { samples.append(contentsOf: $0) }
            } else {
                withUnsafeBytes(of: &negSample) { samples.append(contentsOf: $0) }
            }
        }
        data.append(samples)
        return data
    }

    private func startHeartbeatTimer() {
        heartbeatTimer?.invalidate()
        let timer = Timer(timeInterval: 4.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isWarm else { return }
                if !self.isRecording && Date().timeIntervalSince(self.lastActivityTime) > Self.idleShutdownSeconds {
                    self.shutdown()
                    return
                }
                self.liveState.engineWarm = self.audioEngine.isRunning
                self.broadcastState(force: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    // MARK: - 接收键盘命令

    private func handleSharedCommand() {
        guard let cmd = VoiceIPCBridge.readCommandFromShared() else { return }
        handleCommand(cmd)
    }

    private func handleCommand(_ cmd: VoiceIPCCommand) {
        // 请求去重：防止 App Group 与回环双通道短时间内重复执行同一个 .start 导致取消刚建好的识别任务
        if !cmd.requestID.isEmpty && cmd.requestID == lastHandledRequestID {
            liveState.lastCommandID = cmd.requestID
            broadcastState(force: true)
            return
        }
        lastHandledRequestID = cmd.requestID
        lastActivityTime = Date()
        let mode = VoiceTranslateMode(rawValue: cmd.modeRaw) ?? activeMode
        switch cmd.action {
        case .ping:
            liveState.lastCommandID = cmd.requestID
            liveState.engineWarm = isWarm && audioEngine.isRunning
            broadcastState(force: true)
        case .start:
            if VoiceCaptureGeneration.isLateStart(
                sessionID: cmd.sessionID,
                timestamp: cmd.timestamp,
                stoppedSessionID: lastStoppedHostSession?.sessionID,
                stoppedTimestamp: lastStoppedHostSession?.timestamp
            ) {
                // 已取消/已停止会话的 start 乱序晚到：只回执，不启动录音。
                liveState.lastCommandID = cmd.requestID
                broadcastState(force: true)
                return
            }
            startCapture(mode: mode, sessionID: cmd.sessionID, requestID: cmd.requestID)
        case .stop:
            if VoiceCaptureGeneration.isStaleStop(sessionID: cmd.sessionID, activeSessionID: activeHostSessionID) {
                // 旧会话的 stop 迟到：只回执，不能停止新会话正在进行的收音。
                liveState.lastCommandID = cmd.requestID
                broadcastState(force: true)
                return
            }
            if cmd.sessionID > 0 {
                recordStoppedHostSession(sessionID: cmd.sessionID, timestamp: cmd.timestamp)
            }
            stopCapture(runFinalTranslate: true, command: cmd)
        case .clear:
            // 先清空文本与翻译状态，再停采集：stopCapture 内部会广播一次状态，
            // 不能在该中间广播里把上一会话的 transcript / translatedText 再发布出去。
            liveState.transcript = ""
            liveState.translatedText = ""
            liveState.errorText = nil
            liveState.isTranslating = false
            stopCapture(runFinalTranslate: false)
            liveState.statusText = "已清空"
            if cmd.sessionID > 0 {
                liveState.sessionID = cmd.sessionID
            }
            liveState.lastCommandID = cmd.requestID
            broadcastState(force: true)
        }
    }

    /// 记录已停止的宿主会话；同 sessionID 多次停止时保留最大的命令时间戳。
    private func recordStoppedHostSession(sessionID: Int, timestamp: TimeInterval) {
        guard sessionID > 0 else { return }
        if let prev = lastStoppedHostSession, prev.sessionID == sessionID {
            lastStoppedHostSession = (sessionID, max(prev.timestamp, timestamp))
        } else {
            lastStoppedHostSession = (sessionID, timestamp)
        }
    }

    /// 键盘发来 `.start`：绝不在后台重启 `AVAudioEngine`，直接向已在运行的常驻引擎挂载识别请求！
    private func startCapture(mode: VoiceTranslateMode, sessionID: Int, requestID: String) {
        activeMode = mode
        haltActiveCapture()
        lastTranslatedSnapshot = ""
        activeHostSessionID = sessionID

        // 新会话：在发布 lastCommandID 之前先清空上一会话的 transcript / translatedText / 状态，
        // 确保键盘不会通过回执或轮询读到旧会话残留文本。
        liveState.transcript = ""
        liveState.translatedText = ""
        liveState.errorText = nil
        liveState.isTranslating = false
        liveState.isRecording = false
        liveState.audioLevel = 0
        liveState.modeRaw = mode.rawValue
        liveState.sessionID = sessionID

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: mode.sourceLocaleID)),
              recognizer.isAvailable else {
            liveState.lastCommandID = requestID
            liveState.errorText = "当前设备暂不支持「\(mode.sourceLanguageLabel)」语音识别"
            activeHostSessionID = 0
            broadcastState(force: true)
            return
        }

        // 端侧隐私策略：支持离线模型时强制 on-device；隐私护盾开启且无离线模型时 fail closed，
        // 不启动/不创建 SFSpeech 请求，绝不把音频发送给 Apple 在线识别。
        let speechDecision = SpeechRecognitionPrivacyPolicy.decision(
            supportsOnDeviceRecognition: recognizer.supportsOnDeviceRecognition,
            privacyShieldEnabled: AIConfig.load().privacyShieldEnabled
        )
        let requiresOnDeviceRecognition: Bool
        switch speechDecision {
        case .blocked(let reason):
            isRecording = false
            liveState.isRecording = false
            liveState.isTranslating = false
            liveState.audioLevel = 0
            liveState.errorText = reason
            liveState.statusText = "🛡️ 语音识别已停止（隐私护盾）"
            liveState.lastCommandID = requestID
            activeHostSessionID = 0
            broadcastState(force: true)
            return
        case .allowed(let onDevice):
            requiresOnDeviceRecognition = onDevice
        }

        if !audioEngine.isRunning {
            do {
                try ensureAudioEngineRunning()
            } catch {
                isWarm = false
                liveState.engineWarm = false
                liveState.isRecording = false
                liveState.lastCommandID = requestID
                liveState.errorText = "后台音频引擎已休眠，请点下方重新激活一次"
                activeHostSessionID = 0
                broadcastState(force: true)
                return
            }
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if #available(iOS 16.0, *) {
            req.addsPunctuation = true
        }
        req.requiresOnDeviceRecognition = requiresOnDeviceRecognition
        let generation = VoiceCaptureGeneration.next(captureGeneration)
        captureGeneration = generation
        captureSink.begin(with: req, generation: generation)

        isRecording = true
        liveState.engineWarm = true
        liveState.isRecording = true
        liveState.isTranslating = false
        liveState.errorText = nil
        liveState.statusText = requiresOnDeviceRecognition
            ? "🎙️ 正在听「\(mode.sourceLanguageLabel)」…"
            : "🎙️ 正在听「\(mode.sourceLanguageLabel)」…\n\(SpeechRecognitionPrivacyPolicy.onlineFallbackDisclosure)"
        liveState.lastCommandID = requestID
        broadcastState(force: true)

        recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 会话绑定：旧任务（已被 cancel/finish 或被新会话取代）的迟到回调不能修改 liveState，
                // 也不能再次触发 stopCapture 打断新会话的录音。
                guard VoiceCaptureGeneration.isCurrent(generation, current: self.captureGeneration) else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    self.liveState.transcript = text
                    self.scheduleLiveTranslate(for: text, generation: generation)
                    self.broadcastState(force: true)
                    if result.isFinal {
                        self.stopCapture(runFinalTranslate: true)
                    }
                } else if let error, self.isRecording {
                    let nsErr = error as NSError
                    // 忽略正常取消 (216) 与无语音超时 (1110)
                    if nsErr.code != 216 && nsErr.code != 1110 {
                        self.liveState.errorText = "语音识别中断(\(nsErr.code))：\(error.localizedDescription)"
                    }
                    self.stopCapture(runFinalTranslate: true)
                }
            }
        }
    }

    /// 失效当前采集会话（递增 captureGeneration 与 translationToken）并清理 sink / 识别任务 / 翻译流。
    private func haltActiveCapture() {
        captureGeneration = VoiceCaptureGeneration.next(captureGeneration)
        translationToken = VoiceCaptureGeneration.next(translationToken)
        translateDebounceTask?.cancel()
        translateDebounceTask = nil
        translateStreamTask?.cancel()
        translateStreamTask = nil
        let prevReq = captureSink.end()
        prevReq?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        isRecording = false
        liveState.isRecording = false
        liveState.isTranslating = false
        liveState.audioLevel = 0
        activeHostSessionID = 0
    }

    /// 停止本次收音（保持 `AVAudioEngine` 常驻运行，确保下一次在微信里点说话依然 0ms 可用！）
    private func stopCapture(runFinalTranslate: Bool, command: VoiceIPCCommand? = nil) {
        let finishingTask = recognitionTask
        let prevReq = captureSink.end()
        // 先失效本会话 generation：finish()/cancel() 之后异步送达的 final result / error 回调全部被丢弃。
        captureGeneration = VoiceCaptureGeneration.next(captureGeneration)
        translationToken = VoiceCaptureGeneration.next(translationToken)
        translateDebounceTask?.cancel()
        translateDebounceTask = nil
        translateStreamTask?.cancel()
        translateStreamTask = nil
        prevReq?.endAudio()
        if runFinalTranslate {
            finishingTask?.finish()
        } else {
            finishingTask?.cancel()
        }
        recognitionTask = nil
        isRecording = false
        liveState.isRecording = false
        liveState.audioLevel = 0
        activeHostSessionID = 0
        let snap = liveState.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let willTranslateFinal = runFinalTranslate && !snap.isEmpty
        // 在首次广播前就标记 isTranslating，避免键盘 200ms 轮询看到 isRecording=false 且
        // isTranslating=false 的中间态而过早停止轮询、漏掉最终译文。
        liveState.isTranslating = willTranslateFinal
        if let command {
            liveState.lastCommandID = command.requestID
            if command.sessionID > 0 {
                liveState.sessionID = command.sessionID
            }
        }
        broadcastState(force: true)

        if willTranslateFinal {
            runTranslationNow(for: snap, generation: captureGeneration)
        }
    }

    private func scheduleLiveTranslate(for text: String, generation: Int) {
        translateDebounceTask?.cancel()
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              VoiceCaptureGeneration.isCurrent(generation, current: captureGeneration) else { return }
        translateDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 380_000_000)
            guard !Task.isCancelled, let self,
                  VoiceCaptureGeneration.isCurrent(generation, current: self.captureGeneration) else { return }
            self.runTranslationNow(for: clean, generation: generation)
        }
    }

    private func runTranslationNow(for sourceText: String, generation: Int) {
        guard VoiceCaptureGeneration.isCurrent(generation, current: captureGeneration) else { return }
        let clean = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if clean == lastTranslatedSnapshot && !liveState.translatedText.isEmpty {
            if liveState.isTranslating {
                liveState.isTranslating = false
                broadcastState(force: true)
            }
            return
        }
        let cfg = AIConfig.load()
        guard cfg.isConfigured else {
            liveState.isTranslating = false
            if !activeMode.isTranslationMode {
                liveState.translatedText = AITextSanitizer.clean(clean, streaming: false)
            } else {
                liveState.errorText = "语音原文已识别；填写 AI Key 后可实时自动双语互译"
            }
            broadcastState(force: true)
            return
        }

        translateStreamTask?.cancel()
        translationToken = VoiceCaptureGeneration.next(translationToken)
        let token = translationToken
        liveState.isTranslating = true
        liveState.errorText = nil
        let modeSnap = activeMode
        broadcastState(force: true)

        translateStreamTask = Task { [weak self] in
            guard let self else { return }
            var acc = ""
            do {
                for try await chunk in self.aiClient.streamText(
                    prompt: clean,
                    systemInstruction: modeSnap.systemPrompt,
                    config: cfg,
                    featureTag: "in_keyboard_voice_translate",
                    preferFast: true
                ) {
                    if Task.isCancelled { return }
                    guard self.translationToken == token,
                          VoiceCaptureGeneration.isCurrent(generation, current: self.captureGeneration) else { return }
                    acc += chunk
                    self.liveState.translatedText = AITextSanitizer.clean(acc, streaming: true)
                    self.broadcastState(force: false)
                }
                if Task.isCancelled { return }
                guard self.translationToken == token,
                      VoiceCaptureGeneration.isCurrent(generation, current: self.captureGeneration) else { return }
                self.liveState.translatedText = AITextSanitizer.clean(acc, streaming: false)
                self.liveState.isTranslating = false
                self.lastTranslatedSnapshot = clean
                self.liveState.statusText = "✓ 转换完成 · 点「插入上屏」直接发送"
                self.broadcastState(force: true)
            } catch is CancellationError {
            } catch {
                guard self.translationToken == token,
                      VoiceCaptureGeneration.isCurrent(generation, current: self.captureGeneration) else { return }
                self.liveState.isTranslating = false
                self.liveState.errorText = "翻译失败：\(error.localizedDescription)"
                self.broadcastState(force: true)
            }
        }
    }

    private func broadcastState(force: Bool) {
        let now = CACurrentMediaTime()
        if !force && now - lastStateBroadcastTime < 0.08 {
            return
        }
        lastStateBroadcastTime = now
        liveState.updatedAt = Date().timeIntervalSince1970
        let snapshot = liveState
        stateWriteQueue.async {
            VoiceIPCBridge.writeStateToShared(snapshot)
        }
    }

    private nonisolated static func computeLevel(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        return min(1.0, max(0.0, Double(sqrt(sum / Float(n)) * 10.0)))
    }

    // MARK: - 本机回环微 HTTP 服务 (127.0.0.1:48921)

    private func startLoopbackServerIfNeeded() {
        guard listener == nil else { return }
        let expectedToken = VoiceIPCBridge.ensureLoopbackToken()
        guard let port = NWEndpoint.Port(rawValue: VoiceIPCBridge.loopbackPort) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredInterfaceType = .loopback
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
        guard let newListener = try? NWListener(using: params) else { return }
        newListener.newConnectionHandler = { [weak self] conn in
            self?.handleLoopbackConnection(conn, expectedToken: expectedToken)
        }
        newListener.stateUpdateHandler = { [weak self] st in
            if case .failed = st {
                Task { @MainActor [weak self] in
                    self?.listener?.cancel()
                    self?.listener = nil
                }
            }
        }
        newListener.start(queue: listenerQueue)
        listener = newListener
    }

    private nonisolated static func sendHTTPResponse(
        _ conn: NWConnection,
        status: Int,
        reason: String,
        body: Data,
        timeoutWork: DispatchWorkItem
    ) {
        timeoutWork.cancel()
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private nonisolated func handleLoopbackConnection(_ conn: NWConnection, expectedToken: String?) {
        conn.start(queue: listenerQueue)
        let timeoutWork = DispatchWorkItem {
            conn.cancel()
        }
        listenerQueue.asyncAfter(deadline: .now() + 2.0, execute: timeoutWork)

        func readLoop(accumulated: Data) {
            let remaining = max(1, VoiceIPCBridge.maxLoopbackRequestBytes - accumulated.count + 1)
            conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, isComplete, error in
                guard let self else {
                    timeoutWork.cancel()
                    conn.cancel()
                    return
                }
                if error != nil {
                    timeoutWork.cancel()
                    conn.cancel()
                    return
                }
                var next = accumulated
                if let data {
                    next.append(data)
                }
                switch VoiceIPCBridge.parseLoopbackHTTPRequest(next) {
                case .incomplete:
                    if isComplete || next.isEmpty {
                        Self.sendHTTPResponse(conn, status: 400, reason: "Bad Request", body: Data("{\"error\":\"incomplete_request\"}".utf8), timeoutWork: timeoutWork)
                    } else {
                        readLoop(accumulated: next)
                    }
                case .payloadTooLarge:
                    Self.sendHTTPResponse(conn, status: 413, reason: "Payload Too Large", body: Data("{\"error\":\"payload_too_large\"}".utf8), timeoutWork: timeoutWork)
                case .malformed:
                    Self.sendHTTPResponse(conn, status: 400, reason: "Bad Request", body: Data("{\"error\":\"malformed_request\"}".utf8), timeoutWork: timeoutWork)
                case .complete(let req):
                    if let rejectedStatus = VoiceIPCBridge.validateLoopbackRequest(req, expectedToken: expectedToken) {
                        let reason: String
                        switch rejectedStatus {
                        case 401: reason = "Unauthorized"
                        case 403: reason = "Forbidden"
                        case 405: reason = "Method Not Allowed"
                        default: reason = "Not Found"
                        }
                        Self.sendHTTPResponse(conn, status: rejectedStatus, reason: reason, body: Data("{\"error\":\"rejected\"}".utf8), timeoutWork: timeoutWork)
                        return
                    }

                    var parsedCmd: VoiceIPCCommand?
                    if req.method == "POST" && req.path == "/voice/command" {
                        guard !req.body.isEmpty,
                              let cmd = try? JSONDecoder().decode(VoiceIPCCommand.self, from: req.body) else {
                            Self.sendHTTPResponse(conn, status: 400, reason: "Bad Request", body: Data("{\"error\":\"invalid_command\"}".utf8), timeoutWork: timeoutWork)
                            return
                        }
                        parsedCmd = cmd
                    }

                    Task { @MainActor in
                        if let parsedCmd {
                            self.handleCommand(parsedCmd)
                        }
                        self.liveState.engineWarm = self.isWarm && self.audioEngine.isRunning
                        self.liveState.updatedAt = Date().timeIntervalSince1970
                        let json = (try? JSONEncoder().encode(self.liveState)) ?? Data("{}".utf8)
                        Self.sendHTTPResponse(conn, status: 200, reason: "OK", body: json, timeoutWork: timeoutWork)
                    }
                }
            }
        }
        readLoop(accumulated: Data())
    }
}
