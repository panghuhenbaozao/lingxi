import Foundation
import XCTest

final class AIServiceBalanceTests: XCTestCase {
    private func service(_ url: String, provider: AIProvider = .openAICompatible) -> AIProviderProfile {
        AIProviderProfile(name: "S", provider: provider, baseURL: url, apiKey: "k", model: "m")
    }

    func testDeepSeekBalanceKeepsCurrenciesSeparate() throws {
        let data = Data(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"12.30","granted_balance":"2.30","topped_up_balance":"10.00"},{"currency":"USD","total_balance":"1.00","granted_balance":"0","topped_up_balance":"1.00"}]}"#.utf8)
        let value = try AIServiceBalance.decodeDeepSeek(data)
        XCTAssertEqual(value.kind, .prepaid)
        XCTAssertTrue(value.isAvailable)
        XCTAssertEqual(value.amounts.map(\.currency), ["CNY", "USD"])
        XCTAssertEqual(value.amounts.first?.total, Decimal(string: "12.30"))
        XCTAssertEqual(value.amounts.first?.granted, Decimal(string: "2.30"))
    }

    func testDeepSeekInsufficientBalanceIsReported() throws {
        let data = Data(#"{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"0.00"}]}"#.utf8)
        XCTAssertFalse(try AIServiceBalance.decodeDeepSeek(data).isAvailable)
    }

    func testDeepSeekResponseWithoutAvailabilityIsNotTrusted() {
        let data = Data(#"{"balance_infos":[{"currency":"CNY","total_balance":"5"}]}"#.utf8)
        XCTAssertThrowsError(try AIServiceBalance.decodeDeepSeek(data))
        XCTAssertThrowsError(try AIServiceBalance.decodeDeepSeek(Data("not json".utf8)))
    }

    func testOpenRouterNullLimitMeansUnlimitedNotZero() throws {
        let data = Data(#"{"data":{"label":"x","limit":null,"limit_remaining":null,"usage":3.5,"usage_monthly":1.25,"is_free_tier":false}}"#.utf8)
        let value = try AIServiceBalance.decodeOpenRouter(data)
        XCTAssertTrue(value.isUnlimited)
        XCTAssertTrue(value.isAvailable)
        XCTAssertEqual(value.usageMonthly, Decimal(string: "1.25"))
        XCTAssertEqual(value.usageTotal, Decimal(string: "3.5"))
    }

    func testOpenRouterRemainingLimit() throws {
        let data = Data(#"{"data":{"limit":10,"limit_remaining":0,"usage":10,"is_free_tier":true}}"#.utf8)
        let value = try AIServiceBalance.decodeOpenRouter(data)
        XCTAssertFalse(value.isUnlimited)
        XCTAssertEqual(value.limit, 10)
        XCTAssertEqual(value.limitRemaining, 0)
        XCTAssertFalse(value.isAvailable)
        XCTAssertTrue(value.isFreeTier)
        XCTAssertNil(value.usageMonthly)
    }

    func testBooleanIsNeverReadAsAnAmount() {
        let data = Data(#"{"data":{"limit":true,"limit_remaining":5}}"#.utf8)
        XCTAssertThrowsError(try AIServiceBalance.decodeOpenRouter(data))
        XCTAssertThrowsError(try AIServiceBalance.decodeOpenRouter(Data(#"{"limit":5}"#.utf8)))
    }

    func testOnlyOfficialHTTPSHostsGetBalanceQueries() {
        XCTAssertEqual(AIServiceBalance.endpoint(for: service("https://api.deepseek.com/v1")), .deepSeek)
        XCTAssertEqual(AIServiceBalance.endpoint(for: service("https://api.deepseek.com")), .deepSeek)
        XCTAssertEqual(AIServiceBalance.endpoint(for: service("https://openrouter.ai/api/v1")), .openRouter)
        for url in ["https://relay.example/v1", "https://api.deepseek.com.evil.example/v1",
                    "https://evil.example/api.deepseek.com/v1", "http://api.deepseek.com/v1",
                    "https://api.deepseek.com:8443/v1", "https://user@api.deepseek.com/v1",
                    "https://www.openrouter.ai/api/v1", "not a url"] {
            XCTAssertNil(AIServiceBalance.endpoint(for: service(url)), url)
        }
        XCTAssertNil(AIServiceBalance.endpoint(for: service("https://api.deepseek.com/v1", provider: .anthropic)))
    }

    func testRefreshPolicyCountsFailuresAndWaitsFiveMinutes() {
        let now = Date()
        XCTAssertTrue(AIBalanceRefreshPolicy.shouldRefresh(lastAttempt: nil, now: now))
        XCTAssertFalse(AIBalanceRefreshPolicy.shouldRefresh(lastAttempt: now.addingTimeInterval(-299), now: now))
        XCTAssertTrue(AIBalanceRefreshPolicy.shouldRefresh(lastAttempt: now.addingTimeInterval(-300), now: now))
        XCTAssertTrue(AIBalanceRefreshPolicy.shouldRefresh(lastAttempt: now.addingTimeInterval(60), now: now),
                      "系统时间被往回调时不应永远不刷新")
    }

    func testCacheKeySeparatesConnectionsWithoutStoringTheKey() {
        let a = AIBalanceRefreshPolicy.cacheKey(service: service("https://api.deepseek.com/v1"), key: "sk-secret-1")
        let b = AIBalanceRefreshPolicy.cacheKey(service: service("https://api.deepseek.com/v1/"), key: "sk-secret-1")
        let c = AIBalanceRefreshPolicy.cacheKey(service: service("https://api.deepseek.com/v1"), key: "sk-secret-2")
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertFalse(a.contains("secret"))
    }

    func testErrorMessagesDoNotMasqueradeAsZeroBalance() {
        for error in [AIServiceBalanceError.network, .malformed, .http(500), .http(401)] {
            XCTAssertTrue(error.message.hasPrefix("余额未知"), error.message)
        }
    }

    func testOpenRouterRejectsEmptyDataObjectAndMalformedFieldTypes() {
        let malformedPayloads = [
            #"{"data":{}}"#,
            #"{"data":{"label":"only-label"}}"#,
            #"{"data":{"limit":10,"limit_remaining":"not-a-number"}}"#,
            #"{"data":{"limit":10,"limit_remaining":true}}"#,
            #"{"data":{"limit":10,"is_free_tier":"yes"}}"#,
            #"{"data":{"usage":false}}"#
        ]
        for json in malformedPayloads {
            XCTAssertThrowsError(try AIServiceBalance.decodeOpenRouter(Data(json.utf8)), json)
        }
    }
}
