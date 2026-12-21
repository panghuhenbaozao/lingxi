import XCTest

final class PanelSearchFilterTests: XCTestCase {
    private func clipboardItem(
        _ text: String,
        pinned: Bool = false,
        category: ClipboardCategory? = nil,
        code: String? = nil
    ) -> ClipboardItem {
        ClipboardItem(text: text, isPinned: pinned, category: category, extractedCode: code)
    }

    func testClipboardHistoryFilterAndQuery() {
        let items = [
            clipboardItem("您的验证码是 123456，5 分钟内有效", category: .code, code: "123456"),
            clipboardItem("https://example.com/a?token=abc", category: .url),
            clipboardItem("明天下午三点开会", pinned: true, category: .text),
            clipboardItem("13800138000", category: .phone),
        ]

        let all = PanelSearchFilter.clipboardItems(items, filter: .all, query: "")
        XCTAssertEqual(all.count, 4)

        let codes = PanelSearchFilter.clipboardItems(items, filter: .code, query: "")
        XCTAssertEqual(codes.count, 1)
        XCTAssertEqual(codes.first?.extractedCode, "123456")

        let links = PanelSearchFilter.clipboardItems(items, filter: .link, query: "")
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.category, .url)

        let pinned = PanelSearchFilter.clipboardItems(items, filter: .pinned, query: "")
        XCTAssertEqual(pinned.count, 1)
        XCTAssertEqual(pinned.first?.text, "明天下午三点开会")

        let texts = PanelSearchFilter.clipboardItems(items, filter: .text, query: "")
        XCTAssertEqual(texts.count, 1)

        let phones = PanelSearchFilter.clipboardItems(items, filter: .phone, query: "")
        XCTAssertEqual(phones.count, 1)

        // 关键词命中正文、提取码与分类徽标文本；大小写不敏感。
        XCTAssertEqual(PanelSearchFilter.clipboardItems(items, filter: .all, query: "验证码").count, 1)
        XCTAssertEqual(PanelSearchFilter.clipboardItems(items, filter: .all, query: "123456").count, 1)
        XCTAssertEqual(PanelSearchFilter.clipboardItems(items, filter: .all, query: "EXAMPLE.COM").count, 1)
        XCTAssertEqual(PanelSearchFilter.clipboardItems(items, filter: .all, query: "链接").count, 1)
        XCTAssertTrue(PanelSearchFilter.clipboardItems(items, filter: .all, query: "不存在的词").isEmpty)
        // 关键词与筛选叠加。
        XCTAssertTrue(PanelSearchFilter.clipboardItems(items, filter: .pinned, query: "验证码").isEmpty)
    }

    func testPhraseCategoryAndQuery() {
        let phrases = [
            QuickPhrase(title: "收到马上看", content: "收到，我马上看一下，稍后回复您～", category: "职场"),
            QuickPhrase(title: "放门口", content: "快递/外卖请直接放在门口就好，谢谢师傅辛苦了！", category: "生活"),
            QuickPhrase(title: "哈哈笑死", content: "哈哈哈哈哈哈笑不活了", category: "趣味"),
            QuickPhrase(title: "开会晚回", content: "不好意思正在开会，散会后第一时间联系您。", category: "职场"),
        ]

        XCTAssertEqual(PanelSearchFilter.phraseCategories(phrases), ["职场", "生活", "趣味"])
        XCTAssertEqual(PanelSearchFilter.phrases(phrases, category: nil, query: "").count, 4)
        XCTAssertEqual(PanelSearchFilter.phrases(phrases, category: "职场", query: "").count, 2)
        XCTAssertEqual(PanelSearchFilter.phrases(phrases, category: nil, query: "快递").first?.title, "放门口")
        XCTAssertEqual(PanelSearchFilter.phrases(phrases, category: "职场", query: "开会").first?.title, "开会晚回")
        XCTAssertEqual(PanelSearchFilter.phrases(phrases, category: nil, query: "趣味").count, 1)
        XCTAssertTrue(PanelSearchFilter.phrases(phrases, category: "生活", query: "开会").isEmpty)
    }

    func testCardsDraftsAndEmojiSearch() {
        let card = PersonalFillCard(
            title: "公司收件",
            kind: .workAddress,
            fields: [
                PersonalCardField(label: "收件人", value: "张三"),
                PersonalCardField(label: "地址", value: "北京市朝阳区望京街道"),
            ]
        )
        XCTAssertEqual(PanelSearchFilter.cards([card], query: "").count, 1)
        XCTAssertEqual(PanelSearchFilter.cards([card], query: "望京").count, 1)
        XCTAssertEqual(PanelSearchFilter.cards([card], query: "公司收件").count, 1)
        XCTAssertEqual(PanelSearchFilter.cards([card], query: "收件人").count, 1)
        XCTAssertTrue(PanelSearchFilter.cards([card], query: "不匹配").isEmpty)

        let now = Date()
        let draft = SavedDraftRecord(text: "明天上午十点在三楼会议室讨论版本计划", createdAt: now, updatedAt: now)
        XCTAssertEqual(PanelSearchFilter.drafts([draft], query: "").count, 1)
        XCTAssertEqual(PanelSearchFilter.drafts([draft], query: "会议室").count, 1)
        XCTAssertTrue(PanelSearchFilter.drafts([draft], query: "聚餐").isEmpty)

        XCTAssertTrue(PanelSearchFilter.emojiSymbols(query: "").isEmpty)
        XCTAssertTrue(PanelSearchFilter.emojiSymbols(query: "   ").isEmpty)
        XCTAssertTrue(PanelSearchFilter.emojiSymbols(query: "jiantou").contains("→"))
        XCTAssertTrue(PanelSearchFilter.emojiSymbols(query: "开心").contains("😊"))
        XCTAssertTrue(PanelSearchFilter.emojiSymbols(query: "smile").contains("😊"))
        XCTAssertEqual(PanelSearchFilter.emojiSymbols(query: "happy", limit: 120).count,
                       Set(PanelSearchFilter.emojiSymbols(query: "happy", limit: 120)).count)
        XCTAssertTrue(PanelSearchFilter.emojiSymbols(query: "zzzzzznotfound").isEmpty)
    }
}
