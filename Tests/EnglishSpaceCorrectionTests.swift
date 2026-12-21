import Foundation
import XCTest

final class EnglishSpaceCorrectionTests: XCTestCase {
    private var dictionary: [String: String] = [
        "the": "the", "word": "word", "hello": "hello", "apple": "Apple", "this": "this",
        "receive": "receive", "because": "because", "friend": "friend",
        "cant": "cant", "wont": "wont", "ill": "ill", "id": "ID",
    ]

    private func correct(_ typed: String) -> String? {
        EnglishSpaceCorrection.correction(for: typed, exactWord: { self.dictionary[$0] })
    }

    func testKnownMisspellingsAreCorrected() {
        XCTAssertEqual(correct("teh"), "the")
        XCTAssertEqual(correct("recieve"), "receive")
        XCTAssertEqual(correct("becuase"), "because")
        XCTAssertEqual(correct("freind"), "friend")
        XCTAssertEqual(correct("Teh"), "The", "首字母大写保持")
    }

    func testSingleEditTyposAreCorrected() {
        XCTAssertEqual(correct("wrod"), "word")
        XCTAssertEqual(correct("helllo"), "hello")
        XCTAssertEqual(correct("appple"), "apple", "1-Edit 纠错统一输出小写词典词形，不改品牌大小写")
        XCTAssertEqual(correct("thiss"), "this")
    }

    func testRealWordsAndContractionsAreNeverChanged() {
        XCTAssertNil(correct("the"))
        XCTAssertNil(correct("cant"), "cant 是真实单词，不改成 can't")
        XCTAssertNil(correct("wont"))
        XCTAssertNil(correct("ill"))
        XCTAssertNil(correct("id"))
        XCTAssertNil(correct("ok"))
    }

    func testAbbreviationsBrandCamelCaseAndShortWordsAreSafe() {
        XCTAssertNil(correct("iOS"), "驼峰/品牌词不自动改")
        XCTAssertNil(correct("GitHub"))
        XCTAssertNil(correct("api"), "常见缩写即使不在词典也不做 1-Edit 删除")
        XCTAssertNil(correct("ios"))
        XCTAssertNil(correct("PDF"))
        XCTAssertNil(correct("a"))
        XCTAssertNil(correct("github1"), "含数字不是纯英文词")
        XCTAssertNil(correct("recieve!"), "含标点不是整词")
        XCTAssertNil(correct("supercalifragilisticexpi"))
    }

    func testPolicyThresholdsForAsyncCandidates() {
        XCTAssertTrue(CandidateQueryPolicy.shouldComputeT9Async(digitCount: 1, forceSynchronous: false, hasService: true, allowsAsyncComputation: true),
                      "T9 1 键起就交给后台，避免主线程扫大桶")
        XCTAssertFalse(CandidateQueryPolicy.shouldComputeT9Async(digitCount: 3, forceSynchronous: false, hasService: false, allowsAsyncComputation: true))
        XCTAssertFalse(CandidateQueryPolicy.shouldComputeT9Async(digitCount: 3, forceSynchronous: true, hasService: true, allowsAsyncComputation: true))
        XCTAssertFalse(CandidateQueryPolicy.shouldComputeT9Async(digitCount: 3, forceSynchronous: false, hasService: true, allowsAsyncComputation: false),
                       "密码框/无痕不进入异步缓存管线")
        XCTAssertFalse(CandidateQueryPolicy.shouldComputeT9Async(digitCount: 0, forceSynchronous: false, hasService: true, allowsAsyncComputation: true))

        XCTAssertFalse(CandidateQueryPolicy.shouldComputePinyinAsync(length: 7, forceSynchronous: false, hasService: true, allowsAsyncComputation: true))
        XCTAssertTrue(CandidateQueryPolicy.shouldComputePinyinAsync(length: 8, forceSynchronous: false, hasService: true, allowsAsyncComputation: true))
    }

    func testUndoRestoreTargetAndHostDocumentConstraints() {
        var history = KeyboardUndoHistory()
        let doc = UUID()
        history.record(KeyboardUndoEntry(
            operation: .restoreComposing,
            originalText: "teh ",
            currentText: "",
            title: "撤销纠错",
            createdAt: 1000,
            restoreTarget: .aiDraft,
            hostDocumentIdentifier: nil
        ))
        XCTAssertEqual(history.popValid(documentBeforeInput: nil, now: 1001)?.restoreTarget, KeyboardUndoRestoreTarget.aiDraft,
                       "状态机层保留目标上下文，由控制器比较当前缓冲区类型")

        history.record(KeyboardUndoEntry(
            operation: .replaceText,
            originalText: "teh ",
            currentText: "the ",
            title: "撤销纠错",
            createdAt: 1000,
            documentBeforeAfterEdit: "x the ",
            hostDocumentIdentifier: doc
        ))
        XCTAssertEqual(history.popValid(documentBeforeInput: "x the ", now: 1001)?.hostDocumentIdentifier, doc)
        history.record(KeyboardUndoEntry(
            operation: .replaceText,
            originalText: "teh ",
            currentText: "the ",
            title: "撤销纠错",
            createdAt: 1000,
            documentBeforeAfterEdit: "y the ",
            hostDocumentIdentifier: doc
        ))
        XCTAssertEqual(history.popValid(documentBeforeInput: "y the ", now: 1001)?.hostDocumentIdentifier, doc,
                       "documentBeforeInput 后缀匹配在状态机层不变，documentIdentifier 由控制器比对")
    }

    func testCandidateServiceComputesShortT9DigitsOffMainThread() async throws {
        let dbURL = try XCTUnwrap(TestDBHelper.findTestDBURL())
        let lexiconURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("t9-short-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: lexiconURL) }
        let engine = PinyinEngine(databaseURL: dbURL, userLexicon: UserLexicon(databaseURL: lexiconURL))
        let service = CandidateService(engine: engine)
        let settings = LingxiSettings()
        let request = CandidateRequest(raw: "94", scheme: settings.inputScheme, isT9: true, settings: settings, limit: 40)
        let generation = await service.nextGeneration()
        let response = await service.compute(request, generation: generation)
        XCTAssertNotNil(response)
        XCTAssertFalse(response?.candidates.isEmpty ?? true, "T9 短输入 2 键也必须能经 CandidateService 返回候选")
        let sync = engine.queryT9(digits: "94", lockedSyllables: [], settings: settings, limit: 40)
        let asyncWords = Array((response?.candidates ?? []).prefix(10).map(\.word))
        let syncWords = Array(sync.candidates.prefix(10).map(\.word))
        XCTAssertEqual(asyncWords, syncWords, "异步 T9 短输入结果必须与同步引擎一致")
        let cached = await service.cachedResponse(for: request, generation: generation)
        XCTAssertTrue(cached?.fromCache ?? false, "同一请求再次进入应命中缓存")
    }

    func testEnglishAutoCorrectSettingDefaultsOff() throws {
        XCTAssertFalse(LingxiSettings().englishAutoCorrectOnSpace, "默认关闭，不影响现有用户输入习惯")
        var settings = LingxiSettings()
        XCTAssertTrue(AIAutopilotController.writeSettingValue("englishAutoCorrectOnSpace", value: "开", into: &settings))
        XCTAssertTrue(settings.englishAutoCorrectOnSpace)
        let decoded = try JSONDecoder().decode(LingxiSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.englishAutoCorrectOnSpace)
        let legacy = try JSONDecoder().decode(LingxiSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.englishAutoCorrectOnSpace)
    }
}
