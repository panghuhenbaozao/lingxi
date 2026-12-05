import XCTest

final class AIErrorPresenterTests: XCTestCase {
    func testPresentsActionableThreePartGuidanceForHTTPErrors() {
        let g402 = AIErrorPresenter.present(AIClientError.httpError(402, "insufficient quota"), serviceName: "DeepSeek")
        XCTAssertTrue(g402.title.contains("402"))
        XCTAssertTrue(g402.reason.contains("DeepSeek"))
        XCTAssertFalse(g402.dataSafetyNote.isEmpty)
        XCTAssertTrue(g402.suggestedAction.contains("备用服务"))

        let g401 = AIErrorPresenter.present(AIClientError.httpError(401, "invalid key"), serviceName: "OpenAI")
        XCTAssertTrue(g401.title.contains("401"))
        XCTAssertTrue(g401.reason.contains("OpenAI"))

        let missingKey = AIErrorPresenter.present(AIClientError.missingAPIKey)
        XCTAssertTrue(missingKey.suggestedAction.contains("助手"))
    }

    func testPresentsCancellationAndNetworkErrorsWithoutLosingSafetyNote() {
        let cancelled = AIErrorPresenter.present(CancellationError(), serviceName: "Gemini")
        XCTAssertTrue(cancelled.title.contains("取消"))
        XCTAssertTrue(cancelled.dataSafetyNote.contains("保留"))

        let timedOut = AIErrorPresenter.present(URLError(.timedOut), serviceName: "Claude")
        XCTAssertTrue(timedOut.reason.contains("Claude"))
        XCTAssertTrue(timedOut.reason.contains("超时"))
    }

    func testRedactsSecretsInServerMessagesAndFormatsSingleString() {
        let leaked = "invalid Bearer sk-secret-abcdef1234567890 on ?api_key=XYZ999"
        let formatted = AIErrorPresenter.format(AIClientError.httpError(401, leaked), serviceName: "OpenAI")
        XCTAssertFalse(formatted.contains("sk-secret"))
        XCTAssertFalse(formatted.contains("XYZ999"))
        XCTAssertTrue(formatted.contains("401"))
        XCTAssertTrue(formatted.contains("OpenAI"))

        struct RawErr: LocalizedError {
            var errorDescription: String? { "Authorization Bearer tok_1234567890abc failed" }
        }
        let fallbackFormatted = AIErrorPresenter.format(RawErr(), serviceName: "Relay")
        XCTAssertFalse(fallbackFormatted.contains("tok_1234567890abc"))
        XCTAssertTrue(fallbackFormatted.contains("<masked:token>"))
    }
}
