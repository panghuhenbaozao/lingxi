import Foundation
import XCTest

/// 本组用例只向独立临时目录写文件，不读取或覆盖真实 App Group 数据及云凭证。
/// 与其他修改全局设置的 XCTest 一样，应在同一测试进程内串行执行。
class PrivacyIsolatedTestCase: XCTestCase {
    private static let scopeSemaphore = DispatchSemaphore(value: 1)
    private var previousDirectory: URL?
    private var directory: URL?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("privacy-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        Self.scopeSemaphore.wait()
        directory = temporary
        previousDirectory = AppGroup.testingDataDirectory
        AppGroup.testingDataDirectory = temporary
        LingxiSettings.invalidateCache()
        AIConfig.invalidateCache()
        GeoLocationContext.invalidateCache()
        NetworkAuditTracker.reset()
        PrivacyGate.clearAudit()
    }

    override func tearDownWithError() throws {
        let temporary = directory
        AppGroup.testingDataDirectory = previousDirectory
        directory = nil
        LingxiSettings.invalidateCache()
        AIConfig.invalidateCache()
        GeoLocationContext.invalidateCache()
        // 不读取原目录文件，仅清除/失效本组会使用的设置缓存。
        NetworkAuditTracker.reset()
        PrivacyGate.clearAudit()
        if let temporary {
            defer { Self.scopeSemaphore.signal() }
            try FileManager.default.removeItem(at: temporary)
        }
        try super.tearDownWithError()
    }

    /// XCTest 的 async fulfillment 在较新 iOS 才可用；此桥接保持 iOS 16.0 兼容。
    func waitFor(_ expectations: [XCTestExpectation], timeout: TimeInterval,
                 file: StaticString = #filePath, line: UInt = #line) async {
        let result: XCTWaiter.Result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: XCTWaiter.wait(for: expectations, timeout: timeout))
            }
        }
        XCTAssertEqual(result, .completed, file: file, line: line)
    }

    func setIncognito(_ enabled: Bool) throws {
        var settings = LingxiSettings()
        settings.incognitoModeEnabled = enabled
        settings.typingStatsEnabled = true
        guard settings.save(notify: false) else {
            throw NSError(domain: "PrivacyTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法写入隔离测试设置"])
        }
        XCTAssertEqual(LingxiSettings.load().incognitoModeEnabled, enabled)
    }
}

/// 统计 startLoading（而非 canInit 探测次数），所有命中的请求立即失败，不连接外网。
final class PrivacySpyURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var count = 0
    private static var beforeResponse: (() -> Void)?
    private static var responseStatus: Int?
    private static var responseBody = "{}"
    private static var responseDelay: TimeInterval = 0
    private static var requests: [URLRequest] = []

    static var capturedRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    static func respond(status: Int, body: String = "{}", delay: TimeInterval = 0, beforeResponse: @escaping () -> Void) {
        lock.lock()
        Self.responseStatus = status
        Self.responseBody = body
        Self.responseDelay = delay
        Self.beforeResponse = beforeResponse
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        count = 0
        beforeResponse = nil
        responseStatus = nil
        responseBody = "{}"
        responseDelay = 0
        requests = []
        lock.unlock()
    }

    static var capturedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    override class func canInit(with request: URLRequest) -> Bool {
        let scheme = request.url?.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.count += 1
        Self.requests.append(request)
        let hook = Self.beforeResponse
        let status = Self.responseStatus
        let body = Self.responseBody
        let delay = Self.responseDelay
        Self.lock.unlock()
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        hook?()
        if let status, let url = request.url,
           let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
    }

    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PrivacySpyURLProtocol.self]
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        return URLSession(configuration: config)
    }
}
