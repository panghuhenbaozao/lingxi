import Foundation
import Network
import Security

// MARK: - 云端错误定义与中国大陆强制 IPv4 + TLS 1.3 SNI 直连引擎

public enum CloudBackendError: LocalizedError, Equatable {
    case invalidURL
    case unauthorized(String)
    case badRequest(String)
    case serverError(String)
    case networkFailure(String)
    /// 服务端同步响应中的记录/冲突结构损坏或无法解密：必须显式暴露，绝不静默丢弃
    case malformedSyncRecord(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "后端服务地址格式无效"
        case .unauthorized(let msg): return msg
        case .badRequest(let msg): return msg
        case .serverError(let msg): return msg
        case .networkFailure(let msg): return msg
        case .malformedSyncRecord(let msg): return msg
        }
    }
}

/// 中国大陆强制 IPv4 + TLS 1.3 SNI 直连引擎（使用系统原生 Network.framework + 完整苹果证书链校验，
/// 自动规避国内 4G/5G 蜂窝网络 IPv6 黑洞、UDP/QUIC 限速与偶发丢包节点）。
enum ChinaDirectIPv4Transport {
    private static let lock = NSLock()
    private static var cachedFastIPv4: String?

    static func orderedCandidateIPs() -> [String] {
        lock.lock()
        let fast = cachedFastIPv4
        lock.unlock()
        var list = CloudBackendConfig.chinaDirectIPv4Edges
        if let fast, let idx = list.firstIndex(of: fast) {
            list.remove(at: idx)
            list.insert(fast, at: 0)
        }
        return list
    }

    static func recordFastIPv4(_ ip: String) {
        lock.lock()
        cachedFastIPv4 = ip
        lock.unlock()
    }

    /// 并行竞速（Happy Eyeballs）直连多条国内实测可用的 Cloudflare Anycast IPv4 边缘，最快响应者胜出。
    /// P1-5：仅用于 GET/HEAD/OPTIONS 等只读幂等方法；非幂等方法必须走 `sendSequentialNonIdempotent`。
    static func send(
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval = 8
    ) async throws -> (statusCode: Int, data: Data, matchedIP: String) {
        guard CloudIdempotency.isIdempotentMethod(method) else {
            return try await sendSequentialNonIdempotent(
                host: host,
                method: method,
                path: path,
                headers: headers,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
        }
        let candidates = orderedCandidateIPs()
        let firstWave = Array(candidates.prefix(3))
        let secondWave = Array(candidates.dropFirst(3))

        do {
            return try await raceBatch(
                ips: firstWave,
                host: host,
                method: method,
                path: path,
                headers: headers,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
        } catch {
            guard !secondWave.isEmpty else { throw error }
            return try await raceBatch(
                ips: secondWave,
                host: host,
                method: method,
                path: path,
                headers: headers,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
        }
    }

    private static func raceBatch(
        ips: [String],
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, data: Data, matchedIP: String) {
        try await withThrowingTaskGroup(of: (Int, Data, String).self) { group in
            for ip in ips {
                group.addTask {
                    let res = try await sendSingleIPv4(
                        ip: ip,
                        host: host,
                        method: method,
                        path: path,
                        headers: headers,
                        body: body,
                        timeoutSeconds: timeoutSeconds
                    )
                    return (res.statusCode, res.data, ip)
                }
            }
            var lastErr: Error = CloudBackendError.networkFailure("国内 IPv4 优选节点暂不可达")
            while let next = await group.nextResult() {
                switch next {
                case .success(let winner):
                    recordFastIPv4(winner.2)
                    group.cancelAll()
                    return winner
                case .failure(let err):
                    if let transportError = err as? CloudBackendError {
                        lastErr = transportError
                    } else if let transportError = err as? LocalizedError, let message = transportError.errorDescription {
                        lastErr = CloudBackendError.networkFailure(message)
                    } else {
                        lastErr = err
                    }
                }
            }
            throw lastErr
        }
    }

    static let maxResponseBytes = 8 * 1024 * 1024

    private final class CancelBridge {
        private let lock = NSLock()
        private var isCancelled = false
        private var onCancelHandler: (() -> Void)?

        func bind(_ handler: @escaping () -> Void) {
            lock.lock()
            if isCancelled {
                lock.unlock()
                handler()
                return
            }
            onCancelHandler = handler
            lock.unlock()
        }

        func trigger() {
            lock.lock()
            isCancelled = true
            let handler = onCancelHandler
            onCancelHandler = nil
            lock.unlock()
            handler?()
        }
    }

    static func sendSingleIPv4(
        ip: String,
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, data: Data) {
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, host)
        // IPv4 优选直连使用 IP 作为 endpoint、域名作为 SNI，必须显式按 host 评估系统 SSL 信任链，
        // 避免默认按 IP 校验主机名导致握手失败，同时杜绝任何跳过证书校验的风险。
        let verifyQueue = DispatchQueue(label: "com.lingxi.china-ipv4.tls-verify.\(ip)")
        sec_protocol_options_set_verify_block(tlsOptions.securityProtocolOptions, { _, secTrust, completion in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true, host as CFString)
            SecTrustSetPolicies(trust, policy)
            var error: CFError?
            let trusted = SecTrustEvaluateWithError(trust, &error)
            completion(trusted)
        }, verifyQueue)
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.connectionTimeout = max(4, Int(timeoutSeconds.rounded()))
        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        if let ipOptions = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOptions.version = .v4
        }

        let connection = NWConnection(
            host: NWEndpoint.Host(ip),
            port: NWEndpoint.Port(integerLiteral: 443),
            using: params
        )
        let queue = DispatchQueue(label: "com.lingxi.china-ipv4.\(ip)")
        let payloadData = buildHTTP11Request(
            host: host,
            method: method,
            path: path,
            headers: headers,
            body: body
        )
        let cancelBridge = CancelBridge()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finishLock = NSLock()
                var finished = false
                var requestMayHaveBeenSent = false
                var received = Data()
                let timer = DispatchSource.makeTimerSource(queue: queue)

                func markRequestDispatchStarted() {
                    finishLock.lock()
                    requestMayHaveBeenSent = true
                    finishLock.unlock()
                }

                func finish(_ result: Result<(Int, Data), Error>, failedBeforeSend: Bool = false) {
                    finishLock.lock()
                    if finished {
                        finishLock.unlock()
                        return
                    }
                    finished = true
                    let mayHaveSent = requestMayHaveBeenSent
                    finishLock.unlock()
                    timer.cancel()
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    switch result {
                    case .success(let pair):
                        continuation.resume(returning: pair)
                    case .failure(let err):
                        if err is CancellationError || err is ChinaDirectTransportError {
                            continuation.resume(throwing: err)
                        } else {
                            let message = (err as? LocalizedError)?.errorDescription ?? err.localizedDescription
                            continuation.resume(throwing: ChinaDirectTransportError(
                                message: message,
                                failedBeforeSendingRequest: failedBeforeSend && !mayHaveSent
                            ))
                        }
                    }
                }

                cancelBridge.bind {
                    finish(.failure(CancellationError()))
                }

                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    finish(.failure(CloudBackendError.networkFailure("国内 IPv4 节点(\(ip))连接超时")), failedBeforeSend: true)
                }
                timer.resume()

                func readLoop() {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { content, _, isComplete, error in
                        if let content, !content.isEmpty {
                            if received.count + content.count > Self.maxResponseBytes {
                                finish(.failure(CloudBackendError.networkFailure("国内 IPv4 节点(\(ip))响应超过 8MB 上限")))
                                return
                            }
                            received.append(content)
                        }
                        if isComplete {
                            if let parsed = parseHTTPResponse(received) {
                                finish(.success(parsed))
                            } else {
                                finish(.failure(CloudBackendError.networkFailure("国内 IPv4 节点(\(ip))返回数据不完整")))
                            }
                            return
                        }
                        if let error {
                            if let parsed = parseHTTPResponse(received) {
                                finish(.success(parsed))
                            } else {
                                finish(.failure(CloudBackendError.networkFailure("国内 IPv4 读取失败(\(ip))：\(error.localizedDescription)")))
                            }
                            return
                        }
                        readLoop()
                    }
                }

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        markRequestDispatchStarted()
                        connection.send(content: payloadData, completion: .contentProcessed { sendErr in
                            if let sendErr {
                                finish(.failure(CloudBackendError.networkFailure("国内 IPv4 发送失败(\(ip))：\(sendErr.localizedDescription)")))
                                return
                            }
                            readLoop()
                        })
                    case .failed(let err):
                        finish(.failure(CloudBackendError.networkFailure("国内 IPv4 连接失败(\(ip))：\(err.localizedDescription)")), failedBeforeSend: true)
                    case .waiting(let err):
                        // 若无网络或路由明确不可达则尽快结束，避免干等超时
                        if case .posix(let code) = err, code == .ENETUNREACH || code == .EHOSTUNREACH || code == .ECONNREFUSED {
                            finish(.failure(CloudBackendError.networkFailure("国内 IPv4 节点不可达(\(ip))")), failedBeforeSend: true)
                        }
                    case .cancelled:
                        finish(.failure(CloudBackendError.networkFailure("连接已取消")))
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            cancelBridge.trigger()
        }
    }
}
