import XCTest

final class FlagshipLaunchPresentationPolicyTests: XCTestCase {
    private func request(_ id: String, text: String) -> FlagshipLaunch.Request {
        FlagshipLaunch.Request(id: UUID(uuidString: id)!, intentRaw: AssistantIntent.reply.rawValue, text: text)
    }

    func testNoRequestDoesNotPresent() {
        XCTAssertNil(FlagshipLaunchPresentationPolicy.requestToPresent(pending: nil, blockers: []))
    }

    func testEveryPresentationTypeKeepsPendingRequestAvailable() {
        let pending = request("00000000-0000-0000-0000-000000000001", text: "task")
        for blocker in FlagshipLaunchPresentationPolicy.Blocker.allCases {
            XCTAssertNil(FlagshipLaunchPresentationPolicy.requestToPresent(
                pending: pending,
                blockers: [blocker]
            ), "\(blocker) must defer presentation")
            XCTAssertEqual(FlagshipLaunchPresentationPolicy.requestToPresent(
                pending: pending,
                blockers: []
            ), pending)
        }
    }

    func testAnyRemainingBlockerPreventsPresentation() {
        let pending = request("00000000-0000-0000-0000-000000000001", text: "task")
        var blockers = Set(FlagshipLaunchPresentationPolicy.Blocker.allCases)
        for blocker in FlagshipLaunchPresentationPolicy.Blocker.allCases {
            XCTAssertNil(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: blockers))
            blockers.remove(blocker)
        }
        XCTAssertEqual(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: blockers), pending)
    }

    func testRetryRechecksNewBlockerRatherThanReusingPreviousDecision() {
        let pending = request("00000000-0000-0000-0000-000000000001", text: "task")
        var blockers: Set<FlagshipLaunchPresentationPolicy.Blocker> = [.importer]
        XCTAssertNil(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: blockers))
        blockers.remove(.importer)
        blockers.insert(.rootModal)
        XCTAssertNil(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: blockers))
        blockers.remove(.rootModal)
        XCTAssertEqual(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: blockers), pending)
    }

    func testTransitionStillBlocksAfterPresentationBindingIsCleared() {
        let pending = request("00000000-0000-0000-0000-000000000001", text: "task")
        XCTAssertNil(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: [.presentationTransition]))
        XCTAssertEqual(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: []), pending)
    }

    func testDismissalOfOldRequestCannotClearNewRequest() {
        let pending = request("00000000-0000-0000-0000-000000000002", text: "new")
        XCTAssertFalse(FlagshipLaunchPresentationPolicy.shouldClearPending(
            pendingID: pending.id,
            presentedID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        ))
        XCTAssertTrue(FlagshipLaunchPresentationPolicy.shouldClearPending(pendingID: pending.id, presentedID: pending.id))
    }

    func testClearedRequestCannotBeClearedAgain() {
        XCTAssertFalse(FlagshipLaunchPresentationPolicy.shouldClearPending(
            pendingID: nil,
            presentedID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        ))
    }

    func testPresentedSnapshotSurvivesReplacementOfPendingRequest() throws {
        var pending: FlagshipLaunch.Request? = request("00000000-0000-0000-0000-000000000001", text: "original")
        let presented = try XCTUnwrap(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: []))
        pending = request("00000000-0000-0000-0000-000000000002", text: "replacement")
        if FlagshipLaunchPresentationPolicy.shouldClearPending(pendingID: pending?.id, presentedID: presented.id) {
            pending = nil
        }
        XCTAssertEqual(presented.text, "original")
        XCTAssertEqual(pending?.text, "replacement")
        XCTAssertNil(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: [.assistantSheet]))
        XCTAssertEqual(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: [])?.text, "replacement")
    }

    func testCurrentRequestIsNotSelectedAgainWhileItsSheetIsPresented() {
        let pending = request("00000000-0000-0000-0000-000000000003", text: "task")
        XCTAssertEqual(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: []), pending)
        XCTAssertNil(FlagshipLaunchPresentationPolicy.requestToPresent(pending: pending, blockers: [.assistantSheet]))
    }
}
