import XCTest

/// 闲置联想的上文提取：取光标前哪些汉字片段、各给多大权重。
final class IdlePredictionContextTests: XCTestCase {

    private func texts(_ s: String?) -> [String] {
        IdlePredictionContext.keys(fromBeforeCursor: s).map(\.text)
    }

    // MARK: - 基本提取：末尾连续汉字的全部后缀，从长到短

    func testGeneratesAllSuffixesLongestFirst() {
        XCTAssertEqual(texts("你好，今天天气"), ["今天天气", "天天气", "天气", "气"])
    }

    func testShortContextGivesOnlyAvailableSuffixes() {
        XCTAssertEqual(texts("天气"), ["天气", "气"])
        XCTAssertEqual(texts("好"), ["好"])
    }

    func testEmptyOrNilContextGivesNothing() {
        XCTAssertTrue(texts(nil).isEmpty)
        XCTAssertTrue(texts("").isEmpty)
    }

    // MARK: - 遇到非汉字即截断：上一句不该影响下一句

    func testPunctuationCutsTheContext() {
        // 末尾紧跟标点：光标前没有连续汉字，没有可用上文
        XCTAssertTrue(texts("今天天气，").isEmpty, "标点之后是新的一句，不该拿上一句做预测")
        XCTAssertTrue(texts("今天天气。").isEmpty)
        XCTAssertTrue(texts("今天天气！").isEmpty)
    }

    func testPunctuationInTheMiddleOnlyKeepsWhatFollows() {
        XCTAssertEqual(texts("你好，今天"), ["今天", "天"], "只取最后一个标点之后的汉字")
    }

    func testNewlineCutsTheContext() {
        XCTAssertEqual(texts("第一行\n第二行"), ["第二行", "二行", "行"])
        XCTAssertTrue(texts("第一行\n").isEmpty)
    }

    func testWhitespaceAndDigitsCutTheContext() {
        XCTAssertEqual(texts("今天 天气"), ["天气", "气"], "空格视为分隔")
        // 数字本身不是上文，但它**之后**的汉字照常收集——「共3人」的末字「人」是合法的单字上文。
        XCTAssertEqual(texts("共3人"), ["人"])
        XCTAssertEqual(texts("第3天好"), ["天好", "好"], "数字截断后，其后的汉字重新构成上文")
        XCTAssertTrue(texts("2024").isEmpty, "纯数字没有可用上文")
    }

    func testEnglishLettersCutTheContext() {
        XCTAssertEqual(texts("hello天气"), ["天气", "气"])
        XCTAssertTrue(texts("hello").isEmpty)
    }

    // MARK: - 回看上限

    func testNeverLooksBackMoreThanFourCharacters() {
        XCTAssertEqual(texts("一二三四五六七八"), ["五六七八", "六七八", "七八", "八"])
    }

    func testExactlyFourCharactersUsesAllOfThem() {
        XCTAssertEqual(texts("今天天气"), ["今天天气", "天天气", "天气", "气"])
    }

    func testVeryLongTextIsHandledWithoutTruncationErrors() {
        let long = String(repeating: "字", count: 500)
        XCTAssertEqual(texts(long), ["字字字字", "字字字", "字字", "字"])
    }

    // MARK: - 汉字范围

    func testNonBasicPlaneIdeographsAndPunctuationAreNotTreatedAsHan() {
        // 全角标点（U+FF0C「，」）不在 CJK 基本区，应当截断
        XCTAssertTrue(texts(String(repeating: "天", count: 3) + "\u{FF0C}").isEmpty)
        // Emoji 不是汉字
        XCTAssertTrue(texts("😀").isEmpty)
    }

    // MARK: - 权重

    func testWeightsIncreaseWithLengthAndStayInRange() {
        let keys = IdlePredictionContext.keys(fromBeforeCursor: "今天天气")
        XCTAssertEqual(keys.map(\.length), [4, 3, 2, 1])
        XCTAssertEqual(keys.first?.weight, 1.0, "最长片段权重为 1.0")
        for key in keys {
            XCTAssertGreaterThan(key.weight, 0)
            XCTAssertLessThanOrEqual(key.weight, 1.0)
        }
        // 严格递减
        for (a, b) in zip(keys, keys.dropFirst()) {
            XCTAssertGreaterThan(a.weight, b.weight, "越长的片段权重必须越高")
        }
    }

    func testSingleCharacterContextStillGetsMeaningfulWeight() {
        // 回归守卫：曾用指数曲线，单字权重只有 0.05，导致最常见的「只有一两个字上文」情形预测被压没。
        let single = IdlePredictionContext.weight(forLength: 1)
        XCTAssertGreaterThanOrEqual(single, IdlePredictionContext.minimumWeight, "单字上文也必须有可用权重")
        XCTAssertGreaterThanOrEqual(single, 0.5, "单字上文的权重不能低到形同没有")
    }

    func testWeightIsZeroOutsideTheValidRange() {
        XCTAssertEqual(IdlePredictionContext.weight(forLength: 0), 0)
        XCTAssertEqual(IdlePredictionContext.weight(forLength: IdlePredictionContext.maxLookback + 1), 0)
    }

    func testWeightMentionedValuesAreAccurate() {
        // 文档里写明的数值必须与实现一致，否则注释会误导后来者。
        XCTAssertEqual(IdlePredictionContext.weight(forLength: 1), 0.6, accuracy: 1e-9)
        XCTAssertEqual(IdlePredictionContext.weight(forLength: 2), 0.6 + 0.4 / 3, accuracy: 1e-9)
        XCTAssertEqual(IdlePredictionContext.weight(forLength: 3), 0.6 + 0.4 * 2 / 3, accuracy: 1e-9)
        XCTAssertEqual(IdlePredictionContext.weight(forLength: 4), 1.0, accuracy: 1e-9)
    }

    // MARK: - 主片段

    func testPrimaryTextIsTheLongestSuffix() {
        XCTAssertEqual(IdlePredictionContext.primaryText(fromBeforeCursor: "你好，今天天气"), "今天天气")
        XCTAssertNil(IdlePredictionContext.primaryText(fromBeforeCursor: "今天天气，"))
        XCTAssertNil(IdlePredictionContext.primaryText(fromBeforeCursor: nil))
    }

    // MARK: - 结果结构

    func testKeyLengthMatchesItsText() {
        for key in IdlePredictionContext.keys(fromBeforeCursor: "一二三四五") {
            XCTAssertEqual(key.length, key.text.count)
        }
    }

    // MARK: - 整串汉字判定（决定 lastCommittedWord 能否当作上文）

    func testIsEntirelyHanAcceptsOnlyPureHanStrings() {
        XCTAssertTrue(IdlePredictionContext.isEntirelyHan("天气"))
        XCTAssertTrue(IdlePredictionContext.isEntirelyHan("好"))
        // 回归守卫：lastCommittedWord 可能是刚输入的单个标点、字母或数字，绝不能拿去当上文。
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan("，"), "标点不是可用上文")
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan("。"))
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan("a"))
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan("3"))
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan(" "), "空白不是可用上文")
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan(""), "空串没有可用上文")
    }

    func testIsEntirelyHanRejectsMixedStrings() {
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan("今天3"), "混有数字的串不整体当作上文")
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan("a天气"))
        XCTAssertFalse(IdlePredictionContext.isEntirelyHan("天，气"))
    }

    func testIsEntirelyHanAgreesWithContextExtraction() {
        // 两者必须口径一致：提取出的片段一定被判为纯汉字；被截断的字符一定不被接受。
        for key in IdlePredictionContext.keys(fromBeforeCursor: "你好，今天天气") {
            XCTAssertTrue(IdlePredictionContext.isEntirelyHan(key.text))
        }
    }
}
