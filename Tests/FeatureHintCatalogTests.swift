import XCTest

/// 功能发现的决策规则：什么时候出提示、出哪一条、只出一次。
final class FeatureHintCatalogTests: XCTestCase {

    private func hint(_ id: String) -> FeatureHintCatalog.Hint {
        FeatureHintCatalog.Hint(id, symbol: "•", "提示 \(id)")
    }

    // MARK: - 没有情境就不出提示

    func testNoHintWhenThereIsNoTrigger() {
        XCTAssertNil(FeatureHintCatalog.hint(for: .none, seen: []),
                     "用户还没完成任何可识别的事，不得凭空出提示")
    }

    // MARK: - 情境与提示的相关性

    func testLongSentenceOffersAllFourRelevantHintsInPriorityOrder() {
        // 依次标记已看，观察下一个出来的是谁——验证目录顺序即优先级，且恰好对应这四条。
        var seen: Set<String> = []
        var ids: [String] = []
        for _ in 0..<6 {
            guard let next = FeatureHintCatalog.hint(for: .finishedLongSentence, seen: seen) else { break }
            ids.append(next.id)
            seen.insert(next.id)
        }
        XCTAssertEqual(ids.first, FeatureHintCatalog.HintID.lint, "写完长句首先介绍排版，这是最通用的一条")
        XCTAssertEqual(ids.count, 4, "长句情境恰好四条，出完即止")
        XCTAssertEqual(Set(ids), [
            FeatureHintCatalog.HintID.lint,
            FeatureHintCatalog.HintID.checkPost,
            FeatureHintCatalog.HintID.stealthNote,
            FeatureHintCatalog.HintID.selectionWrap,
        ])
    }

    func testSearchFieldOffersOnlyRedaction() {
        let shown = FeatureHintCatalog.hint(for: .searchOrAddressField, seen: [])
        XCTAssertEqual(shown?.id, FeatureHintCatalog.HintID.redact, "搜索框里只介绍脱敏，不介绍排版/防限流")
        // 该情境唯一的提示看过之后，不再有第二条
        XCTAssertNil(FeatureHintCatalog.hint(for: .searchOrAddressField, seen: [FeatureHintCatalog.HintID.redact]))
    }

    func testEveryDefaultHintIsReachableFromSomeTrigger() {
        // 目录里不允许存在「任何情境都出不来」的死提示。
        let triggers: [FeatureHintCatalog.Trigger] = [.finishedLongSentence, .searchOrAddressField]
        for hint in FeatureHintCatalog.defaultHints {
            let reachable = triggers.contains { FeatureHintCatalog.relevance(of: hint, to: $0) }
            XCTAssertTrue(reachable, "「\(hint.id)」没有任何情境能触发它，应删除或补情境")
        }
    }

    func testSeenHintsAreNeverShownAgain() {
        let all = Set(FeatureHintCatalog.defaultHints.map(\.id))
        for trigger in [FeatureHintCatalog.Trigger.finishedLongSentence, .searchOrAddressField] {
            XCTAssertNil(FeatureHintCatalog.hint(for: trigger, seen: all), "全部看过之后任何情境都不再出提示")
        }
    }

    func testRelevanceIsFalseForNoneTrigger() {
        for hint in FeatureHintCatalog.defaultHints {
            XCTAssertFalse(FeatureHintCatalog.relevance(of: hint, to: .none))
        }
    }

    // MARK: - 目录完整性：承诺给用户的必须是真的

    func testHintIDsAreUnique() {
        let ids = FeatureHintCatalog.defaultHints.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "提示 id 是持久化键，重复会让一条提示覆盖另一条的已看状态")
    }

    func testEveryHintMentionsOnlyOfflineSuffixMacros() {
        // 目录对外承诺「只介绍离线即可用、不需要密钥与完全访问的能力」。
        // 从检测器读取真实结果来核对：用一段前文 + 尾缀探测每个 token，
        // 凡是被提示文案提到的 /xxx 都必须是 offlineMacro（离线宏）。
        var offlineTokens = Set<String>()
        for token in ["/note", "/lint", "/mask", "/trad", "/cleanurl", "/checkpost",
                      "/soft", "/sharp", "/fix", "/en", "/zh", "/eq", "/sum", "/list", "/xhs", "/boss", "/3v", "/tr"] {
            let probe = "这是一段前文 \(token)"
            if let match = InlineAICommandDetector.detect(in: probe), match.offlineMacro != nil {
                offlineTokens.insert(token)
            }
        }
        // 先确认检测器与尾缀格式确实可用，否则下面的断言没有意义。
        XCTAssertTrue(offlineTokens.isSuperset(of: ["/note", "/lint", "/mask", "/checkpost"]),
                      "四个核心离线宏应当能在尾缀模式下被识别，实际识别到：\(offlineTokens)")
        XCTAssertFalse(offlineTokens.contains("/en"), "/en 需要 AI，不应被当成离线宏")

        for hint in FeatureHintCatalog.defaultHints {
            for word in hint.text.split(separator: " ") where word.hasPrefix("/") {
                let token = "/" + word.dropFirst().prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber) })
                XCTAssertTrue(offlineTokens.contains(token),
                              "「\(hint.id)」介绍了 \(token)，但它不是离线宏——会把用户引到需要密钥的功能上")
            }
        }
    }

    func testHintTextIsShortEnoughForTheTransientBar() {
        // 瞬时提示条是单行、会截断；过长的文案用户读不到重点。
        for hint in FeatureHintCatalog.defaultHints {
            XCTAssertLessThanOrEqual(hint.text.count, 34, "「\(hint.id)」文案过长（\(hint.text.count) 字），会被截断")
            XCTAssertFalse(hint.text.isEmpty)
            XCTAssertFalse(hint.symbol.isEmpty)
        }
    }

    // MARK: - 已看记录的持久化

    func testSeenStoreStartsEmptyAndMarksOnce() {
        var store = FeatureHintSeenStore()
        XCTAssertTrue(store.seen.isEmpty)
        XCTAssertFalse(store.seen.contains("a"))
        store.markSeen("a")
        XCTAssertTrue(store.seen.contains("a"))
        // 重复标记不产生重复条目
        store.markSeen("a")
        XCTAssertEqual(store.seenIDs.filter { $0 == "a" }.count, 1)
    }

    func testSeenStoreCacheLoadsOnlyOnceUntilInvalidated() {
        var cache = FeatureHintSeenStoreCache()
        var loadCount = 0

        let first = cache.load {
            loadCount += 1
            return FeatureHintSeenStore()
        }
        let second = cache.load {
            loadCount += 1
            return FeatureHintSeenStore(seenIDs: ["unexpected"], lastShownAt: nil)
        }

        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(first, second)

        cache.invalidate()
        _ = cache.load {
            loadCount += 1
            return FeatureHintSeenStore()
        }
        XCTAssertEqual(loadCount, 2)
    }

    func testSeenStoreCapKeepsTheMostRecentIDs() {
        var store = FeatureHintSeenStore()
        for i in 0..<(FeatureHintSeenStore.maxStoredIDs + 5) {
            store.markSeen("id\(i)")
        }
        XCTAssertEqual(store.seenIDs.count, FeatureHintSeenStore.maxStoredIDs)
        XCTAssertFalse(store.seen.contains("id0"), "超出上限时应淘汰最早的记录")
        XCTAssertTrue(store.seen.contains("id\(FeatureHintSeenStore.maxStoredIDs + 4)"), "应保留最新的记录")
    }

    func testFirstHintHasNoCooldown() {
        let store = FeatureHintSeenStore()
        XCTAssertTrue(store.cooldownElapsed(45), "从未出过提示时不该有冷却")
    }

    func testCooldownBlocksUntilElapsed() {
        var store = FeatureHintSeenStore()
        let base = Date(timeIntervalSince1970: 1_000_000)
        store.markSeen("a", at: base)
        XCTAssertFalse(store.cooldownElapsed(45, now: base.addingTimeInterval(44)),
                       "距上次不足冷却时间时不应再出提示")
        XCTAssertTrue(store.cooldownElapsed(45, now: base.addingTimeInterval(45)))
    }

    func testClockGoingBackwardsDoesNotBlockForever() {
        var store = FeatureHintSeenStore()
        let base = Date(timeIntervalSince1970: 1_000_000)
        store.markSeen("a", at: base)
        XCTAssertTrue(store.cooldownElapsed(45, now: base.addingTimeInterval(-600)),
                      "时钟回拨不得导致永久不再出提示")
    }

    func testSeenStoreRoundTripsThroughJSON() throws {
        var store = FeatureHintSeenStore()
        store.markSeen("hint.lint")
        store.markSeen("hint.mask")
        let data = try JSONEncoder().encode(store)
        let decoded = try JSONDecoder().decode(FeatureHintSeenStore.self, from: data)
        XCTAssertEqual(decoded, store, "已看记录必须能完整往返，否则用户会被反复提示")
    }

    func testDecodingAnOlderFileWithoutFieldsStillWorks() throws {
        // 旧版本写出的文件可能缺少 lastShownAt；解码不得失败。
        let json = #"{"seenIDs":["hint.lint"]}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(FeatureHintSeenStore.self, from: json)
        XCTAssertEqual(decoded.seen, ["hint.lint"])
        XCTAssertNil(decoded.lastShownAt)
        XCTAssertTrue(decoded.cooldownElapsed(45), "没有时间戳时视为无冷却")
    }
}
