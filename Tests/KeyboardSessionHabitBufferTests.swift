import XCTest

final class KeyboardSessionHabitBufferTests: XCTestCase {
    func testRecordsCommittedTextFeaturesAndAutoFlushThreshold() {
        var buffer = KeyboardSessionHabitBuffer()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        buffer.recordCommittedText("hi😊()", at: t0)
        XCTAssertEqual(buffer.startedAt, t0)
        XCTAssertEqual(buffer.committedChars, 5)
        XCTAssertEqual(buffer.committedWords, 1)
        XCTAssertEqual(buffer.englishMixWords, 1)
        XCTAssertEqual(buffer.emojiPickCount, 1)
        XCTAssertEqual(buffer.bracketPairCount, 1)
        XCTAssertFalse(buffer.shouldAutoFlush)

        buffer.recordCommittedText("2026年", at: t0.addingTimeInterval(2))
        XCTAssertEqual(buffer.digitMixCount, 1)
        XCTAssertEqual(buffer.committedChars, 10)
        XCTAssertTrue(buffer.shouldAutoFlush)
    }

    func testBuildFlushPayloadsClampsDurationAndResetClearsState() {
        var buffer = KeyboardSessionHabitBuffer()
        var settings = LingxiSettings()
        settings.traditionalChineseEnabled = true
        settings.inputScheme = .xiaohe
        settings.layoutMode = .qwerty26

        XCTAssertNil(buffer.buildFlushPayloads(settings: settings, isSearchField: false))

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        buffer.recordCommittedText("测试词组", at: start)
        buffer.recordConfusions(["zh_z": 2, "an_ang": 5, "zero": 0])
        buffer.deleteCount = 3
        buffer.undoLearnCount = 1
        buffer.glideWords = 2
        buffer.typoCorrectedCount = 1
        buffer.longDraftCount = 1
        buffer.vModeCount = 2

        let payloads = buffer.buildFlushPayloads(
            settings: settings,
            isSearchField: true,
            now: start.addingTimeInterval(999)
        )
        XCTAssertNotNil(payloads)
        XCTAssertEqual(payloads?.observation.fuzzyConfusionKey, "an_ang")
        XCTAssertEqual(payloads?.observation.fieldKind, "search")
        XCTAssertEqual(payloads?.observation.traditionalCount, 4)
        XCTAssertEqual(payloads?.event.durationSeconds, 300)
        XCTAssertEqual(payloads?.event.schemeID, InputScheme.xiaohe.rawValue)
        XCTAssertEqual(payloads?.event.confusionCounts, ["zh_z": 2, "an_ang": 5])

        buffer.reset()
        XCTAssertEqual(buffer, KeyboardSessionHabitBuffer())
    }
}
