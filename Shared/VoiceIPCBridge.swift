import Foundation
import Security

/// 语音采集会话（session generation）纯规则：键盘面板、WebKit 采集引擎与主 App 后台引擎共用同一套
/// 单调递增 generation 语义，所有异步回调（getUserMedia、SFSpeech、翻译流、轮询、看门狗）都携带
/// 创建时的 generation，只有与当前 generation 完全一致时才允许修改状态，杜绝旧会话回调串入新会话。
enum VoiceCaptureGeneration {
    /// 生成下一个单调递增的 generation（从 0 开始，溢出安全回绕）。
    static func next(_ current: Int) -> Int {
        var value = current
        value &+= 1
        return value
    }

    /// 仅当候选 token 为有效正数且等于当前 generation 时才视为当前会话；
    /// 0 永远不是有效会话（闲置/已失效）。
    static func isCurrent(_ candidate: Int, current: Int) -> Bool {
        candidate > 0 && candidate == current
    }

    /// 宿主侧：旧会话的 stop 迟到（session 非 0 且与当前正在收音的会话不同）时，
    /// 只能回执，不能停止新会话正在进行的收音。
    static func isStaleStop(sessionID: Int, activeSessionID: Int) -> Bool {
        sessionID > 0 && activeSessionID > 0 && sessionID != activeSessionID
    }

    /// 宿主侧：已取消/已停止会话的 start 因乱序晚到（同 sessionID 且命令创建时间不晚于 stop），
    /// 只能回执，不能重新启动后台录音。
    static func isLateStart(
        sessionID: Int,
        timestamp: TimeInterval,
        stoppedSessionID: Int?,
        stoppedTimestamp: TimeInterval?
    ) -> Bool {
        guard sessionID > 0, let stoppedSessionID, let stoppedTimestamp else { return false }
        return sessionID == stoppedSessionID && timestamp <= stoppedTimestamp
    }
}

/// 主 App 后台语音引擎 ↔ 键盘扩展实时双通道通信协议（v5.6.2 去重 + 诊断 + 零代理劫持版）：
/// - 通道 1（App Group 可用，如正式签名 / 巨魔 / 含组侧载）：共享容器 JSON + Darwin 通知毫秒级直连，并用 `requestID` 防重复执行；
/// - 通道 2（免费侧载无 App Group）：单包 `GET http://127.0.0.1:48921/voice/cmd`（强制 `connectionProxyDictionary = [:]` 绕过代理）；
/// - 诊断信息：明确区分「App Group 在线 / 本机回环在线 / 免费侧载沙盒隔离」，杜绝无提示静默失灵！
struct VoiceIPCCommand: Codable, Equatable {
    enum Action: String, Codable {
        case start
        case stop
        case clear
        case ping
    }

    var action: Action
    var modeRaw: String
    var requestID: String = UUID().uuidString
    var timestamp: TimeInterval = Date().timeIntervalSince1970
    /// 键盘侧单调递增的采集会话 generation；0 表示旧版未绑定会话的调用方。
    var sessionID: Int = 0

    enum CodingKeys: String, CodingKey {
        case action, modeRaw, requestID, timestamp, sessionID
    }

    init(
        action: Action,
        modeRaw: String,
        requestID: String = UUID().uuidString,
        timestamp: TimeInterval = Date().timeIntervalSince1970,
        sessionID: Int = 0
    ) {
        self.action = action
        self.modeRaw = modeRaw
        self.requestID = requestID
        self.timestamp = timestamp
        self.sessionID = sessionID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(Action.self, forKey: .action)
        modeRaw = try c.decode(String.self, forKey: .modeRaw)
        requestID = try c.decodeIfPresent(String.self, forKey: .requestID) ?? UUID().uuidString
        timestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .timestamp) ?? Date().timeIntervalSince1970
        // 向后兼容：旧版 JSON 不含 sessionID 时默认 0（未绑定会话）。
        sessionID = try c.decodeIfPresent(Int.self, forKey: .sessionID) ?? 0
    }
}

struct VoiceIPCState: Codable, Equatable {
    var engineWarm: Bool = false
    var isRecording: Bool = false
    var isTranslating: Bool = false
    var modeRaw: String = VoiceTranslateMode.zhToEn.rawValue
    var transcript: String = ""
    var translatedText: String = ""
    var audioLevel: Double = 0
    var statusText: String = ""
    var errorText: String? = nil
    var lastCommandID: String = ""
    /// 宿主回传的采集会话 generation（与 VoiceIPCCommand.sessionID 对应）；0 表示旧版宿主未回传。
    var sessionID: Int = 0
    var updatedAt: TimeInterval = Date().timeIntervalSince1970

    var isHeartbeatFresh: Bool {
        engineWarm && (Date().timeIntervalSince1970 - updatedAt) < 18.0
    }

    enum CodingKeys: String, CodingKey {
        case engineWarm, isRecording, isTranslating, modeRaw, transcript, translatedText, audioLevel, statusText, errorText, lastCommandID, sessionID, updatedAt
    }

    init(
        engineWarm: Bool = false,
        isRecording: Bool = false,
        isTranslating: Bool = false,
        modeRaw: String = VoiceTranslateMode.zhToEn.rawValue,
        transcript: String = "",
        translatedText: String = "",
        audioLevel: Double = 0,
        statusText: String = "",
        errorText: String? = nil,
        lastCommandID: String = "",
        sessionID: Int = 0,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.engineWarm = engineWarm
        self.isRecording = isRecording
        self.isTranslating = isTranslating
        self.modeRaw = modeRaw
        self.transcript = transcript
        self.translatedText = translatedText
        self.audioLevel = audioLevel
        self.statusText = statusText
        self.errorText = errorText
        self.lastCommandID = lastCommandID
        self.sessionID = sessionID
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engineWarm = try c.decodeIfPresent(Bool.self, forKey: .engineWarm) ?? false
        isRecording = try c.decodeIfPresent(Bool.self, forKey: .isRecording) ?? false
        isTranslating = try c.decodeIfPresent(Bool.self, forKey: .isTranslating) ?? false
        modeRaw = try c.decodeIfPresent(String.self, forKey: .modeRaw) ?? VoiceTranslateMode.zhToEn.rawValue
        transcript = try c.decodeIfPresent(String.self, forKey: .transcript) ?? ""
        translatedText = try c.decodeIfPresent(String.self, forKey: .translatedText) ?? ""
        audioLevel = try c.decodeIfPresent(Double.self, forKey: .audioLevel) ?? 0
        statusText = try c.decodeIfPresent(String.self, forKey: .statusText) ?? ""
        errorText = try c.decodeIfPresent(String.self, forKey: .errorText)
        lastCommandID = try c.decodeIfPresent(String.self, forKey: .lastCommandID) ?? ""
        // 向后兼容：旧版宿主状态不含 sessionID 时默认 0（视为未绑定会话的旧宿主）。
        sessionID = try c.decodeIfPresent(Int.self, forKey: .sessionID) ?? 0
        updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? Date().timeIntervalSince1970
    }
}

struct VoiceProbeResult {
    let state: VoiceIPCState?
    let channel: String
    let detail: String

    var isWarm: Bool { state?.isHeartbeatFresh == true }
}

enum VoiceIPCBridge {
    static let loopbackPort: UInt16 = 48921
    static let commandFileName = "lingxi_voice_cmd.json"
    static let stateFileName = "lingxi_voice_state.json"
    static let loopbackTokenFileName = "lingxi_voice_loopback_token.json"
    static let loopbackTokenHeader = "X-Lingxi-Voice-Token"
    static let maxLoopbackRequestBytes = 16 * 1024

    private struct LoopbackTokenBox: Codable {
        let token: String
    }

    struct LoopbackHTTPRequest: Equatable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    enum LoopbackHTTPParseStatus: Equatable {
        case incomplete
        case payloadTooLarge
        case malformed
        case complete(LoopbackHTTPRequest)
    }

    /// 确保本机回环鉴权令牌存在（仅在 App Group 可用时生成并持久化 256-bit 随机令牌）。
    @discardableResult
    static func ensureLoopbackToken() -> String? {
        guard AppGroup.isAvailable else { return nil }
        if let existing = loadLoopbackToken(), !existing.isEmpty {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        guard AppGroup.writeJSON(LoopbackTokenBox(token: hex), to: loopbackTokenFileName, protected: true) else {
            return nil
        }
        return hex
    }

    static func loadLoopbackToken() -> String? {
        guard AppGroup.isAvailable else { return nil }
        guard let box = AppGroup.readJSON(LoopbackTokenBox.self, from: loopbackTokenFileName),
              !box.token.isEmpty else {
            return nil
        }
        return box.token
    }

    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    /// 解析本机回环 HTTP/1.1 请求（支持分片到达、校验 Content-Length 上限，杜绝单包截断或超大包 DoS）。
    static func parseLoopbackHTTPRequest(_ buffer: Data) -> LoopbackHTTPParseStatus {
        if buffer.count > maxLoopbackRequestBytes {
            return .payloadTooLarge
        }
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let headerRange = buffer.range(of: sep) else {
            return .incomplete
        }
        let headerData = buffer[..<headerRange.lowerBound]
        guard let headerStr = String(data: headerData, encoding: .utf8) else {
            return .malformed
        }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .malformed
        }
        let reqParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard reqParts.count >= 2 else {
            return .malformed
        }
        let method = String(reqParts[0]).uppercased()
        let rawTarget = String(reqParts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = val
            }
        }

        var contentLength = 0
        if let clRaw = headers["content-length"] {
            guard let parsedLen = Int(clRaw), parsedLen >= 0 else {
                return .malformed
            }
            if parsedLen > maxLoopbackRequestBytes {
                return .payloadTooLarge
            }
            contentLength = parsedLen
        }
        let headerByteCount = headerRange.upperBound - buffer.startIndex
        if headerByteCount + contentLength > maxLoopbackRequestBytes {
            return .payloadTooLarge
        }
        let totalNeeded = headerByteCount + contentLength
        if buffer.count < totalNeeded {
            return .incomplete
        }
        let bodyEnd = headerRange.upperBound + contentLength
        let body = contentLength > 0 ? Data(buffer[headerRange.upperBound..<bodyEnd]) : Data()
        return .complete(LoopbackHTTPRequest(method: method, path: path, headers: headers, body: body))
    }

    /// 校验回环请求的抗 CSRF/DNS Rebinding 与本地令牌鉴权；通过返回 nil，拒绝返回对应 HTTP 状态码。
    static func validateLoopbackRequest(_ req: LoopbackHTTPRequest, expectedToken: String?) -> Int? {
        if let origin = req.headers["origin"], !origin.isEmpty {
            return 403
        }
        if let fetchSite = req.headers["sec-fetch-site"]?.lowercased(),
           !fetchSite.isEmpty, fetchSite != "none" {
            return 403
        }
        if let host = req.headers["host"]?.lowercased(), !host.isEmpty {
            let allowedHosts: Set<String> = ["127.0.0.1:\(loopbackPort)", "127.0.0.1"]
            if !allowedHosts.contains(host) {
                return 403
            }
        }
        if req.path == "/voice/cmd" {
            return 405
        }
        if let expectedToken, !expectedToken.isEmpty {
            guard let provided = req.headers[loopbackTokenHeader.lowercased()],
                  constantTimeEqual(provided, expectedToken) else {
                return 401
            }
        }
        if (req.method == "GET" && req.path == "/voice/state") ||
           (req.method == "POST" && req.path == "/voice/command") {
            return nil
        }
        return 404
    }

    static func writeCommandToShared(_ cmd: VoiceIPCCommand) {
        guard AppGroup.isAvailable else { return }
        _ = AppGroup.writeJSON(cmd, to: commandFileName)
        AppGroupNotifications.post(AppGroupNotifications.voiceCommand)
    }

    static func readCommandFromShared() -> VoiceIPCCommand? {
        guard AppGroup.isAvailable else { return nil }
        return AppGroup.readJSON(VoiceIPCCommand.self, from: commandFileName)
    }

    static func writeStateToShared(_ state: VoiceIPCState) {
        guard AppGroup.isAvailable else { return }
        _ = AppGroup.writeJSON(state, to: stateFileName)
        AppGroupNotifications.post(AppGroupNotifications.voiceState)
    }

    static func readStateFromShared() -> VoiceIPCState? {
        guard AppGroup.isAvailable else { return nil }
        return AppGroup.readJSON(VoiceIPCState.self, from: stateFileName)
    }

    // MARK: - 键盘侧双通道客户端（强制绕过系统 VPN/代理，零重复命令竞争）

    private static let fastSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 0.75
        cfg.timeoutIntervalForResource = 1.1
        cfg.waitsForConnectivity = false
        cfg.connectionProxyDictionary = [:]
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static func probeHostEngine() async -> VoiceProbeResult {
        if AppGroup.isAvailable, let shared = readStateFromShared(), shared.isHeartbeatFresh {
            return VoiceProbeResult(state: shared, channel: "AppGroup", detail: "共享容器直连在线")
        }
        guard let url = URL(string: "http://127.0.0.1:\(loopbackPort)/voice/state") else {
            return VoiceProbeResult(state: nil, channel: "none", detail: "回环地址无效")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.assumesHTTP3Capable = false
        if let token = loadLoopbackToken() {
            req.setValue(token, forHTTPHeaderField: loopbackTokenHeader)
        }
        do {
            NetworkAuditTracker.record(.voiceLocal)
            let (data, resp) = try await fastSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return VoiceProbeResult(state: nil, channel: "none", detail: "后台语音未启动")
            }
            let decoded = try JSONDecoder().decode(VoiceIPCState.self, from: data)
            if decoded.isHeartbeatFresh {
                return VoiceProbeResult(state: decoded, channel: "Loopback", detail: "本机回环在线")
            }
            return VoiceProbeResult(state: decoded, channel: "Loopback", detail: "后台引擎已休眠")
        } catch {
            if AppGroup.isAvailable {
                return VoiceProbeResult(state: nil, channel: "none", detail: "主 App 后台语音未激活")
            }
            return VoiceProbeResult(
                state: nil,
                channel: "isolated",
                detail: "当前签名无 App Group 且系统隔离回环（推荐直接点下方「全屏语音同传」）"
            )
        }
    }

    static func fetchStateFromHost() async -> VoiceIPCState? {
        await probeHostEngine().state
    }

    /// 读取宿主状态并校验其属于期望的采集会话；过期/旧会话状态返回 nil。
    static func readStateFromHost(expectedSessionID: Int) async -> VoiceIPCState? {
        guard let st = await fetchStateFromHost() else { return nil }
        return accepts(st, expectedSessionID: expectedSessionID) ? st : nil
    }

    /// 会话校验（向后兼容）：
    /// - `expectedSessionID <= 0`：调用方未绑定会话（旧版调用），不过滤；
    /// - `state.sessionID <= 0`：旧版宿主尚未回传 sessionID，接受；
    /// - 否则必须严格相等。
    static func accepts(_ state: VoiceIPCState, expectedSessionID: Int) -> Bool {
        guard expectedSessionID > 0 else { return true }
        guard state.sessionID > 0 else { return true }
        return state.sessionID == expectedSessionID
    }

    /// 命令回执校验：必须同时匹配 requestID 去重与 session generation。
    static func accepts(_ state: VoiceIPCState, acknowledging cmd: VoiceIPCCommand) -> Bool {
        guard state.lastCommandID == cmd.requestID else { return false }
        return accepts(state, expectedSessionID: cmd.sessionID)
    }

    @discardableResult
    static func sendCommandToHost(_ cmd: VoiceIPCCommand) async -> VoiceIPCState? {
        // 1. App Group 可用时走共享容器 + Darwin 通知，并短暂等待回执（彻底避免再发 HTTP 造成重复 startCapture）
        if AppGroup.isAvailable {
            writeCommandToShared(cmd)
            for _ in 0..<7 {
                try? await Task.sleep(nanoseconds: 30_000_000)
                guard !Task.isCancelled else { return validatedSharedState(for: cmd) }
                if let st = readStateFromShared(), accepts(st, acknowledging: cmd) {
                    return st
                }
            }
            guard !Task.isCancelled else { return validatedSharedState(for: cmd) }
        }

        guard !Task.isCancelled else { return validatedSharedState(for: cmd) }

        // 2. 回退本机回环 POST JSON 指令（禁用有副作用的 GET，携带随机回环令牌与 sessionID 会话绑定）
        guard let url = URL(string: "http://127.0.0.1:\(loopbackPort)/voice/command"),
              let bodyData = try? JSONEncoder().encode(cmd) else {
            return validatedSharedState(for: cmd)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = loadLoopbackToken() {
            req.setValue(token, forHTTPHeaderField: loopbackTokenHeader)
        }
        req.assumesHTTP3Capable = false
        do {
            NetworkAuditTracker.record(.voiceLocal)
            let (data, resp) = try await fastSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return validatedSharedState(for: cmd)
            }
            let decoded = try JSONDecoder().decode(VoiceIPCState.self, from: data)
            return accepts(decoded, acknowledging: cmd) ? decoded : nil
        } catch {
            return validatedSharedState(for: cmd)
        }
    }

    /// 取消/超时兜底：仅返回仍属于本次命令会话的共享状态，避免旧会话回执被调用方应用。
    private static func validatedSharedState(for cmd: VoiceIPCCommand) -> VoiceIPCState? {
        guard let st = readStateFromShared() else { return nil }
        return accepts(st, expectedSessionID: cmd.sessionID) ? st : nil
    }
}
