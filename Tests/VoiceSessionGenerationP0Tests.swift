import Foundation
import XCTest

/// P1-4：语音会话 generation / sessionID 纯规则测试。
/// 覆盖键盘面板、WebKit 采集引擎、SFSpeech 回调、宿主 IPC（VoiceIPCBridge）与
/// BackgroundVoiceEngine 共用的 generation 递增、会话校验与向后兼容解码。
final class VoiceSessionGenerationP0Tests: XCTestCase {

    // MARK: - VoiceCaptureGeneration 基础语义

    func testGenerationIsMonotonicAndPositive() {
        var gen = 0
        var seen: [Int] = []
        for _ in 0..<5 {
            gen = VoiceCaptureGeneration.next(gen)
            seen.append(gen)
        }
        XCTAssertEqual(seen, [1, 2, 3, 4, 5], "generation 必须从 0 开始严格单调递增")
        XCTAssertTrue(VoiceCaptureGeneration.isCurrent(5, current: 5))
        XCTAssertFalse(VoiceCaptureGeneration.isCurrent(4, current: 5), "旧 generation 必须失效")
        XCTAssertFalse(VoiceCaptureGeneration.isCurrent(6, current: 5))
    }

    func testZeroIsNeverCurrent() {
        XCTAssertFalse(VoiceCaptureGeneration.isCurrent(0, current: 0))
        XCTAssertFalse(VoiceCaptureGeneration.isCurrent(0, current: 1))
        XCTAssertFalse(VoiceCaptureGeneration.isCurrent(1, current: 0))
        XCTAssertFalse(VoiceCaptureGeneration.isCurrent(-1, current: -1))
    }

    // MARK: - VoiceIPCCommand / VoiceIPCState sessionID 编解码与向后兼容

    func testCommandSessionIDRoundTrip() throws {
        let cmd = VoiceIPCCommand(
            action: .start,
            modeRaw: VoiceTranslateMode.zhToEn.rawValue,
            requestID: "req-session-7",
            timestamp: 1_700_000_000.25,
            sessionID: 7
        )
        let data = try JSONEncoder().encode(cmd)
        let decoded = try JSONDecoder().decode(VoiceIPCCommand.self, from: data)
        XCTAssertEqual(decoded.action, .start)
        XCTAssertEqual(decoded.modeRaw, cmd.modeRaw)
        XCTAssertEqual(decoded.sessionID, 7)
        XCTAssertEqual(decoded.requestID, "req-session-7")
        XCTAssertEqual(decoded.timestamp, 1_700_000_000.25, accuracy: 0.0001)
        // JSON 中必须实际写出 sessionID 字段，供宿主/测试检查
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(object?["sessionID"] as? Int, 7)
    }

    func testLegacyCommandWithoutSessionIDDefaultsToZero() throws {
        let legacyJSON = Data("{\"action\":\"stop\",\"modeRaw\":\"zhToEn\"}".utf8)
        let cmd = try JSONDecoder().decode(VoiceIPCCommand.self, from: legacyJSON)
        XCTAssertEqual(cmd.action, .stop)
        XCTAssertEqual(cmd.sessionID, 0, "旧版无 sessionID 的命令必须向后兼容默认 0")
        XCTAssertFalse(cmd.requestID.isEmpty)
        // 旧版默认 0 调用不携带 sid 的默认值与新版默认参数一致
        let constructed = VoiceIPCCommand(action: .stop, modeRaw: VoiceTranslateMode.zhToEn.rawValue)
        XCTAssertEqual(constructed.sessionID, 0)
    }

    func testStateSessionIDRoundTrip() throws {
        var st = VoiceIPCState(
            engineWarm: true,
            isRecording: true,
            isTranslating: false,
            modeRaw: VoiceTranslateMode.enToZh.rawValue,
            transcript: "hello",
            translatedText: "你好",
            audioLevel: 0.3,
            statusText: "🎙️ 正在听",
            errorText: nil,
            lastCommandID: "req-session-7",
            sessionID: 7
        )
        st.updatedAt = 1_700_000_000
        let data = try JSONEncoder().encode(st)
        let decoded = try JSONDecoder().decode(VoiceIPCState.self, from: data)
        XCTAssertEqual(decoded.sessionID, 7)
        XCTAssertEqual(decoded.lastCommandID, "req-session-7")
        XCTAssertEqual(decoded.transcript, "hello")
        XCTAssertEqual(decoded.translatedText, "你好")
        XCTAssertTrue(decoded.engineWarm)
        XCTAssertTrue(decoded.isRecording)
        XCTAssertEqual(decoded.audioLevel, 0.3, accuracy: 0.0001)
    }

    func testLegacyStateWithoutSessionIDDefaultsToZero() throws {
        let legacyJSON = Data("{\"engineWarm\":true,\"isRecording\":false,\"lastCommandID\":\"abc\"}".utf8)
        let st = try JSONDecoder().decode(VoiceIPCState.self, from: legacyJSON)
        XCTAssertTrue(st.engineWarm)
        XCTAssertFalse(st.isRecording)
        XCTAssertEqual(st.lastCommandID, "abc")
        XCTAssertEqual(st.sessionID, 0, "旧版无 sessionID 的状态必须向后兼容默认 0")
    }

    // MARK: - VoiceIPCBridge 会话校验

    func testAcceptsExpectedSessionID() {
        let state = VoiceIPCState(isRecording: true, sessionID: 3)
        XCTAssertTrue(VoiceIPCBridge.accepts(state, expectedSessionID: 3))
        XCTAssertFalse(VoiceIPCBridge.accepts(state, expectedSessionID: 2), "旧会话状态必须被拒绝")
        XCTAssertFalse(VoiceIPCBridge.accepts(state, expectedSessionID: 4))
    }

    func testAcceptsBackwardCompatibility() {
        // 期望 0（旧版调用方未绑定会话）不过滤
        let unboundState = VoiceIPCState(isRecording: true, sessionID: 5)
        XCTAssertTrue(VoiceIPCBridge.accepts(unboundState, expectedSessionID: 0))
        // 旧版宿主未回传 sessionID（0）时接受
        let legacyState = VoiceIPCState(isRecording: true, sessionID: 0)
        XCTAssertTrue(VoiceIPCBridge.accepts(legacyState, expectedSessionID: 5))
        // 负数期望值同样视为未绑定
        XCTAssertTrue(VoiceIPCBridge.accepts(unboundState, expectedSessionID: -1))
    }

    func testAcceptsCommandAcknowledgesRequestIDAndSession() {
        let cmd = VoiceIPCCommand(action: .start, modeRaw: VoiceTranslateMode.zhToEn.rawValue, requestID: "req-1", sessionID: 9)
        let matching = VoiceIPCState(isRecording: true, lastCommandID: "req-1", sessionID: 9)
        XCTAssertTrue(VoiceIPCBridge.accepts(matching, acknowledging: cmd))

        let wrongRequest = VoiceIPCState(isRecording: true, lastCommandID: "req-other", sessionID: 9)
        XCTAssertFalse(VoiceIPCBridge.accepts(wrongRequest, acknowledging: cmd), "requestID 去重必须保留")

        let staleSession = VoiceIPCState(isRecording: true, lastCommandID: "req-1", sessionID: 8)
        XCTAssertFalse(VoiceIPCBridge.accepts(staleSession, acknowledging: cmd), "属于旧会话的回执必须被拒绝")

        let legacyHostState = VoiceIPCState(isRecording: true, lastCommandID: "req-1", sessionID: 0)
        XCTAssertTrue(VoiceIPCBridge.accepts(legacyHostState, acknowledging: cmd), "旧版宿主未回传 sessionID 时兼容")
    }

    // MARK: - 宿主侧乱序命令判定

    func testStaleStopDetection() {
        XCTAssertTrue(VoiceCaptureGeneration.isStaleStop(sessionID: 2, activeSessionID: 3))
        XCTAssertFalse(VoiceCaptureGeneration.isStaleStop(sessionID: 3, activeSessionID: 3))
        // 任一为 0 表示旧版未绑定会话，不做拦截
        XCTAssertFalse(VoiceCaptureGeneration.isStaleStop(sessionID: 0, activeSessionID: 3))
        XCTAssertFalse(VoiceCaptureGeneration.isStaleStop(sessionID: 2, activeSessionID: 0))
    }

    func testLateStartAfterStopDetection() {
        let stopTime: TimeInterval = 1_700_000_100.0
        // 同 sessionID 且 start 创建时间不晚于 stop：属于乱序晚到的已取消会话 start
        XCTAssertTrue(VoiceCaptureGeneration.isLateStart(
            sessionID: 4,
            timestamp: stopTime - 0.5,
            stoppedSessionID: 4,
            stoppedTimestamp: stopTime
        ))
        // 同 sessionID 但 start 晚于 stop（例如键盘扩展进程重启后复用 sessionID）：新会话应被接受
        XCTAssertFalse(VoiceCaptureGeneration.isLateStart(
            sessionID: 4,
            timestamp: stopTime + 5,
            stoppedSessionID: 4,
            stoppedTimestamp: stopTime
        ))
        // 不同 sessionID 的新会话始终接受
        XCTAssertFalse(VoiceCaptureGeneration.isLateStart(
            sessionID: 5,
            timestamp: stopTime - 5,
            stoppedSessionID: 4,
            stoppedTimestamp: stopTime
        ))
        // 无停止记录或旧版未绑定会话（0）不拦截
        XCTAssertFalse(VoiceCaptureGeneration.isLateStart(
            sessionID: 4,
            timestamp: stopTime,
            stoppedSessionID: nil,
            stoppedTimestamp: nil
        ))
        XCTAssertFalse(VoiceCaptureGeneration.isLateStart(
            sessionID: 0,
            timestamp: stopTime - 1,
            stoppedSessionID: 0,
            stoppedTimestamp: stopTime
        ))
    }

    // MARK: - 会话切换模拟：取消后迟到回调不得匹配新会话

    func testCancelledSessionCallbacksCannotMatchNewSession() {
        var current = 0
        let sessionA = VoiceCaptureGeneration.next(current)
        current = sessionA
        // 中途取消/切换：generation 再次递增
        let sessionB = VoiceCaptureGeneration.next(current)
        current = sessionB
        XCTAssertNotEqual(sessionA, sessionB)
        XCTAssertFalse(VoiceCaptureGeneration.isCurrent(sessionA, current: current), "取消会话 A 的迟到回调必须被忽略")
        XCTAssertTrue(VoiceCaptureGeneration.isCurrent(sessionB, current: current), "新会话 B 的回调有效")

        // 取消会话（无新会话）后旧回调同样失效
        current = VoiceCaptureGeneration.next(current)
        let cancelled = current
        current = VoiceCaptureGeneration.next(current)
        XCTAssertFalse(VoiceCaptureGeneration.isCurrent(cancelled, current: current), "取消后的旧回调必须被忽略")
        XCTAssertTrue(VoiceCaptureGeneration.isCurrent(current, current: current))
    }

    // MARK: - 本机回环 HTTP 分片解析与安全校验

    func testLoopbackHTTPFramingAndSecurityGuards() {
        XCTAssertTrue(VoiceIPCBridge.constantTimeEqual("abc123", "abc123"))
        XCTAssertFalse(VoiceIPCBridge.constantTimeEqual("abc123", "abc124"))
        XCTAssertFalse(VoiceIPCBridge.constantTimeEqual("abc", "abcd"))

        let body = "{\"action\":\"start\"}"
        let raw = "POST /voice/command HTTP/1.1\r\nHost: 127.0.0.1:48921\r\nX-Lingxi-Voice-Token: secret-tok\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let partial = Data(raw.utf8.prefix(raw.utf8.count - 4))
        XCTAssertEqual(VoiceIPCBridge.parseLoopbackHTTPRequest(partial), .incomplete)

        guard case .complete(let req) = VoiceIPCBridge.parseLoopbackHTTPRequest(Data(raw.utf8)) else {
            return XCTFail("完整请求应解析成功")
        }
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.path, "/voice/command")
        XCTAssertEqual(String(data: req.body, encoding: .utf8), body)
        XCTAssertNil(VoiceIPCBridge.validateLoopbackRequest(req, expectedToken: "secret-tok"))
        XCTAssertEqual(VoiceIPCBridge.validateLoopbackRequest(req, expectedToken: "wrong-tok"), 401)

        let withOrigin = VoiceIPCBridge.LoopbackHTTPRequest(
            method: "POST",
            path: "/voice/command",
            headers: ["host": "127.0.0.1:48921", "origin": "https://evil.example", "x-lingxi-voice-token": "secret-tok"],
            body: Data(body.utf8)
        )
        XCTAssertEqual(VoiceIPCBridge.validateLoopbackRequest(withOrigin, expectedToken: "secret-tok"), 403)

        let badHost = VoiceIPCBridge.LoopbackHTTPRequest(
            method: "GET",
            path: "/voice/state",
            headers: ["host": "rebind.evil.example", "x-lingxi-voice-token": "secret-tok"],
            body: Data()
        )
        XCTAssertEqual(VoiceIPCBridge.validateLoopbackRequest(badHost, expectedToken: "secret-tok"), 403)

        let legacyGetCmd = VoiceIPCBridge.LoopbackHTTPRequest(
            method: "GET",
            path: "/voice/cmd",
            headers: ["host": "127.0.0.1:48921", "x-lingxi-voice-token": "secret-tok"],
            body: Data()
        )
        XCTAssertEqual(VoiceIPCBridge.validateLoopbackRequest(legacyGetCmd, expectedToken: "secret-tok"), 405)

        let huge = Data(repeating: 0x41, count: VoiceIPCBridge.maxLoopbackRequestBytes + 1)
        XCTAssertEqual(VoiceIPCBridge.parseLoopbackHTTPRequest(huge), .payloadTooLarge)

        // Content-Length 接近 Int.max 时必须直接返回 payloadTooLarge，绝不触发 Swift 整型加法溢出崩溃
        let overflowReq = "POST /voice/command HTTP/1.1\r\nHost: 127.0.0.1:48921\r\nContent-Length: \(Int.max)\r\n\r\n{}"
        XCTAssertEqual(VoiceIPCBridge.parseLoopbackHTTPRequest(Data(overflowReq.utf8)), .payloadTooLarge)

        // 非零 startIndex 的 Data 切片必须正确解析 body
        let prefixed = Data("XXXX\(raw)".utf8)
        let sliced = prefixed.dropFirst(4)
        XCTAssertEqual(sliced.startIndex, 4)
        guard case .complete(let slicedReq) = VoiceIPCBridge.parseLoopbackHTTPRequest(sliced) else {
            return XCTFail("非零 startIndex 的 Data 切片应解析成功")
        }
        XCTAssertEqual(String(data: slicedReq.body, encoding: .utf8), body)
    }
}
