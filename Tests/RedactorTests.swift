import Foundation
import XCTest

final class RedactorTests: XCTestCase {
    func testRedactsBearerTokensAndAPIKeys() {
        let input = "Authorization: Bearer abcdef1234567890 key=sk-ant-1234567890abcdef and AIzaSyD-abcdefghijklmnopqrstuv"
        let output = Redactor.redact(input)
        XCTAssertFalse(output.contains("abcdef1234567890"))
        XCTAssertFalse(output.contains("sk-ant-1234567890abcdef"))
        XCTAssertFalse(output.contains("AIzaSyD-abcdefghijklmnopqrstuv"))
        XCTAssertTrue(output.contains("Bearer <masked:token>"))
        XCTAssertTrue(output.contains("<masked:key>"))
    }

    func testRedactsSensitiveURLQueryParamsAndUserInfo() {
        let url = "https://user:pass123@example.com/v1/chat?model=gemini&key=AIzaSyD1234567890abcdefghij&token=secretToken99"
        let output = Redactor.redactURL(url)
        XCTAssertFalse(output.contains("pass123"))
        XCTAssertFalse(output.contains("AIzaSyD1234567890abcdefghij"))
        XCTAssertFalse(output.contains("secretToken99"))
        XCTAssertTrue(output.contains("model=gemini"))
        XCTAssertTrue(output.contains("<masked:param>"))
    }

    func testRedactsPersonalIdentifiersWhilePreservingRegularText() {
        let sample = "版本 7.1.0 正常日志，联系 13812345678 或身份证 110105199001011234"
        let output = Redactor.redact(sample)
        XCTAssertTrue(output.contains("版本 7.1.0 正常日志"))
        XCTAssertFalse(output.contains("13812345678"))
        XCTAssertFalse(output.contains("110105199001011234"))
        XCTAssertTrue(output.contains("<masked:phone>"))
        XCTAssertTrue(output.contains("<masked:id>"))
    }

    func testRedactsEmailsAndPreservesSurroundingPunctuation() {
        let sample = "联系 alice@example.com，备用 bob.smith+tag@sub.example.co.uk；资源 icon@2x.png 与 user@localhost 保持不变"
        let output = Redactor.redact(sample)
        XCTAssertFalse(output.contains("alice@example.com"))
        XCTAssertFalse(output.contains("bob.smith+tag@sub.example.co.uk"))
        XCTAssertTrue(output.contains("<masked:email>"))
        XCTAssertTrue(output.contains("icon@2x.png"))
        XCTAssertTrue(output.contains("user@localhost"))
        XCTAssertTrue(output.contains("联系 <masked:email>，备用 <masked:email>；"))
    }

    func testEmailRuleDoesNotReMaskPlaceholdersOrBreakOtherRules() {
        let placeholders = "<masked:email> <masked:token> <masked:key> <masked:param> <masked:id> <masked:card> <masked:phone>"
        XCTAssertEqual(Redactor.redact(placeholders), placeholders)

        let mixed = "Authorization: Bearer abcdef1234567890 user alice@example.com key=sk-ant-1234567890abcdef phone 13812345678"
        let output = Redactor.redact(mixed)
        XCTAssertTrue(output.contains("Bearer <masked:token>"))
        XCTAssertTrue(output.contains("<masked:email>"))
        XCTAssertTrue(output.contains("key=<masked:key>"))
        XCTAssertTrue(output.contains("<masked:phone>"))
        XCTAssertFalse(output.contains("alice@example.com"))
    }

    func testEmailRuleDoesNotFlagTypicalLogText() {
        let log = "2026-12-20 00:23:27 [INFO] build v7.1.0 path=/var/log/lingxi/app.log icon@2x.png user@localhost @MainActor root@127.0.0.1 ?email=unknown"
        XCTAssertEqual(Redactor.redact(log), log)
    }

    func testSharedEmailFixtureCases() throws {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/redactor_cases.json")
        let data = try Data(contentsOf: fixtureURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        var expectedEmailTotal = 0
        for testCase in cases {
            let name = try XCTUnwrap(testCase["name"] as? String)
            let input = try XCTUnwrap(testCase["input"] as? String)
            let expected = try XCTUnwrap(testCase["expected"] as? String)
            let output = Redactor.redact(input)
            XCTAssertEqual(output, expected, "fixture case failed: \(name)")
            XCTAssertEqual(Redactor.redact(output), output, "redaction must be idempotent: \(name)")
            let emails = testCase["emails"] as? [String] ?? []
            let notEmails = testCase["not_emails"] as? [String] ?? []
            expectedEmailTotal += emails.count
            XCTAssertGreaterThanOrEqual(output.components(separatedBy: "<masked:email>").count - 1, emails.count, "recall drop in \(name)")
            for email in emails {
                XCTAssertFalse(output.contains(email), "email leaked in \(name): \(email)")
            }
            for token in notEmails {
                XCTAssertTrue(output.contains(token), "false positive in \(name): \(token)")
            }
        }
        XCTAssertGreaterThanOrEqual(expectedEmailTotal, 15)
    }
}
