import Foundation

// MARK: - P1-5：幂等键生成、非幂等传输安全策略与直连传输辅助

/// 国内 IPv4 直连传输的结构化失败：明确标记失败是否可证明发生在请求体写出之前，
/// 供非幂等请求判断能否安全切换到下一个 IP / 通道。
struct ChinaDirectTransportError: LocalizedError, Equatable {
    let message: String
    /// true 仅表示连接/TLS 尚在建立阶段或发送开始前即失败，可确认服务器不可能已收到请求。
    let failedBeforeSendingRequest: Bool

    var errorDescription: String? { message }
}

/// P1-5：客户端幂等与重试策略（纯函数，便于单测）。
enum CloudIdempotency {
    /// 已鉴权的变更 POST 必须携带 `Idempotency-Key` 的路由（与服务端接受的路由保持一致）。
    static let protectedMutationPaths: Set<String> = [
        "/api/v1/analytics/typing-events",
        "/api/v1/analytics/api-usage",
        "/api/v1/analytics/lexicon-habits",
        "/api/v1/compliance/consent",
        "/api/v1/auth/api-key/rotate",
        "/api/v1/auth/password/change"
    ]

    /// 只有 GET/HEAD/OPTIONS 属于可安全重放的只读方法；其余方法（POST/DELETE/PATCH/PUT）一律按非幂等处理，
    /// 包括 /api/v1/auth/refresh 与 /api/v1/sync/push。
    static func isIdempotentMethod(_ method: String) -> Bool {
        let upper = method.uppercased()
        return upper == "GET" || upper == "HEAD" || upper == "OPTIONS"
    }

    static func requiresIdempotencyKey(method: String, path: String, requireAuth: Bool) -> Bool {
        requireAuth && method.uppercased() == "POST" && protectedMutationPaths.contains(path)
    }

    /// 32 位十六进制（无连字符）UUID，匹配服务端正则 `^[A-Za-z0-9_-]{16,64}$`。
    static func generateKey() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// 每次逻辑请求只生成一次幂等键；401 刷新后的重放由上层传入同一 proposed 键原样复用。
    static func idempotencyKey(
        method: String,
        path: String,
        requireAuth: Bool,
        proposed: String?
    ) -> String? {
        if let proposed, !proposed.isEmpty { return proposed }
        guard requiresIdempotencyKey(method: method, path: path, requireAuth: requireAuth) else { return nil }
        return generateKey()
    }

    /// 只有能证明“请求体尚未写出”的失败（TCP/TLS/DNS/无网络等连接前错误）才允许换通道或换 IP 重试；
    /// 超时、连接中断、收到响应后失败等可能已产生服务端副作用的错误绝不重试。
    static func isGuaranteedPreSendFailure(_ error: Error) -> Bool {
        if let transportError = error as? ChinaDirectTransportError {
            return transportError.failedBeforeSendingRequest
        }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .notConnectedToInternet,
             .secureConnectionFailed,
             .serverCertificateUntrusted,
             .serverCertificateHasBadDate,
             .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot,
             .clientCertificateRequired,
             .clientCertificateRejected:
            return true
        default:
            return false
        }
    }
}

extension ChinaDirectIPv4Transport {
    /// 非幂等方法（POST/DELETE/PATCH 等）专用：按顺序逐个尝试单个 IPv4 候选节点，绝不并发多路竞速。
    /// 仅当失败可证明发生在请求体写出之前时才尝试下一个 IP；一旦可能已发送请求立即停止，避免重复副作用。
    static func sendSequentialNonIdempotent(
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval = 8
    ) async throws -> (statusCode: Int, data: Data, matchedIP: String) {
        let candidates = orderedCandidateIPs()
        var lastError: Error = CloudBackendError.networkFailure("国内 IPv4 优选节点暂不可达")
        for ip in candidates {
            try Task.checkCancellation()
            do {
                let res = try await sendSingleIPv4(
                    ip: ip,
                    host: host,
                    method: method,
                    path: path,
                    headers: headers,
                    body: body,
                    timeoutSeconds: timeoutSeconds
                )
                recordFastIPv4(ip)
                return (res.statusCode, res.data, ip)
            } catch let transportError as ChinaDirectTransportError {
                lastError = transportError
                guard transportError.failedBeforeSendingRequest else { throw transportError }
            }
        }
        throw lastError
    }

    static func sanitizeHTTPToken(_ raw: String) -> String {
        String(raw.unicodeScalars.prefix(while: { $0.value != 0x0D && $0.value != 0x0A && $0.value != 0x00 }))
    }

    static func buildHTTP11Request(
        host: String,
        method: String,
        path: String,
        headers: [String: String],
        body: Data?
    ) -> Data {
        let safeMethod = sanitizeHTTPToken(method).trimmingCharacters(in: .whitespaces)
        let safePath = sanitizeHTTPToken(path)
        let safeHost = sanitizeHTTPToken(host)
        var lines: [String] = [
            "\(safeMethod) \(safePath) HTTP/1.1",
            "Host: \(safeHost)",
            "User-Agent: LingxiIME-iOS/5.1.4",
            "Accept: application/json",
            "Accept-Encoding: identity",
            "Connection: close"
        ]
        for (k, v) in headers {
            let safeKey = sanitizeHTTPToken(k).trimmingCharacters(in: .whitespaces)
            let safeVal = sanitizeHTTPToken(v)
            guard !safeKey.isEmpty else { continue }
            let lower = safeKey.lowercased()
            if lower == "host" || lower == "connection" || lower == "accept-encoding" || lower == "content-length" {
                continue
            }
            lines.append("\(safeKey): \(safeVal)")
        }
        if let body, !body.isEmpty {
            lines.append("Content-Length: \(body.count)")
        } else if safeMethod == "POST" || safeMethod == "PUT" || safeMethod == "PATCH" {
            lines.append("Content-Length: 0")
        }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if let body, !body.isEmpty {
            data.append(body)
        }
        return data
    }

    /// 解析 HTTP/1.1 响应（兼容标准 Content-Length 完整性校验与严格 Transfer-Encoding: chunked）。
    static func parseHTTPResponse(_ raw: Data) -> (statusCode: Int, data: Data)? {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let sepRange = raw.range(of: separator) else { return nil }
        let headerData = raw[raw.startIndex..<sepRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
            return nil
        }
        let headerLines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = headerLines.first else { return nil }
        let statusParts = statusLine.split(separator: " ")
        guard statusParts.count >= 2, let code = Int(statusParts[1]) else { return nil }

        var isChunked = false
        var expectedContentLength: Int?
        for line in headerLines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
                if name == "transfer-encoding" && value.contains("chunked") {
                    isChunked = true
                } else if name == "content-length", let len = Int(value), len >= 0 {
                    expectedContentLength = len
                }
            }
        }
        let bodySlice = Data(raw[sepRange.upperBound...])
        if isChunked {
            guard let decoded = decodeChunkedBody(bodySlice) else { return nil }
            return (code, decoded)
        }
        if let expectedLen = expectedContentLength {
            guard bodySlice.count >= expectedLen else { return nil }
            return (code, Data(bodySlice.prefix(expectedLen)))
        }
        return (code, bodySlice)
    }

    private static func decodeChunkedBody(_ data: Data) -> Data? {
        var result = Data()
        var cursor = data.startIndex
        let crlf = Data([0x0D, 0x0A])
        while cursor < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: cursor..<data.endIndex) else {
                return nil
            }
            let sizeText = String(data: data[cursor..<lineEnd.lowerBound], encoding: .ascii)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(sizeText, radix: 16), chunkSize >= 0 else {
                return nil
            }
            cursor = lineEnd.upperBound
            if chunkSize == 0 {
                return result
            }
            guard cursor + chunkSize + 2 <= data.endIndex else {
                return nil
            }
            guard data[(cursor + chunkSize)..<(cursor + chunkSize + 2)] == crlf else {
                return nil
            }
            if result.count + chunkSize > maxResponseBytes {
                return nil
            }
            result.append(data[cursor..<(cursor + chunkSize)])
            cursor += chunkSize + 2
        }
        return nil
    }
}
