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
}
