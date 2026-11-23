import XCTest

/// Scripted stand-in for RimeEngine. No mocking framework, by D2.
private final class StubEngine: InputEngine {
    var replies: [EngineState?] = []
    private(set) var clearCount = 0
    private(set) var received: [Int32] = []
    private(set) var asciiMode = false
    private(set) var selectedPageIndexes: [Int] = []
    private(set) var deletedPageIndexes: [Int] = []

    func process(keysym: Int32, modifiers: Int32) -> EngineState? {
        received.append(keysym)
        return replies.isEmpty ? nil : replies.removeFirst()
    }

    func selectCandidate(onPageIndex index: Int) -> EngineState? {
        selectedPageIndexes.append(index)
        return replies.isEmpty ? nil : replies.removeFirst()
    }

    func deleteCandidate(onPageIndex index: Int) -> EngineState? {
        deletedPageIndexes.append(index)
        return replies.isEmpty ? nil : replies.removeFirst()
    }

    func clear() {
        clearCount += 1
    }

    func commitComposition() -> EngineState? {
        replies.isEmpty ? nil : replies.removeFirst()
    }

    func setAsciiMode(_ enabled: Bool) {
        asciiMode = enabled
    }
}

private func composing(_ text: String, cursor: Int? = nil) -> EngineState {
    var state = EngineState.idle
    state.composition = Composition(text: text, cursor: cursor ?? text.utf16.count)
    return state
}

private func key(_ keysym: Int32) -> RimeKey {
    RimeKey(keysym: keysym, mask: 0)
}

private func committing(_ text: String) -> EngineState {
    var state = EngineState.idle
    state.commitText = text
    return state
}

final class InputSessionTests: XCTestCase {
    func testKeyTheEngineIgnoresIsLeftToTheHostApp() {
        let engine = StubEngine()
        let session = InputSession(engine: engine)

        XCTAssertNil(session.handle(key(0x41)))
        XCTAssertFalse(session.isComposing)
    }

    func testCompositionIsReportedAndRemembered() {
        let engine = StubEngine()
        engine.replies = [composing("ni")]
        let session = InputSession(engine: engine)

        let state = session.handle(key(0x6E))
        XCTAssertEqual(state?.composition, Composition(text: "ni", cursor: 2))
        XCTAssertNil(state?.commitText)
        XCTAssertTrue(session.isComposing)
    }

    func testCommitEndsTheComposition() {
        let engine = StubEngine()
        engine.replies = [composing("nihao"), committing("你好")]
        let session = InputSession(engine: engine)

        _ = session.handle(key(0x6E))
        let state = session.handle(key(0x20))
        XCTAssertEqual(state?.commitText, "你好")
        XCTAssertNil(state?.composition, "marked text must be erased once it is committed")
        XCTAssertFalse(session.isComposing)
    }

    func testResetWhileComposingClearsTheEngine() {
        let engine = StubEngine()
        engine.replies = [composing("ni")]
        let session = InputSession(engine: engine)
        _ = session.handle(key(0x6E))

        let state = session.reset()
        XCTAssertEqual(engine.clearCount, 1)
        XCTAssertEqual(state, .idle, "the client still has to be told to erase")
        XCTAssertFalse(session.isComposing)
    }

    func testResetWhileIdleDoesNothing() {
        let engine = StubEngine()
        let session = InputSession(engine: engine)

        XCTAssertNil(session.reset())
        XCTAssertEqual(engine.clearCount, 0)
    }

    func testComposeCommitsWithReturnWhileComposing() {
        let engine = StubEngine()
        engine.replies = [composing("nihao"), committing("nihao")]
        let session = InputSession(engine: engine)
        _ = session.handle(key(0x6E))

        let state = session.commitWithReturn()
        XCTAssertEqual(state?.commitText, "nihao")
        XCTAssertNil(state?.composition, "marked text must be gone once committed")
        XCTAssertFalse(session.isComposing)
    }

    func testCommitWithReturnWhileIdleDoesNothing() {
        let engine = StubEngine()
        let session = InputSession(engine: engine)

        XCTAssertNil(session.commitWithReturn())
        XCTAssertFalse(session.isComposing)
    }

    func testCommitWithReturnUsesReturnKey() {
        let engine = StubEngine()
        engine.replies = [composing("nihao"), committing("nihao")]
        let session = InputSession(engine: engine)
        _ = session.handle(key(0x6E))

        let state = session.commitWithReturn()
        XCTAssertEqual(state?.commitText, "nihao")
        XCTAssertEqual(engine.received, [0x6E, 0xFF0D])
        XCTAssertFalse(session.isComposing)
    }

    // MARK: - Manual weights (M8, D25)

    private func weightedSettings(_ rules: [WeightRule]) -> UserSettings {
        UserSettings(spellerRules: [], asciiPhrases: [], weightedCandidates: rules)
    }

    private func paging(_ input: String, _ candidates: [String],
                        highlighted: Int = 0, page: Int = 0) -> EngineState {
        var state = composing(input)
        state.candidates = candidates.map { Candidate(text: $0, comment: nil) }
        state.highlightedIndex = highlighted
        state.page = EngineState.Page(index: page, hasPrev: page > 0, hasNext: true)
        return state
    }

    func testWeightedCandidateIsBoostedToTheFront() {
        let engine = StubEngine()
        engine.replies = [paging("cizu", ["次序", "词组", "词库"])]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "cizu", candidate: "词组")])
        })

        let state = session.handle(key(0x75))  // "u", the last key of "cizu"
        XCTAssertEqual(state?.candidates.map(\.text), ["词组", "次序", "词库"])
        XCTAssertEqual(state?.highlightedIndex, 0)
    }

    func testSpaceCommitsTheBoostedCandidateThroughTheEngineIndex() {
        let engine = StubEngine()
        engine.replies = [paging("cizu", ["次序", "词组", "词库"]), committing("词组")]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "cizu", candidate: "词组")])
        })
        _ = session.handle(key(0x75))

        let state = session.handle(key(0x20))
        XCTAssertEqual(engine.selectedPageIndexes, [1], "display front maps back to engine index 1")
        XCTAssertEqual(engine.received, [0x75], "space must not reach process_key")
        XCTAssertEqual(state?.commitText, "词组")
        XCTAssertFalse(session.isComposing)
    }

    func testDigitsSelectTheDisplayedCandidate() {
        let engine = StubEngine()
        engine.replies = [paging("cizu", ["次序", "词组", "词库"]), committing("次序")]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "cizu", candidate: "词组")])
        })
        _ = session.handle(key(0x75))

        _ = session.handle(key(0x32))  // "2" is 次序 after the boost
        XCTAssertEqual(engine.selectedPageIndexes, [0])
    }

    func testWithoutWeightsSelectionGoesThroughTheEngine() {
        let engine = StubEngine()
        engine.replies = [paging("cizu", ["次序", "词组"]), committing("次序")]
        let session = InputSession(engine: engine, settings: { self.weightedSettings([]) })
        _ = session.handle(key(0x75))

        _ = session.handle(key(0x20))
        XCTAssertTrue(engine.selectedPageIndexes.isEmpty)
        XCTAssertEqual(engine.received, [0x75, 0x20])
    }

    func testWeightedCandidateTheEngineCannotProduceIsInserted() {
        let engine = StubEngine()
        engine.replies = [paging("schematics", ["赛车马蹄才是", "赛车马蹄", "是"])]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "schematics", candidate: "schematics")])
        })

        let state = session.handle(key(0x73))
        XCTAssertEqual(state?.candidates.map(\.text),
                       ["schematics", "赛车马蹄才是", "赛车马蹄", "是"])
        XCTAssertEqual(state?.highlightedIndex, 0)
    }

    func testSpaceCommitsTheInsertedCandidateWithoutTheEngine() {
        let engine = StubEngine()
        engine.replies = [paging("schematics", ["赛车马蹄才是", "是"])]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "schematics", candidate: "schematics")])
        })
        _ = session.handle(key(0x73))

        let state = session.handle(key(0x20))
        XCTAssertEqual(state?.commitText, "schematics")
        XCTAssertNil(state?.composition, "marked text must be erased once it is committed")
        XCTAssertTrue(state?.candidates.isEmpty ?? false)
        XCTAssertEqual(engine.clearCount, 1, "the composition librime still holds has to go")
        XCTAssertTrue(engine.selectedPageIndexes.isEmpty)
        XCTAssertEqual(engine.received, [0x73], "space must not reach process_key")
        XCTAssertFalse(session.isComposing)
    }

    func testDigitPastTheInsertedCandidateStillReachesTheEngine() {
        let engine = StubEngine()
        engine.replies = [paging("schematics", ["赛车马蹄才是", "是"]), committing("是")]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "schematics", candidate: "schematics")])
        })
        _ = session.handle(key(0x73))

        _ = session.handle(key(0x33))  // "3" is the engine's second candidate after the insert
        XCTAssertEqual(engine.selectedPageIndexes, [1])
    }

    func testNothingIsInsertedPastTheFirstPage() {
        let engine = StubEngine()
        engine.replies = [paging("schematics", ["赛车马蹄才是", "是"], page: 1)]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "schematics", candidate: "schematics")])
        })

        let state = session.handle(key(0x73))
        XCTAssertEqual(state?.candidates.map(\.text), ["赛车马蹄才是", "是"])
    }

    func testHighlightMovesOverTheRearrangedPageAndSpaceFollowsIt() {
        let engine = StubEngine()
        engine.replies = [paging("schematics", ["赛车马蹄才是", "是"]), committing("赛车马蹄才是")]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "schematics", candidate: "schematics")])
        })
        _ = session.handle(key(0x73))

        let moved = session.handle(key(0xFF54))  // right, i.e. next candidate
        XCTAssertEqual(moved?.highlightedIndex, 1)
        XCTAssertEqual(moved?.candidates.map(\.text), ["schematics", "赛车马蹄才是", "是"])
        XCTAssertEqual(engine.received, [0x73], "the highlight is HAL's while the page is rearranged")

        let state = session.handle(key(0x20))
        XCTAssertEqual(engine.selectedPageIndexes, [0], "space commits what is highlighted")
        XCTAssertEqual(state?.commitText, "赛车马蹄才是")
    }

    func testHighlightStopsAtBothEndsOfTheRearrangedPage() {
        let engine = StubEngine()
        engine.replies = [paging("schematics", ["赛车马蹄才是"])]
        let session = InputSession(engine: engine, settings: {
            self.weightedSettings([WeightRule(input: "schematics", candidate: "schematics")])
        })
        _ = session.handle(key(0x73))

        XCTAssertEqual(session.handle(key(0xFF52))?.highlightedIndex, 0, "already at the front")
        XCTAssertEqual(session.handle(key(0xFF54))?.highlightedIndex, 1)
        XCTAssertEqual(session.handle(key(0xFF54))?.highlightedIndex, 1, "already at the end")
        XCTAssertEqual(engine.received, [0x73])
    }

    // MARK: - Removing a candidate (D29)

    private let removeKey = RimeKey(keysym: 0xFF08, mask: 1 | 1 << 26)
    private let shiftBackSpace = RimeKey(keysym: 0xFF08, mask: 1)

    /// The removed-word list in memory, so these tests never touch RemovedWords.json.
    private final class RemovedList {
        var words: [String]
        init(_ words: [String] = []) { self.words = words }
    }

    private func session(_ engine: StubEngine, removed: RemovedList,
                         weights: [WeightRule] = []) -> InputSession {
        InputSession(engine: engine, settings: { self.weightedSettings(weights) },
                     removedWords: { removed.words }, removeWord: { removed.words.append($0) })
    }

    func testRemoveKeyRemovesTheEngineHighlight() {
        let engine = StubEngine()
        let removed = RemovedList()
        // librime forgets what it learned, but the word is still in its dictionary.
        engine.replies = [paging("haigou", ["海狗", "还够", "海沟"], highlighted: 1),
                          paging("haigou", ["海狗", "还够", "海沟"])]
        let session = session(engine, removed: removed)
        _ = session.handle(key(0x75))

        let state = session.handle(removeKey)
        XCTAssertEqual(removed.words, ["还够"])
        XCTAssertEqual(engine.deletedPageIndexes, [1])
        XCTAssertEqual(engine.received, [0x75], "⌘⇧⌫ must not reach process_key while composing")
        XCTAssertEqual(state?.candidates.map(\.text), ["海狗", "海沟"])
        XCTAssertTrue(session.isComposing)
    }

    /// The renderer animates the removed word out of the page as it was shown, once.
    func testRemovalCarriesThePageAsShown() {
        let engine = StubEngine()
        let removed = RemovedList()
        engine.replies = [paging("haigou", ["海狗", "还够", "海沟"], highlighted: 1),
                          paging("haigou", ["海狗", "还够", "海沟"])]
        let session = session(engine, removed: removed)
        _ = session.handle(key(0x75))

        let removal = session.handle(removeKey)?.removal
        XCTAssertEqual(removal?.candidates.map(\.text), ["海狗", "还够", "海沟"])
        XCTAssertEqual(removal?.index, 1)
        XCTAssertNil(session.handle(key(0xFF54))?.removal, "moving the highlight replays nothing")
    }

    func testRemovingTwiceFromAnUnchangedPageReplaysTheAnimation() {
        let engine = StubEngine()
        let removed = RemovedList()
        engine.replies = [paging("wsmw", ["无双铭文"]), paging("wsmw", ["无双铭文"]),
                          paging("wsmw", ["无双铭文"])]
        let session = session(engine, removed: removed)
        _ = session.handle(key(0x77))

        let first = session.handle(removeKey)?.removal
        let second = session.handle(removeKey)?.removal
        XCTAssertNotNil(first)
        XCTAssertNotEqual(first, second)
    }

    func testShiftBackSpaceWhileComposingIsAPlainBackSpace() {
        let engine = StubEngine()
        let removed = RemovedList()
        engine.replies = [paging("le", ["了", "勒"]), paging("l", ["了", "啦"])]
        let session = session(engine, removed: removed)
        _ = session.handle(key(0x6C))

        let state = session.handle(shiftBackSpace)
        XCTAssertEqual(engine.received, [0x6C, 0xFF08])
        XCTAssertTrue(removed.words.isEmpty)
        XCTAssertTrue(engine.deletedPageIndexes.isEmpty)
        XCTAssertNil(state?.removal)
    }

    func testIdleRemoveKeyIsTheHostApps() {
        let engine = StubEngine()
        let removed = RemovedList()
        let session = session(engine, removed: removed)

        XCTAssertNil(session.handle(removeKey))
        XCTAssertTrue(engine.received.isEmpty)
        XCTAssertTrue(removed.words.isEmpty)
    }

    func testOtherCommandKeysWhileComposingAreTheHostApps() {
        let engine = StubEngine()
        engine.replies = [paging("le", ["了", "勒"])]
        let session = session(engine, removed: RemovedList())
        _ = session.handle(key(0x6C))

        XCTAssertNil(session.handle(RimeKey(keysym: 0xFF08, mask: 1 << 26)))
        XCTAssertEqual(engine.received, [0x6C])
    }

    func testRemoveKeyOnARearrangedPageRemovesWhatIsHighlighted() {
        let engine = StubEngine()
        let removed = RemovedList()
        engine.replies = [paging("cizu", ["次序", "词组", "词库"]), paging("cizu", ["次序", "词组", "词库"])]
        let session = session(engine, removed: removed,
                              weights: [WeightRule(input: "cizu", candidate: "词组")])
        _ = session.handle(key(0x75))
        _ = session.handle(key(0xFF54))  // highlight 次序, displayed second

        let state = session.handle(removeKey)
        XCTAssertEqual(engine.deletedPageIndexes, [0], "displayed slot 1 is engine index 0")
        XCTAssertEqual(removed.words, ["次序"])
        XCTAssertEqual(state?.candidates.map(\.text), ["词组", "词库"])
        XCTAssertEqual(state?.removal?.candidates.map(\.text), ["词组", "次序", "词库"],
                       "the ghost is laid out in display order")
        XCTAssertEqual(state?.removal?.index, 1)
    }

    func testRemoveKeyOnAnInsertedCandidateRemovesNothing() {
        let engine = StubEngine()
        let removed = RemovedList()
        engine.replies = [paging("schematics", ["赛车马蹄才是", "是"])]
        let session = session(engine, removed: removed,
                              weights: [WeightRule(input: "schematics", candidate: "schematics")])
        _ = session.handle(key(0x73))

        let state = session.handle(removeKey)
        XCTAssertTrue(removed.words.isEmpty)
        XCTAssertTrue(engine.deletedPageIndexes.isEmpty)
        XCTAssertEqual(state?.candidates.first?.text, "schematics")
        XCTAssertNil(state?.removal, "nothing went, so nothing animates")
    }

    func testIdleShiftBackSpaceStillReachesTheEngine() {
        let engine = StubEngine()
        let removed = RemovedList()
        let session = session(engine, removed: removed)

        XCTAssertNil(session.handle(shiftBackSpace))
        XCTAssertEqual(engine.received, [0xFF08])
        XCTAssertTrue(engine.deletedPageIndexes.isEmpty)
        XCTAssertTrue(removed.words.isEmpty)
    }

    func testRemovedWordsNeverReachThePageAndSelectionFollowsTheDisplay() {
        let engine = StubEngine()
        engine.replies = [paging("wsmw", ["无双铭文", "为什么我不能", "为什么我会"]),
                          committing("为什么我不能")]
        let session = session(engine, removed: RemovedList(["无双铭文"]))

        let state = session.handle(key(0x77))
        XCTAssertEqual(state?.candidates.map(\.text), ["为什么我不能", "为什么我会"])
        _ = session.handle(key(0x20))
        XCTAssertEqual(engine.selectedPageIndexes, [1])
    }

    func testAPageOfOnlyRemovedWordsStaysAsItIs() {
        let engine = StubEngine()
        engine.replies = [paging("wsmw", ["无双铭文"])]
        let session = session(engine, removed: RemovedList(["无双铭文"]))

        XCTAssertEqual(session.handle(key(0x77))?.candidates.map(\.text), ["无双铭文"])
    }
}

final class WeightTableProcessorTests: XCTestCase {
    private let candidates = ["次序", "词组", "词库"].map { Candidate(text: $0, comment: nil) }

    private func arrange(_ rules: [WeightRule], _ input: String,
                         page: Int = 0) -> [CandidateSlot]? {
        CandidatePipeline(processors: [WeightTableProcessor(rules: rules)])
            .arrange(candidates: candidates, input: input,
                     page: EngineState.Page(index: page, hasPrev: page > 0, hasNext: true))
    }

    func testMatchingInputBoostsTheCandidate() {
        XCTAssertEqual(arrange([WeightRule(input: "cizu", candidate: "词组")], "cizu"),
                       [.engine(1), .engine(0), .engine(2)])
    }

    func testSeparatorsAndCaseAreIgnored() {
        XCTAssertEqual(arrange([WeightRule(input: "CiZu", candidate: "词组")], "ci zu"),
                       [.engine(1), .engine(0), .engine(2)])
    }

    func testNoMatchLeavesThePageAlone() {
        XCTAssertNil(arrange([WeightRule(input: "cizu", candidate: "词组")], "ciku"))
        XCTAssertNil(arrange([WeightRule(input: "cizu", candidate: "次序")], "cizu"),
                     "already first: nothing to reorder")
    }

    func testAnAbsentCandidateIsSuppliedByHAL() {
        XCTAssertEqual(arrange([WeightRule(input: "cizu", candidate: "不在")], "cizu"),
                       [.literal(Candidate(text: "不在", comment: nil)),
                        .engine(0), .engine(1), .engine(2)])
        XCTAssertNil(arrange([WeightRule(input: "cizu", candidate: "不在")], "cizu", page: 1),
                     "one rule stays one candidate: later pages are the engine's")
    }
}
