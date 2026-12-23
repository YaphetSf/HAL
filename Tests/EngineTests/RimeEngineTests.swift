import XCTest

/// Runs against the real librime and the vendored rime-ice snapshot. The first run deploys
/// the full dictionary set into a temporary directory, which takes a while (PLAN.md §6.1).
///
/// Most of it goes through `InputSession`, because that is where HAL's list and librime's
/// have to agree.
final class RimeEngineTests: XCTestCase {
    private typealias Keysym = RimeKey.Keysym

    private static let userDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("HALEngineTests-\(UUID().uuidString)")
    // .../Tests/EngineTests/RimeEngineTests.swift -> repository root
    private static let sharedDataDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Rime/rime-ice")

    private var session: InputSession!

    /// Points SettingsStore at the throwaway directory so the patch is derived from test
    /// state, never from the developer's real Settings.json.
    override class func setUp() {
        super.setUp()
        SettingsStore.directoryOverride = userDirectory
        RimeRuntime.start(sharedDataDir: sharedDataDirectory, userDataDir: userDirectory)
    }

    override class func tearDown() {
        // Without this librime 1.19 crashes the test process on its way out (D13).
        RimeRuntime.stop()
        SettingsStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: userDirectory)
        super.tearDown()
    }

    override func setUp() {
        SettingsStore.saveCandidatePageSize(UserSettings.defaultCandidatePageSize)
        session = InputSession(engine: RimeEngine.shared)
    }

    override func tearDown() {
        // Behind a pick the first Esc only drops the letters.
        while session.isComposing { press(Keysym.escape) }
        AddedWords.save([])
        RemovedWords.save(RemovedWords.defaults)
    }

    @discardableResult
    private func type(_ text: String) -> EngineState? {
        text.map { character in
            session.handle(RimeKey(keysym: Int32(character.asciiValue!),
                                   mask: character.isUppercase ? RimeKey.Mask.shift : 0)).state
        }.last ?? nil
    }

    @discardableResult
    private func press(_ keysym: Int32, _ mask: Int32 = 0) -> EngineState? {
        session.handle(RimeKey(keysym: keysym, mask: mask)).state
    }

    private func texts(_ state: EngineState?) -> [String] {
        state?.candidates.map(\.text) ?? []
    }

    /// The candidates for `input`, leaving nothing behind.
    private func offered(_ input: String) -> [String] {
        let candidates = texts(type(input))
        press(Keysym.escape)
        return candidates
    }

    private func add(_ input: String, _ word: String) throws {
        AddedWords.add(try XCTUnwrap(AddedWord(input: input, word: word)))
    }

    /// Moves the highlight to `word`, however far down the list it is.
    private func highlight(_ word: String, line: UInt = #line) {
        var state = session.turnPage(forward: false)
        for _ in 0..<400 {
            guard let shown = state, shown.candidates[shown.highlightedIndex].text != word else { return }
            state = press(Keysym.nextCandidate)
        }
        XCTFail("\(word) is not offered", line: line)
    }

    // MARK: - Composing

    func testRuntimeIsUp() {
        XCTAssertNotNil(RimeRuntime.api, "librime failed to initialize")
    }

    func testNihaoOffersNiHao() {
        let state = type("nihao")
        XCTAssertEqual(state?.candidates.first?.text, "你好")
        XCTAssertEqual(state?.composition, Composition(text: "ni hao", cursor: 6))
    }

    func testSpaceCommitsTheFirstCandidate() {
        type("nihao")
        let state = type(" ")
        XCTAssertEqual(state?.commitText, "你好")
        XCTAssertNil(state?.composition, "composition should be gone after committing")
    }

    func testFinishCommitsTheLetters() {
        type("nihao")
        XCTAssertEqual(session.finish()?.commitText, "nihao")
        XCTAssertFalse(session.isComposing)
    }

    /// Tab and its relatives walk through the syllables, and the candidates are those for
    /// what is left of the caret.
    func testCaretMovesBySyllable() {
        type("nihaoma")
        let atNi = press(Keysym.tab)
        XCTAssertEqual(atNi?.composition?.cursor, 2)
        XCTAssertEqual(atNi?.candidates.first?.text, "你")
        XCTAssertEqual(press(Keysym.end)?.candidates.first?.text, "你好吗")
        XCTAssertEqual(press(Keysym.left, RimeKey.Mask.alt)?.candidates.first?.text, "你好")
        press(Keysym.end)
        XCTAssertEqual(press(Keysym.backSpace, RimeKey.Mask.control)?.candidates.first?.text, "你好")
    }

    /// The caret librime reports is a byte offset, which stops matching once a part of the
    /// input has become Chinese.
    func testPickingPartOfTheInput() throws {
        let index = try XCTUnwrap(texts(type("zhegejufeng")).firstIndex(of: "这个"))
        let state = session.pick(onPageIndex: index)
        XCTAssertEqual(state?.composition, Composition(text: "这个ju feng", cursor: 9))
        XCTAssertFalse(state?.candidates.isEmpty ?? true)
        let reopened = try XCTUnwrap(press(Keysym.backSpace))
        XCTAssertEqual(reopened.candidates[reopened.highlightedIndex].text, "这个",
                       "⌫ reopens the pick with the highlight on it")
    }

    // MARK: - The list belongs to HAL (D32)

    func testDigitPicksWhatIsShownAndNothingElse() {
        SettingsStore.saveCandidatePageSize(3)
        let state = type("nihao")
        XCTAssertEqual(state?.candidates.count, 3)
        XCTAssertNil(type("7")?.commitText, "there is no seventh on a page of three")
        XCTAssertNil(type("0")?.commitText)
        XCTAssertEqual(type("2")?.commitText, state?.candidates[1].text)
    }

    func testPagesFollowTheSettingWithoutARedeploy() {
        for size in [3, 9] {
            SettingsStore.saveCandidatePageSize(size)
            let first = texts(type("shi"))
            XCTAssertEqual(first.count, size)
            let second = texts(type("="))
            XCTAssertEqual(second.count, size)
            XCTAssertTrue(Set(first).isDisjoint(with: second))
            XCTAssertEqual(texts(type("-")), first)
            press(Keysym.escape)
        }
    }

    /// Digits that belong to the input still reach it: amounts, numbers, the calculator.
    func testDigitsStillExtendWhatTheyAreUsedIn() {
        let amount = type("R12")
        XCTAssertEqual(amount?.composition?.text, "R12")
        XCTAssertFalse(texts(amount).isEmpty)
        press(Keysym.escape)
        XCTAssertEqual(offered("cC1+2").first, "3")
    }

    func testPunctuationActsOnTheHighlightedCandidate() {
        let shown = texts(type("nihao"))
        press(Keysym.nextCandidate)
        XCTAssertEqual(type(",")?.commitText, "\(shown[1])，")
        type("nihao")
        press(Keysym.nextCandidate)
        XCTAssertEqual(type("[")?.commitText, shown[1].first.map(String.init))
    }

    func testMarkBeyondASCIICommitsFirst() {
        type("nihao")
        let reply = session.handle(RimeKey(keysym: Keysym.unicode + 0xA3))
        XCTAssertEqual(reply.state, EngineState(commitText: "你好"))
        XCTAssertFalse(reply.isHandled)
    }

    /// A page of removed words used to come up empty; now the ones behind them move up.
    func testRemovedWordsLeaveNoHoles() {
        let all = offered("shi")
        RemovedWords.save(Array(all.prefix(4)))
        let left = offered("shi")
        XCTAssertEqual(left.count, all.count)
        XCTAssertEqual(left.first, all[4])
    }

    // MARK: - A separator after a digit

    /// librime holds `,` `.` `:` after a digit until it knows what follows.
    private func hold(_ separator: String) -> EngineState? {
        XCTAssertEqual(session.handle(RimeKey(keysym: 0x33)), .pass, "an idle digit is the host app's")
        let state = type(separator)
        XCTAssertEqual(state?.composition?.text, separator)
        XCTAssertEqual(state?.candidates, [])
        return state
    }

    func testSeparatorBetweenDigitsStaysHalfWidth() {
        _ = hold(",")
        XCTAssertEqual(type("5")?.commitText, ",5")
    }

    func testCommaBeforeChineseIsFullWidth() {
        for (separator, committed) in [(",", "，"), (":", "：")] {
            _ = hold(separator)
            let state = type("n")
            XCTAssertEqual(state?.commitText, committed)
            XCTAssertEqual(state?.composition?.text, "n")
            press(Keysym.escape)
        }
    }

    func testPeriodAfterANumberIsAListMarker() {
        _ = hold(".")
        type("wo")
        XCTAssertEqual(type(" ")?.commitText, ".我")
    }

    func testHeldSeparatorGivesWayToTheHostApp() {
        for keysym in [Keysym.ret, Keysym.previousCandidate, Keysym.pageUp, Keysym.tab, Keysym.delete] {
            _ = hold(",")
            let reply = session.handle(RimeKey(keysym: keysym))
            XCTAssertEqual(reply.state?.commitText, ",", String(keysym, radix: 16))
            XCTAssertFalse(reply.isHandled, String(keysym, radix: 16))
            XCTAssertFalse(session.isComposing)
        }
    }

    // MARK: - ASCII pass phrases (D23)

    /// With the default pass phrases deployed, "e.g." survives the Chinese punctuator
    /// verbatim and space commits it as-is.
    func testEgPassesThroughInChineseMode() {
        for prefix in ["e", ".", "g", "."] {
            XCTAssertNil(type(prefix)?.commitText, "no partial commit while typing e.g.")
        }
        XCTAssertEqual(type(" ")?.commitText, "e.g.")
    }

    /// The pass phrase layer must not steal ordinary Chinese punctuation.
    func testPeriodStillPunctuatesOutsidePassPhrases() {
        type("nihao")
        XCTAssertEqual(type(".")?.commitText, "你好。")
    }

    // MARK: - Added words (D25)

    func testAWordNoDictionaryHasIsOfferedAtOnce() throws {
        try add("sch", "schematics")
        let state = type("sch")
        XCTAssertEqual(state?.candidates.first?.text, "schematics")
        XCTAssertGreaterThan(state?.candidates.count ?? 0, 1, "librime's own list stays behind it")
        XCTAssertEqual(type(" ")?.commitText, "schematics")
    }

    /// What teaching is for: the word turns up inside sentences, where a code that has to
    /// match exactly never would.
    func testATaughtWordAppearsInSentences() throws {
        XCTAssertNotEqual(offered("zhegejufengtaikuan").first, "这个锯缝太宽", "precondition")
        try add("jufeng", "锯缝")
        try add("sch", "schematics")
        RimeEngine.shared.alignWords()
        XCTAssertEqual(AddedWords.load().first { $0.word == "锯缝" }?.taught, true)
        XCTAssertEqual(AddedWords.load().first { $0.word == "schematics" }?.taught, false,
                       "it cannot be spelled in pinyin")
        XCTAssertEqual(offered("zhegejufengtaikuan").first, "这个锯缝太宽")

        // The control center took it back.
        AddedWords.save([])
        RimeEngine.shared.alignWords()
        XCTAssertFalse(offered("jufeng").contains("锯缝"))
    }

    func testAWordLibrimeOffersAnywayIsNotTaught() throws {
        try add("nihao", "你好")
        RimeEngine.shared.alignWords()
        XCTAssertEqual(AddedWords.load().first?.taught, false)
    }

    /// A word no dictionary has: 芷 is the 40th of its syllable, and looking for it once has
    /// to be enough.
    func testPinPutsAWordTogether() throws {
        XCTAssertFalse(offered("zhizhi").contains("芷芷"), "precondition")
        type("zhizhi")
        highlight("芷")
        let taken = session.handle(.pin).state
        XCTAssertEqual(taken?.composition?.text, "芷zhi")
        XCTAssertEqual(taken?.candidates.first?.text, "芷")
        let added = session.handle(.pin).state
        XCTAssertEqual(added?.composition, Composition(text: "zhi zhi", cursor: 7))
        XCTAssertEqual(added?.candidates.first?.text, "芷芷")
        XCTAssertEqual(type(" ")?.commitText, "芷芷")

        XCTAssertNotEqual(offered("woxihuanzhizhi").first, "我喜欢芷芷", "precondition")
        RimeEngine.shared.alignWords()
        XCTAssertEqual(AddedWords.load(), [try XCTUnwrap(AddedWord(input: "zhizhi", word: "芷芷", taught: true))])
        XCTAssertEqual(offered("woxihuanzhizhi").first, "我喜欢芷芷")
        AddedWords.save([])
        RimeEngine.shared.alignWords()
        XCTAssertFalse(offered("zhizhi").contains("芷芷"))
    }

    /// The word in front stays picked and the letters behind the caret stay typed.
    func testPinPutsAWordTogetherInTheMiddle() {
        type("wojiaoziyihao")
        highlight("我叫")
        type(" ")
        press(Keysym.left, RimeKey.Mask.alt)
        highlight("梓")
        XCTAssertEqual(type(" ")?.composition?.text, "我叫梓yihao")
        highlight("逸")
        let state = session.handle(.pin).state
        XCTAssertEqual(AddedWords.load().map(\.id), ["ziyi 梓逸"])
        XCTAssertEqual(state?.composition, Composition(text: "我叫zi yihao", cursor: 7))
        XCTAssertEqual(state?.candidates.first?.text, "梓逸")

        let undone = session.handle(.undo).state
        XCTAssertEqual(undone?.composition, Composition(text: "我叫梓yihao", cursor: 5))
        XCTAssertEqual(undone.map { $0.candidates[$0.highlightedIndex].text }, "逸")
    }

    /// Whatever the caret does, ⌘⇧↩ never commits.
    func testPinWithTheCaretInFront() {
        let first = texts(type("ziyi")).first
        press(Keysym.home)
        let state = session.handle(.pin).state
        XCTAssertNil(state?.commitText)
        XCTAssertEqual(state?.candidates.first?.text, first)
        XCTAssertEqual(AddedWords.load().map(\.input), ["ziyi"])

        highlight("梓")
        XCTAssertNil(session.handle(.pin).state?.commitText)
        XCTAssertEqual(AddedWords.load().count, 1, "a character is not the word for both syllables")
    }

    /// rime-ice's own filter: a backquote and the radical's pinyin.
    func testARadicalFindsACharacter() throws {
        let state = type("zhizhi`c")
        let index = try XCTUnwrap(texts(state).firstIndex(of: "芷"), "\(texts(state))")
        XCTAssertEqual(type("\(index + 1)")?.candidates.first?.text, "芷")
        let added = session.handle(.pin).state
        XCTAssertEqual(AddedWords.load().map(\.id), ["zhizhi 芷芷"])
        XCTAssertEqual(added?.composition?.text, "zhi zhi")
        XCTAssertEqual(added?.candidates.first?.text, "芷芷")
    }

    /// Letters behind the caret were not part of the choice.
    func testCommittingAnAddedWordKeepsWhatIsBehindTheCaret() throws {
        try add("ni", "NiMH")
        type("nihao")
        press(Keysym.home)
        let state = press(Keysym.tab)
        XCTAssertEqual(state?.candidates.first?.text, "NiMH")
        let committed = type(" ")
        XCTAssertEqual(committed?.commitText, "NiMH")
        XCTAssertEqual(committed?.composition?.text, "hao")
        XCTAssertEqual(committed?.candidates.first?.text, "好")
    }

    // MARK: - Removed words (D29)

    /// The default removed words reach librime as `dictionary_exclude`, so the word rime-ice
    /// ranked behind them moves up.
    func testDefaultRemovedWordsAreGone() {
        for (input, removed, first) in [("yuanshen", "原神", "元神"), ("haigou", "海狗", "还够")] {
            let candidates = offered(input)
            XCTAssertFalse(candidates.contains(removed), "\(input): \(candidates)")
            XCTAssertEqual(candidates.first, first, "\(input): \(candidates)")
        }
    }

    func testRemoveKeyRemovesADictionaryWord() throws {
        let first = try XCTUnwrap(texts(type("wsmw")).first)
        let state = session.handle(.remove).state
        XCTAssertFalse(texts(state).contains(first))
        XCTAssertEqual(state?.removal?.index, 0)
        press(Keysym.escape)
        XCTAssertFalse(offered("wsmw").contains(first))
        XCTAssertEqual(RemovedWords.load().last, first)
    }

    /// A word picked once climbs to the front; removing it makes librime forget that, so
    /// after a restore the list is back in the dictionary's own order.
    func testRemovingAWordForgetsWhatWasLearned() {
        let baseline = offered("shiyan")
        type("shiyan2")
        // An idle key librime passes on is what commits its pending learning transaction.
        press(Keysym.ret)
        XCTAssertEqual(texts(type("shiyan")).first, baseline[1], "precondition: picking promotes")
        _ = session.handle(.remove)
        press(Keysym.escape)
        RemovedWords.restore(baseline[1])
        XCTAssertEqual(offered("shiyan"), baseline)
    }

    // MARK: - Rebuilding the schema in place (D33)

    /// Without rules "din" only reaches di+n abbreviations (低能 …); the rule has to work
    /// from the next word on, in the same process.
    func testAFuzzyRuleWorksWithoutARestart() {
        XCTAssertFalse(offered("din").contains("定"))
        SettingsStore.saveSpellerRules([SpellerRule(input: "din", match: "ding")])
        RimeRuntime.redeployIfNeeded()
        XCTAssertTrue(offered("din").contains("定"))

        SettingsStore.saveSpellerRules([])
        RimeRuntime.redeployIfNeeded()
        XCTAssertFalse(offered("din").contains("定"))
    }

    /// Also proves that a word starting with a YAML indicator does not cost the patch.
    func testARemovedWordLeavesSentencesAfterARebuild() {
        XCTAssertEqual(offered("womenmingtianqushanghai").first, "我们明天去上海", "precondition")
        XCTAssertEqual(offered("bazhuozicayixia").first, "把桌子擦一下", "precondition")
        RemovedWords.save(["[", "'t", "上海", "把"])
        RimeRuntime.redeployIfNeeded()
        XCTAssertFalse(offered("womenmingtianqushanghai").first?.contains("上海") ?? true)
        XCTAssertFalse(offered("bazhuozicayixia").first?.contains("把") ?? true)
        XCTAssertEqual(offered("yuanshen").first, "原神", "no longer removed")
        RemovedWords.save(RemovedWords.defaults)
        RimeRuntime.redeployIfNeeded()
    }

    /// rime-ice's A–Z each sit alone under their code, and so do 给, 您 and 能. With a removed
    /// "L" deployed as `dictionary_exclude`, librime 1.17 emptied that group and crashed on
    /// Shift+L E D.
    func testRemovedSingleLettersKeepLibrimeAlive() {
        "ABCDEFGHIJKLMNOPQRSTUVWXYZ给您能".map(String.init).forEach(RemovedWords.add)
        RimeRuntime.redeployIfNeeded()
        for word in ["LED", "DNA", "USB", "gei", "nin", "neng"] {
            var state = type(word)
            // The last page is where every translation has been drained.
            for _ in 0..<200 where state?.page.hasNext == true { state = press(Keysym.pageDown) }
            XCTAssertEqual(state?.composition?.text.replacingOccurrences(of: " ", with: ""), word)
            press(Keysym.escape)
        }
        RemovedWords.save(RemovedWords.defaults)
        RimeRuntime.redeployIfNeeded()
    }
}
