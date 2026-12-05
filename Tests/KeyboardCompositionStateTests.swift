import XCTest

final class KeyboardCompositionStateTests: XCTestCase {
    func testClearComposingResetsTransientBuffersPreservingModeAndQuotes() {
        var state = KeyboardCompositionState()
        state.isEnglishMode = true
        state.shiftState = .capsLocked
        state.openDoubleQuote = true
        state.rawComposing = "nihao"
        state.englishComposing = "hello"
        state.lockedT9Syllables = ["ni"]
        state.t9LeftSyllables = ["ni", "mi"]
        state.editingSyllableIndex = 0
        state.currentCorrectedHint = "nihao"
        state.currentCandidates = [
            PinyinCandidate(word: "你好", py: "ni'hao", lp: -1.0, consumed: 5, isExact: true, source: .dictionary)
        ]
        state.isCandidatesExpanded = true
        state.hasActiveMarkedText = true
        state.activeMarkedTextLength = 5
        state.wubiEmptyCode = true
        state.wubiDisplayBuffer = "wqvb"
        state.uModeDisplayBuffer = "u·shui"
        state.isLastInputFromGlide = true

        XCTAssertTrue(state.isComposing)
        state.clearComposing()

        XCTAssertFalse(state.isComposing)
        XCTAssertEqual(state.rawComposing, "")
        XCTAssertEqual(state.englishComposing, "")
        XCTAssertTrue(state.lockedT9Syllables.isEmpty)
        XCTAssertTrue(state.t9LeftSyllables.isEmpty)
        XCTAssertNil(state.editingSyllableIndex)
        XCTAssertNil(state.currentCorrectedHint)
        XCTAssertTrue(state.currentCandidates.isEmpty)
        XCTAssertFalse(state.isCandidatesExpanded)
        XCTAssertFalse(state.hasActiveMarkedText)
        XCTAssertEqual(state.activeMarkedTextLength, 0)
        XCTAssertFalse(state.wubiEmptyCode)
        XCTAssertNil(state.wubiDisplayBuffer)
        XCTAssertNil(state.uModeDisplayBuffer)
        XCTAssertFalse(state.isLastInputFromGlide)

        XCTAssertTrue(state.isEnglishMode)
        XCTAssertEqual(state.shiftState, .capsLocked)
        XCTAssertTrue(state.openDoubleQuote)
    }

    func testSelectionUndoRecordExpirationWindow() {
        let base: TimeInterval = 1000.0
        let record = SelectionUndoRecord(
            committedText: "灵犀",
            rawComposing: "lingxi",
            prevLastCommittedWord: nil,
            inTranslateBuffer: false,
            learnRecord: nil,
            extraLearnRecord: nil,
            createdAt: base
        )
        XCTAssertFalse(record.isExpired(at: base + 5.9))
        XCTAssertFalse(record.isExpired(at: base + SelectionUndoRecord.validityWindow))
        XCTAssertTrue(record.isExpired(at: base + SelectionUndoRecord.validityWindow + 0.01))
    }

    func testChineseQuotePairingTogglesAndShiftState() {
        var state = KeyboardCompositionState()
        XCTAssertEqual(state.shiftState, .lowercase)
        state.shiftState = .shifted
        XCTAssertEqual(state.shiftState, .shifted)

        XCTAssertEqual(state.toggleDoubleQuote(), "“")
        XCTAssertEqual(state.toggleDoubleQuote(), "”")
        XCTAssertEqual(state.toggleSingleQuote(), "‘")
        XCTAssertEqual(state.toggleSingleQuote(), "’")
    }
}
