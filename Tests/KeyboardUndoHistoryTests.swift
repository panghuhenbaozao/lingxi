import XCTest

/// 后悔键状态机的安全规则：每一次拒绝都必须对应一种「用户或宿主已经改过正文」的真实场景。
final class KeyboardUndoHistoryTests: XCTestCase {

    private func entry(
        _ operation: KeyboardUndoOperation,
        original: String = "",
        current: String = "",
        afterEdit: String? = nil,
        age: TimeInterval = 0
    ) -> KeyboardUndoEntry {
        KeyboardUndoEntry(
            operation: operation,
            originalText: original,
            currentText: current,
            title: "测试",
            createdAt: 1000 - age,
            documentBeforeAfterEdit: afterEdit
        )
    }

    func testExternalDocumentChangeInvalidatesPriorUndoEntry() {
        var history = KeyboardUndoHistory()
        history.record(entry(.removeInserted, current: "相同后缀"))

        history.clearForExternalDocumentChange()

        XCTAssertNil(history.current)
        XCTAssertNil(history.popValid(documentBeforeInput: "新输入框相同后缀", now: 1001))
        XCTAssertFalse(history.wasLastPopRejected)
    }

    // MARK: - 记录规则

    func testRecordRejectsEmptyAndNoOpEntries() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "", current: ""))
        history.record(entry(.replaceText, original: "同一", current: "同一"))
        XCTAssertNil(history.current, "空操作与原样替换不应进入历史")
    }

    func testRecordCapsHistoryAtMaximumEntries() {
        var history = KeyboardUndoHistory()
        for i in 0..<(KeyboardUndoHistory.maximumEntries + 3) {
            history.record(entry(.restoreDeleted, original: "删\(i)", current: "", afterEdit: "x"))
        }
        XCTAssertEqual(history.entries.count, KeyboardUndoHistory.maximumEntries)
        XCTAssertEqual(history.current?.originalText, "删\(KeyboardUndoHistory.maximumEntries + 2)", "应保留最新的条目")
    }

    // MARK: - 纯删除：光标前文本必须与删除完成时完全一致

    func testRestoreDeletedSucceedsWhenDocumentUnchanged() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "你好", current: "", afterEdit: "前文"))
        let popped = history.popValid(documentBeforeInput: "前文", now: 1001)
        XCTAssertEqual(popped?.originalText, "你好")
        XCTAssertNil(history.current, "弹出后历史必须清空")
    }

    func testRestoreDeletedRejectedWhenUserTypedAfterDeleting() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "你好", current: "", afterEdit: "前文"))
        XCTAssertNil(history.popValid(documentBeforeInput: "前文新字", now: 1001), "删除后又打了字，撤销会把旧内容插到错误位置")
        XCTAssertTrue(history.wasLastPopRejected, "有历史但被拒绝应标记为 rejected")
    }

    func testRestoreDeletedRejectedWhenUserMovedCursorToAnotherLine() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "你好", current: "", afterEdit: "第一行"))
        XCTAssertNil(history.popValid(documentBeforeInput: "第二行", now: 1001), "光标已移到别处")
    }

    func testRestoreDeletedRejectedWithoutAfterEditSnapshot() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "你好", current: "", afterEdit: nil))
        XCTAssertNil(history.popValid(documentBeforeInput: "任意", now: 1001), "没有快照就无法证明正文未变，必须拒绝")
    }

    func testRestoreDeletedSurvivesTruncationDrift() {
        // 回归守卫：曾用「全等」校验。documentContextBeforeInput 是系统截断后的有限文本，
        // 截断点向前多露出几个字时正文其实没变，全等却会误拒。
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "你好", current: "", afterEdit: "前文"))
        XCTAssertEqual(
            history.popValid(documentBeforeInput: "更早的内容前文", now: 1001)?.originalText,
            "你好",
            "快照仍是当前文本的结尾，说明删除点之后没有被改动，应当允许撤销"
        )
    }

    func testRestoreDeletedAtLineStartIsUndoable() {
        // 删到行首：快照为空串。空串是任何字符串的后缀，必须要求当前文本同样为空，否则校验形同虚设。
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "开头", current: "", afterEdit: ""))
        XCTAssertEqual(history.popValid(documentBeforeInput: "", now: 1001)?.originalText, "开头", "删到行首也必须能撤回")
    }

    func testRestoreDeletedAtLineStartRejectedWhenTextNowExists() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "开头", current: "", afterEdit: ""))
        XCTAssertNil(history.popValid(documentBeforeInput: "后来打的字", now: 1001),
                     "行首删除后已有新内容，空快照不得被当成匹配而放行")
    }

    // MARK: - 替换：上屏内容必须仍紧邻光标

    func testReplaceTextSucceedsWhenReplacementStillBeforeCursor() {
        var history = KeyboardUndoHistory()
        history.record(entry(.replaceText, original: "原文", current: "改写后", afterEdit: "前文改写后"))
        XCTAssertEqual(history.popValid(documentBeforeInput: "前文改写后", now: 1001)?.originalText, "原文")
    }

    func testReplaceTextRejectedWhenReplacementNoLongerBeforeCursor() {
        var history = KeyboardUndoHistory()
        history.record(entry(.replaceText, original: "原文", current: "改写后", afterEdit: "改写后"))
        XCTAssertNil(history.popValid(documentBeforeInput: "改写后又被改了", now: 1001), "改写结果已被后续编辑覆盖")
    }

    // MARK: - 撤销插入

    func testRemoveInsertedSucceedsWhenInsertedTextStillBeforeCursor() {
        var history = KeyboardUndoHistory()
        history.record(entry(.removeInserted, original: "", current: "粘贴内容", afterEdit: "前文粘贴内容"))
        XCTAssertEqual(history.popValid(documentBeforeInput: "前文粘贴内容", now: 1001)?.currentText, "粘贴内容")
    }

    func testRemoveInsertedRejectedWhenCursorMovedAway() {
        var history = KeyboardUndoHistory()
        history.record(entry(.removeInserted, original: "", current: "粘贴内容", afterEdit: "粘贴内容"))
        XCTAssertNil(history.popValid(documentBeforeInput: "别处", now: 1001))
    }

    // MARK: - 草稿恢复：不涉及宿主正文，总是允许

    func testRestoreComposingAlwaysValidWithinWindow() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreComposing, original: "nihao", current: ""))
        XCTAssertEqual(history.popValid(documentBeforeInput: nil, now: 1001)?.originalText, "nihao", "草稿从未进宿主，不需要校验正文")
    }

    // MARK: - 有效期

    func testExpiredEntryIsRejected() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreComposing, original: "nihao", current: "", age: KeyboardUndoHistory.validityWindow + 1))
        XCTAssertNil(history.popValid(documentBeforeInput: nil, now: 1000))
        XCTAssertTrue(history.wasLastPopRejected)
    }

    // MARK: - 区分「没东西可撤」与「想撤但被拒绝」

    func testEmptyHistoryIsNotReportedAsRejected() {
        var history = KeyboardUndoHistory()
        XCTAssertNil(history.popValid(documentBeforeInput: "", now: 1000))
        XCTAssertFalse(history.wasLastPopRejected, "空历史弹出不应提示「内容已变化」")
    }

    func testRemoveAllReportsWhetherAnythingWasCleared() {
        var history = KeyboardUndoHistory()
        XCTAssertFalse(history.removeAll(), "空历史清空应返回 false，调用方可跳过刷新")
        history.record(entry(.restoreComposing, original: "x", current: ""))
        XCTAssertTrue(history.removeAll())
    }

    func testRemoveAllClearsRejectedFlag() {
        var history = KeyboardUndoHistory()
        history.record(entry(.restoreDeleted, original: "x", current: "", afterEdit: "a"))
        _ = history.popValid(documentBeforeInput: "b", now: 1000)
        XCTAssertTrue(history.wasLastPopRejected)
        _ = history.removeAll()
        XCTAssertFalse(history.wasLastPopRejected)
    }
}
