import Foundation
import XCTest

final class KeyboardDataReceiptTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_764_650_000)
    /// 用本机时区算日期键，测试在任何时区运行都不会把这一天当成未来
    private var dayKey: String { TypingStatsDayKey.string(now, calendar: TypingStatsDayKey.calendar(.current)) }

    private func samplePayload(createdAt: Date? = nil) -> KeyboardDataReceipt.Payload {
        var day = TypingDailyStat(chars: 1234, activeSeconds: 600)
        day.deletes = 12
        day.hourlyChars[9] = 1234
        day.schemeChars["quanpin"] = 1234
        let typing = TypingStatsSnapshot(days: [dayKey: day])
        var usage = AIUsageSnapshot()
        let call = AIUsageLedgerEntry(id: "k1", timestamp: Int((createdAt ?? now).timeIntervalSince1970) - 60,
                                      provider: "openAICompatible", model: "deepseek-chat", feature: "polish",
                                      thinkingMode: "off", ttftMs: 100, totalMs: 300, inputChars: 10,
                                      outputChars: 20, thoughtChars: 0, serviceID: "a", serviceName: "DeepSeek",
                                      source: .keyboard)
        usage.append(call, calendar: TypingStatsDayKey.calendar(.current))
        return KeyboardDataReceipt.makePayload(now: createdAt ?? now, hasFullAccess: true, configurationReceipt: nil,
                                               typing: typing, usage: usage, activeServiceID: "a",
                                               activeServiceName: "DeepSeek", activeModel: "deepseek-chat")
    }

    func testRoundTripKeepsTheNumbers() throws {
        let payload = samplePayload()
        let token = try XCTUnwrap(KeyboardDataReceipt.encode(payload))
        XCTAssertTrue(token.hasPrefix("LXRECEIPT2:"))
        let decoded = try XCTUnwrap(KeyboardDataReceipt.decode(token, now: now.addingTimeInterval(30)))
        XCTAssertEqual(decoded, payload)
        XCTAssertEqual(decoded.typing?.days[dayKey]?.chars, 1234)
        XCTAssertEqual(decoded.usage?.entries.first?.id, "k1")
    }

    func testPayloadHasNoPlaceForKeysOrText() throws {
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(samplePayload()), encoding: .utf8))
        for forbidden in ["apiKey", "APIKey", "prompt", "output\"", "content", "clipboard"] {
            XCTAssertFalse(json.contains(forbidden), forbidden)
        }
    }

    func testExpiredAndFutureReceiptsAreRejected() throws {
        let token = try XCTUnwrap(KeyboardDataReceipt.encode(samplePayload()))
        XCTAssertNil(KeyboardDataReceipt.decode(token, now: now.addingTimeInterval(KeyboardDataReceipt.lifetime + 1)))
        let future = try XCTUnwrap(KeyboardDataReceipt.encode(samplePayload(createdAt: now.addingTimeInterval(60))))
        XCTAssertNil(KeyboardDataReceipt.decode(future, now: now))
    }

    func testLifetimeCannotBeStretchedByTheSender() throws {
        var payload = samplePayload()
        payload.expiresAt = payload.createdAt.addingTimeInterval(86_400)
        let token = try XCTUnwrap(KeyboardDataReceipt.encode(payload))
        XCTAssertNil(KeyboardDataReceipt.decode(token, now: now.addingTimeInterval(10)))
    }

    func testUnknownVersionIsRejected() throws {
        var payload = samplePayload()
        payload.version = 2
        let token = try XCTUnwrap(KeyboardDataReceipt.encode(payload))
        XCTAssertNil(KeyboardDataReceipt.decode(token, now: now))
    }

    func testTruncatedTokensAndOldPrefixAreNotDataReceipts() throws {
        let token = try XCTUnwrap(KeyboardDataReceipt.encode(samplePayload()))
        XCTAssertNil(KeyboardDataReceipt.decode(String(token.dropLast(12)), now: now))
        XCTAssertNil(KeyboardDataReceipt.decode("LXRECEIPT1:" + token.dropFirst("LXRECEIPT2:".count), now: now))
        XCTAssertNil(KeyboardDataReceipt.decode(String(repeating: "A", count: 600_000), now: now))
    }

    func testCompressionBombIsRejected() throws {
        let huge = Data(repeating: 0x20, count: KeyboardDataReceipt.maxDecodedBytes + 4096)
        let compressed = try (huge as NSData).compressed(using: .lzfse) as Data
        let wire = Data("LZFS".utf8) + compressed
        let token = "LXRECEIPT2:" + wire.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertNil(KeyboardDataReceipt.decode(token, now: now))
    }

    func testOnlySmallTokensGoIntoTheCallbackAddress() throws {
        let token = try XCTUnwrap(KeyboardDataReceipt.encode(samplePayload()))
        let url = try XCTUnwrap(KeyboardDataReceipt.callbackURL(for: token))
        XCTAssertEqual(url.host, "keyboard-data")
        XCTAssertEqual(KeyboardDataReceipt.token(from: url), token)
        XCTAssertNil(KeyboardDataReceipt.callbackURL(for: "LXRECEIPT2:" + String(repeating: "a", count: 9_000)))
        let importURL = try XCTUnwrap(KeyboardDataReceipt.importURL)
        XCTAssertNil(KeyboardDataReceipt.token(from: importURL))
    }

    func testImportedReceiptsCanBeMergedTwiceWithoutDoubling() throws {
        let payload = samplePayload()
        let name = "test_receipt_stats_\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(at: AppGroup.fileURL(name)) }
        let store = TypingStatsStore(fileName: name)
        let typing = try XCTUnwrap(payload.typing)
        XCTAssertTrue(store.merge(typing, now: now))
        XCTAssertTrue(store.merge(typing, now: now))
        XCTAssertEqual(store.snapshot().days[dayKey]?.chars, 1234)
    }

    func testImportFreshnessNeverMovesBackwards() {
        let url = AppGroup.fileURL(KeyboardDataImportState.fileName)
        let original = try? Data(contentsOf: url)
        defer {
            if let original { try? original.write(to: url) } else { try? FileManager.default.removeItem(at: url) }
        }
        try? FileManager.default.removeItem(at: url)
        XCTAssertTrue(KeyboardDataImportState.record(keyboardDataAt: now, importedAt: now))
        XCTAssertTrue(KeyboardDataImportState.record(keyboardDataAt: now.addingTimeInterval(-3600), importedAt: now))
        XCTAssertEqual(KeyboardDataImportState.load().keyboardDataAt, now)
    }

    func testClipboardClassifierTreatsReceiptTokenAsSensitive() throws {
        let token = try XCTUnwrap(KeyboardDataReceipt.encode(samplePayload()))
        XCTAssertTrue(ClipboardClassifier.isSensitiveContent(token))
    }
}
