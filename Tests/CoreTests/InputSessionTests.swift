import XCTest

/// Stands in for RimeEngine the way HAL's patch sets librime up: it offers a fixed list for
/// whatever has been typed and swallows digits, minus and equals without acting on them.
private final class FakeEngine: InputEngine {
    /// What each input offers. A candidate named in `lengths` uses up only that many letters.
    var lists: [String: [String]] = [:]
    var lengths: [String: Int] = [:]
    private(set) var highlighted = 0
    private(set) var fetches = 0
    private(set) var forgotten: [String] = []

    private var picked = ""
    private var pickedInput = ""
    private var input = ""
    private var after = ""

    private var list: [String] { lists[input] ?? [] }
    private var letters: String { String(input.prefix { $0 != "`" }) }

    func process(keysym: Int32, modifiers: Int32) -> EngineUpdate? {
        let key = RimeKey(keysym: keysym, mask: modifiers)
        guard let character = key.character else {
            guard !input.isEmpty else { return nil }
            switch key {
            case RimeKey(keysym: RimeKey.Keysym.backSpace): input.removeLast()
            case RimeKey(keysym: RimeKey.Keysym.ret): return commitAll(picked + input)
            case RimeKey(keysym: RimeKey.Keysym.escape): return commitAll(nil)
            default: return nil
            }
            highlighted = 0
            return update()
        }
        if character.isLetter || character == "`" {
            input.append(character)
            highlighted = 0
            return update()
        }
        guard !input.isEmpty else { return character == "," ? EngineUpdate(commitText: "，") : nil }
        switch character {
        case "0"..."9", "-", "=": return update()
        case " ": return select(highlighted)
        case ",": return commitAll(picked + (list.isEmpty ? input : list[highlighted]) + "，")
        default: return nil
        }
    }

    func candidates(from index: Int, count: Int) -> [Candidate] {
        fetches += 1
        return list.dropFirst(index).prefix(count).map { Candidate(text: $0) }
    }

    func highlight(_ index: Int) -> EngineUpdate {
        highlighted = index
        return update()
    }

    func select(_ index: Int) -> EngineUpdate {
        let word = list[index]
        guard let length = lengths[word], length < letters.count else { return commitAll(picked + word) }
        picked += word
        pickedInput += input.prefix(length)
        // rime-ice keeps the backquote for the next character's radical.
        input = letters.dropFirst(length) + (input.contains("`") ? "`" : "")
        highlighted = 0
        return update()
    }

    func commit(_ word: String) -> EngineUpdate { commitAll(picked + word) }

    func compose(_ input: String, after: String, picking words: [String]) -> EngineUpdate {
        _ = commitAll(nil)
        (self.input, self.after) = (input, after)
        return words.reduce(update()) { _, word in select(list.firstIndex(of: word)!) }
    }

    func forget(_ word: String, input: String) {
        forgotten.append("\(input) \(word)")
    }

    private func commitAll(_ text: String?) -> EngineUpdate {
        (picked, pickedInput, input, after, highlighted) = ("", "", "", "", 0)
        return EngineUpdate(commitText: text)
    }

    private func update() -> EngineUpdate {
        guard !input.isEmpty else { return .idle }
        let text = picked + input
        let word = list.indices.contains(highlighted) ? list[highlighted] : ""
        return EngineUpdate(composition: Composition(text: text + after, cursor: text.utf16.count),
                            picked: picked, pickedInput: pickedInput, input: input, after: after,
                            highlightedIndex: highlighted,
                            coversInput: (lengths[word] ?? letters.count) >= letters.count)
    }
}

final class InputSessionTests: XCTestCase {
    private typealias Keysym = RimeKey.Keysym

    private var directory: URL!
    private var engine: FakeEngine!
    private var session: InputSession!
    private var wordChanges = 0

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hal-session-tests-\(UUID().uuidString)")
        SettingsStore.directoryOverride = directory
        RemovedWords.save([])
        SettingsStore.saveCandidatePageSize(3)
        engine = FakeEngine()
        wordChanges = 0
        session = InputSession(engine: engine) { [unowned self] in wordChanges += 1 }
    }

    override func tearDown() {
        SettingsStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    private func type(_ text: String) -> EngineState? {
        text.map { session.handle(RimeKey(keysym: Int32($0.asciiValue!))).state }.last ?? nil
    }

    @discardableResult
    private func press(_ keysym: Int32, _ mask: Int32 = 0) -> EngineState? {
        session.handle(RimeKey(keysym: keysym, mask: mask)).state
    }

    private func texts(_ state: EngineState?) -> [String] {
        state?.candidates.map(\.text) ?? []
    }

    private func add(_ input: String, _ word: String, taught: Bool? = nil) throws {
        AddedWords.add(try XCTUnwrap(AddedWord(input: input, word: word, taught: taught)))
    }

    // MARK: - Composing

    func testIdleKeyTheEngineIgnoresIsTheHostApps() {
        XCTAssertEqual(session.handle(RimeKey(keysym: 0x31)), .pass)
        XCTAssertEqual(session.handle(.unused), .pass)
        XCTAssertFalse(session.isComposing)
    }

    func testCompositionIsReportedAndRemembered() {
        engine.lists = ["ni": ["你", "尼"]]
        let state = type("ni")
        XCTAssertEqual(state?.composition, Composition(text: "ni", cursor: 2))
        XCTAssertEqual(texts(state), ["你", "尼"])
        XCTAssertNil(state?.commitText)
        XCTAssertTrue(session.isComposing)
    }

    func testCommitEndsTheComposition() {
        engine.lists = ["nihao": ["你好"]]
        type("nihao")
        let state = type(" ")
        XCTAssertEqual(state?.commitText, "你好")
        XCTAssertNil(state?.composition, "marked text must be erased once it is committed")
        XCTAssertFalse(session.isComposing)
    }

    /// D9: a key nobody has a use for must not reach the document behind the marked text.
    func testUselessKeyIsSwallowedWhileComposing() {
        engine.lists = ["ni": ["你"]]
        type("ni")
        XCTAssertEqual(session.handle(.unused), .swallow)
        XCTAssertEqual(session.handle(RimeKey(keysym: Keysym.tab)), .swallow)
        XCTAssertTrue(session.isComposing)
    }

    func testCommandKeysWhileComposingAreTheHostApps() {
        engine.lists = ["ni": ["你"]]
        type("ni")
        XCTAssertEqual(session.handle(RimeKey(keysym: Keysym.backSpace, mask: RimeKey.Mask.command)), .pass)
        XCTAssertTrue(session.isComposing)
    }

    func testFinishKeepsWhatWasTyped() {
        engine.lists = ["nihao": ["你好"]]
        type("nihao")
        let state = session.finish()
        XCTAssertEqual(state?.commitText, "nihao")
        XCTAssertNil(state?.composition)
        XCTAssertFalse(session.isComposing)
        XCTAssertNil(session.finish(), "nothing is left to finish")
    }

    func testMarkLibrimeDoesNotHaveCommitsTheCandidateFirst() {
        engine.lists = ["dagai": ["大概"]]
        type("dagai")
        let reply = session.handle(RimeKey(keysym: Keysym.unicode + 0xA3))  // £
        XCTAssertEqual(reply.state?.commitText, "大概")
        XCTAssertFalse(reply.isHandled, "the host app types the mark itself")
    }

    func testMarkCommitsWhatAPartialCandidateLeavesOver() {
        engine.lists = ["nihao": ["逆"], "hao": ["好"]]
        engine.lengths = ["逆": 2]
        type("nihao")
        let reply = session.handle(RimeKey(keysym: Keysym.unicode + 0xB0))
        XCTAssertEqual(reply.state, EngineState(commitText: "逆好"))
    }

    // MARK: - The list belongs to HAL (D32)

    func testPagesAreCutFromTheWholeList() {
        engine.lists = ["shi": ["是", "时", "事", "市", "使", "式", "试"]]
        let first = type("shi")
        XCTAssertEqual(texts(first), ["是", "时", "事"])
        XCTAssertEqual(first?.page, .init(index: 0, hasPrev: false, hasNext: true))

        let second = press(Keysym.pageDown)
        XCTAssertEqual(texts(second), ["市", "使", "式"])
        XCTAssertEqual(second?.page, .init(index: 1, hasPrev: true, hasNext: true))

        let last = press(Keysym.pageDown)
        XCTAssertEqual(texts(last), ["试"])
        XCTAssertEqual(last?.page, .init(index: 2, hasPrev: true, hasNext: false))
        XCTAssertEqual(texts(press(Keysym.pageDown)), ["试"], "there is no page after the last")
    }

    func testHighlightWalksAcrossPagesAndStopsAtBothEnds() {
        engine.lists = ["shi": ["是", "时", "事", "市"]]
        type("shi")
        XCTAssertEqual(press(Keysym.previousCandidate)?.highlightedIndex, 0)
        press(Keysym.nextCandidate)
        press(Keysym.nextCandidate)
        let state = press(Keysym.nextCandidate)
        XCTAssertEqual(texts(state), ["市"])
        XCTAssertEqual(state?.highlightedIndex, 0)
        XCTAssertEqual(engine.highlighted, 3, "librime has to follow, for its own marks and brackets")
        XCTAssertEqual(texts(press(Keysym.nextCandidate)), ["市"])
        XCTAssertEqual(press(Keysym.previousCandidate)?.highlightedIndex, 2)
        XCTAssertEqual(type(" ")?.commitText, "事")
    }

    func testPagingKeepsTheSlotWhereItCan() {
        engine.lists = ["shi": ["是", "时", "事", "市", "使"]]
        type("shi")
        press(Keysym.nextCandidate)
        press(Keysym.nextCandidate)
        XCTAssertEqual(press(Keysym.pageDown)?.highlightedIndex, 1, "the last page has two")
        XCTAssertEqual(press(Keysym.pageUp)?.highlightedIndex, 1)
    }

    func testMinusAndEqualsTurnPages() {
        engine.lists = ["shi": ["是", "时", "事", "市"]]
        type("shi")
        XCTAssertEqual(texts(type("=")), ["市"])
        XCTAssertEqual(texts(type("-")), ["是", "时", "事"])
    }

    func testDigitPicksFromThePageOnDisplay() {
        engine.lists = ["shi": ["是", "时", "事", "市", "使"]]
        type("shi=")
        XCTAssertEqual(type("2")?.commitText, "使")
    }

    func testDigitBeyondThePageDoesNothing() {
        engine.lists = ["shi": ["是", "时", "事", "市"]]
        type("shi")
        for digit in ["0", "4", "9"] {
            XCTAssertNil(type(digit)?.commitText, "\(digit) is not on this page")
        }
        XCTAssertTrue(session.isComposing)
    }

    /// R12 and v1 go on being typed; only a digit librime ignores picks.
    func testDigitThatExtendsTheInputIsLeftAlone() {
        final class Recognizer: InputEngine {
            var input = ""
            func process(keysym: Int32, modifiers: Int32) -> EngineUpdate? {
                input.append(Character(UnicodeScalar(UInt8(keysym))))
                return EngineUpdate(composition: Composition(text: input, cursor: input.count), input: input)
            }
            func candidates(from index: Int, count: Int) -> [Candidate] { index == 0 ? [Candidate(text: "壹")] : [] }
            func highlight(_ index: Int) -> EngineUpdate { .idle }
            func select(_ index: Int) -> EngineUpdate { XCTFail("nothing may be picked"); return .idle }
            func commit(_ word: String) -> EngineUpdate { .idle }
            func compose(_ input: String, after: String, picking words: [String]) -> EngineUpdate { .idle }
            func forget(_ word: String, input: String) {}
        }
        session = InputSession(engine: Recognizer())
        XCTAssertEqual(type("R1")?.composition?.text, "R1")
    }

    func testClickingACandidateOrAnArrow() {
        engine.lists = ["shi": ["是", "时", "事", "市", "使"]]
        type("shi")
        XCTAssertEqual(texts(session.turnPage(forward: true)), ["市", "使"])
        XCTAssertNil(session.pick(onPageIndex: 2), "there is nothing in that slot")
        XCTAssertEqual(session.pick(onPageIndex: 1)?.commitText, "使")
        XCTAssertNil(session.pick(onPageIndex: 0), "the click came after the commit")
    }

    func testOnlyAsMuchOfTheListIsFetchedAsAnyoneLooksAt() {
        engine.lists = ["shi": (0..<500).map { "字\($0)" }]
        type("shi")
        XCTAssertEqual(engine.fetches, 3, "one per letter")
        for _ in 0..<9 { press(Keysym.pageDown) }
        XCTAssertEqual(engine.fetches, 4)
    }

    func testPickingPartOfTheInputGoesOnWithTheRest() {
        engine.lists = ["nihao": ["逆"], "hao": ["好", "号"]]
        engine.lengths = ["逆": 2]
        type("nihao")
        let state = type("1")
        XCTAssertEqual(state?.composition?.text, "逆hao")
        XCTAssertEqual(texts(state), ["好", "号"])
        XCTAssertEqual(type("2")?.commitText, "逆号")
    }

    func testWhatWasPickedComesFirstWhenTheSameLettersFollow() {
        engine.lists = ["zhizhi": ["制止", "芷"], "zhi": ["只", "之", "芷"]]
        engine.lengths = ["芷": 3]
        type("zhizhi")
        let state = type("2")
        XCTAssertEqual(texts(state), ["芷", "只", "之"])
        XCTAssertEqual(state?.highlightedIndex, 0)
        XCTAssertEqual(engine.highlighted, 2, "it stays the engine's, which then learns the word")
        XCTAssertEqual(type(" ")?.commitText, "芷芷")
    }

    func testWhatWasPickedIsLookedForAsFarAsItTakes() {
        engine.lists = ["zhizhi": ["芷"], "zhi": (0..<70).map { "字\($0)" } + ["芷"]]
        engine.lengths = ["芷": 3]
        type("zhizhi")
        XCTAssertEqual(texts(type("1")).first, "芷")
    }

    func testOtherLettersOrALoneInitialRepeatNothing() {
        engine.lists = ["ziyi": ["梓"], "yi": ["一", "梓"], "yy": ["音"], "y": ["有", "音"]]
        engine.lengths = ["梓": 2, "音": 1]
        type("ziyi")
        XCTAssertEqual(texts(type("1")), ["一", "梓"])
        press(Keysym.escape)
        type("yy")
        XCTAssertEqual(texts(type("1")), ["有", "音"])
    }

    // MARK: - Added words (D25)

    func testAddedWordComesFirstAndSpaceCommitsIt() throws {
        engine.lists = ["cizu": ["次序", "词组", "词库"]]
        try add("cizu", "词组")
        let state = type("cizu")
        XCTAssertEqual(texts(state), ["词组", "次序", "词库"])
        XCTAssertEqual(state?.highlightedIndex, 0)
        XCTAssertEqual(engine.highlighted, 1, "an engine candidate stays the engine's")
        XCTAssertEqual(type(" ")?.commitText, "词组")
    }

    func testAddedWordOnlyMatchesItsWholeCode() throws {
        engine.lists = ["ci": ["次"], "cizu": ["次序"], "cizuc": ["次组词"]]
        try add("Ci'Zu", "词组")
        XCTAssertEqual(texts(type("ci")), ["次"])
        XCTAssertEqual(texts(type("zu")), ["词组", "次序"])
        XCTAssertEqual(texts(type("c")), ["次组词"])
    }

    func testNewestAddedWordIsFirst() throws {
        engine.lists = ["bj": ["北京"]]
        try add("bj", "编辑")
        try add("bj", "背景")
        XCTAssertEqual(texts(type("bj")), ["背景", "编辑", "北京"])
    }

    func testWordLibrimeDoesNotKnowIsCommittedByHAL() throws {
        engine.lists = ["schematics": ["赛车马蹄才是", "是"]]
        try add("schematics", "schematics")
        XCTAssertEqual(texts(type("schematics")), ["schematics", "赛车马蹄才是", "是"])
        let state = type(" ")
        XCTAssertEqual(state?.commitText, "schematics")
        XCTAssertNil(state?.composition)
        XCTAssertFalse(session.isComposing)
    }

    func testDigitBehindAnAddedWordCountsWhatIsShown() throws {
        engine.lists = ["schematics": ["赛车马蹄才是", "是"]]
        try add("schematics", "schematics")
        type("schematics")
        XCTAssertEqual(type("3")?.commitText, "是")
    }

    func testMarksAndBracketsActOnAnAddedWord() throws {
        engine.lists = ["moyu": ["墨玉"]]
        try add("moyu", "摸鱼")
        type("moyu")
        XCTAssertEqual(type(",")?.commitText, "摸鱼，")
        type("moyu")
        XCTAssertEqual(type("[")?.commitText, "摸")
        type("moyu")
        XCTAssertEqual(type("]")?.commitText, "鱼")
        type("moyu")
        XCTAssertEqual(type(";")?.commitText, "摸鱼;", "a mark the engine leaves alone is typed as it is")
        type("moyu")
        XCTAssertEqual(type("1")?.commitText, "摸鱼")
    }

    // MARK: - ⌘⇧↩ (D25)

    func testPinPutsTheCandidateFirstAndKeepsComposing() {
        engine.lists = ["cizu": ["次序", "词组", "词库"]]
        type("cizu")
        press(Keysym.nextCandidate)
        let state = session.handle(.pin).state
        XCTAssertEqual(texts(state), ["词组", "次序", "词库"])
        XCTAssertEqual(state?.highlightedIndex, 0)
        XCTAssertTrue(session.isComposing)
        XCTAssertEqual(AddedWords.load(), [AddedWord(input: "cizu", word: "词组", taught: false)])
        XCTAssertEqual(wordChanges, 1)

        _ = session.handle(.pin)
        XCTAssertEqual(wordChanges, 1, "it is already first")
    }

    func testPinMovesAnAddedWordAheadOfTheOthers() throws {
        engine.lists = ["bj": ["北京"]]
        try add("bj", "编辑", taught: true)
        try add("bj", "背景")
        type("bj")
        press(Keysym.nextCandidate)
        XCTAssertEqual(texts(session.handle(.pin).state), ["编辑", "背景", "北京"])
        XCTAssertEqual(AddedWords.load().first?.taught, true, "librime still knows it from HAL")
    }

    func testPinPutsAWordTogether() {
        engine.lists = ["zhizhi": ["制止", "芷"], "zhi": ["只", "之", "芷"]]
        engine.lengths = ["芷": 3]
        type("zhizhi")
        press(Keysym.nextCandidate)
        XCTAssertEqual(session.handle(.pin).state?.composition?.text, "芷zhi")
        XCTAssertTrue(AddedWords.load().isEmpty, "there is more to come")

        let state = session.handle(.pin).state
        XCTAssertEqual(AddedWords.load(), [AddedWord(input: "zhizhi", word: "芷芷")])
        XCTAssertEqual(state?.composition?.text, "zhizhi")
        XCTAssertEqual(texts(state), ["芷芷", "制止", "芷"])
        XCTAssertEqual(state?.highlightedIndex, 0)
        XCTAssertNil(state?.commitText)
        XCTAssertEqual(type(" ")?.commitText, "芷芷")
    }

    func testPinTakesWordsOfAnyLength() {
        engine.lists = ["zhilanhua": ["芷"], "lanhua": ["兰花"], "lanzhicao": ["兰芷"], "cao": ["草"]]
        engine.lengths = ["芷": 3, "兰芷": 6]
        for code in ["zhilanhua", "lanzhicao"] {
            type(code)
            _ = session.handle(.pin)
            _ = session.handle(.pin)
            press(Keysym.escape)
        }
        XCTAssertEqual(AddedWords.load().map(\.id), ["lanzhicao 兰芷草", "zhilanhua 芷兰花"])
    }

    func testCharactersPickedOneByOneAreOneWord() {
        engine.lists = ["wojiaoziyi": ["我叫"], "ziyi": ["字义", "梓"], "yi": ["一", "逸"]]
        engine.lengths = ["我叫": 6, "梓": 2]
        type("wojiaoziyi12")
        press(Keysym.nextCandidate)
        let state = session.handle(.pin).state
        XCTAssertEqual(AddedWords.load().map(\.id), ["ziyi 梓逸"], "the word in front is not part of it")
        XCTAssertEqual(state?.composition?.text, "我叫ziyi")
        XCTAssertEqual(texts(state), ["梓逸", "字义", "梓"])
        XCTAssertEqual(type(" ")?.commitText, "我叫梓逸")
    }

    func testPinOnAWordBehindAPickedCharacterIsAboutThatWord() {
        engine.lists = ["wochifan": ["我"], "chifan": ["痴返", "吃饭"]]
        engine.lengths = ["我": 2]
        type("wochifan1")
        press(Keysym.nextCandidate)
        let state = session.handle(.pin).state
        XCTAssertEqual(AddedWords.load().map(\.id), ["chifan 吃饭"])
        XCTAssertEqual(state?.composition?.text, "我chifan")
        XCTAssertEqual(texts(state), ["吃饭", "痴返"])
    }

    /// A radical behind a backquote narrows the list down and is no part of the code.
    func testPinWithARadicalIsAboutTheLettersInFrontOfIt() {
        engine.lists = ["yan": ["眼", "嫣", "妍"], "yan`n": ["嫣", "妍"]]
        type("yan`n")
        press(Keysym.nextCandidate)
        let state = session.handle(.pin).state
        XCTAssertEqual(AddedWords.load(), [AddedWord(input: "yan", word: "妍", taught: false)])
        XCTAssertEqual(state?.composition?.text, "yan")
        XCTAssertEqual(texts(state), ["妍", "眼", "嫣"])
    }

    func testARadicalLeavesOutWhatHALWouldAdd() throws {
        engine.lists = ["yi`n": ["衣", "疫"], "yi`": ["一"]]
        try add("yi", "亿")
        try add("yin", "音")
        XCTAssertEqual(texts(type("yi`")), ["亿", "一"])
        XCTAssertEqual(texts(type("n")), ["衣", "疫"], "yi`n is not the code yin either")
    }

    func testPinBringsBackARemovedWord() {
        RemovedWords.save(["西安"])
        engine.lists = ["xian": ["西安"]]
        XCTAssertEqual(texts(type("xian")), ["西安"], "an empty row would leave Space nothing to commit")
        _ = session.handle(.pin)
        XCTAssertTrue(RemovedWords.load().isEmpty)
    }

    // MARK: - ⌘⇧⌫ (D29)

    func testRemoveTakesTheHighlightedWordAway() {
        engine.lists = ["haigou": ["海狗", "还够", "海沟"]]
        type("haigou")
        press(Keysym.nextCandidate)
        let state = session.handle(.remove).state
        XCTAssertEqual(texts(state), ["海狗", "海沟"])
        XCTAssertEqual(state?.highlightedIndex, 1, "the highlight stays where it was")
        XCTAssertEqual(state?.removal?.candidates.map(\.text), ["海狗", "还够", "海沟"])
        XCTAssertEqual(state?.removal?.index, 1)
        XCTAssertEqual(RemovedWords.load(), ["还够"])
        XCTAssertEqual(wordChanges, 1)
        XCTAssertTrue(session.isComposing)
        XCTAssertNil(press(Keysym.previousCandidate)?.removal, "moving on replays nothing")

        XCTAssertTrue(engine.forgotten.isEmpty, "it can still be taken back")
        type(" ")
        XCTAssertEqual(engine.forgotten, ["haigou 还够"])
    }

    func testRemoveWithARadicalIsAboutTheLettersInFrontOfIt() throws {
        engine.lists = ["yi`n": ["衣", "疫"]]
        try add("yi", "衣", taught: true)
        type("yi`n")
        XCTAssertEqual(texts(session.handle(.remove).state), ["疫"])
        XCTAssertTrue(AddedWords.load().isEmpty)
        type(" ")
        XCTAssertEqual(engine.forgotten, ["yi 衣"])
    }

    func testRemovingTheLastSlotMovesTheHighlightBack() {
        engine.lists = ["haigou": ["海狗", "还够"]]
        type("haigou")
        press(Keysym.nextCandidate)
        let state = session.handle(.remove).state
        XCTAssertEqual(texts(state), ["海狗"])
        XCTAssertEqual(state?.highlightedIndex, 0)
    }

    func testRemovingTwiceReplaysTheAnimation() {
        engine.lists = ["wsmw": ["无双铭文"]]
        type("wsmw")
        let first = session.handle(.remove).state?.removal
        let second = session.handle(.remove).state?.removal
        XCTAssertNotNil(first)
        XCTAssertNotEqual(first, second)
    }

    func testRemovedWordsNeverShowAndSelectionFollowsTheDisplay() {
        RemovedWords.save(["无双铭文"])
        engine.lists = ["wsmw": ["无双铭文", "为什么我不能", "为什么我会"]]
        XCTAssertEqual(texts(type("wsmw")), ["为什么我不能", "为什么我会"])
        XCTAssertEqual(type(" ")?.commitText, "为什么我不能")
    }

    func testRemovingAnAddedWordOnlyDropsTheRule() throws {
        engine.lists = ["cizu": ["次序", "词库", "词组"]]
        try add("cizu", "词组", taught: false)
        type("cizu")
        XCTAssertEqual(texts(session.handle(.remove).state), ["次序", "词库", "词组"])
        XCTAssertTrue(AddedWords.load().isEmpty)
        XCTAssertTrue(RemovedWords.load().isEmpty)
        type(" ")
        XCTAssertTrue(engine.forgotten.isEmpty)
    }

    func testRemovingAWordLibrimeLearnedFromHALIsUndoneThereToo() throws {
        engine.lists = ["moyu": ["摸鱼", "墨玉"]]
        try add("moyu", "摸鱼", taught: true)
        type("moyu")
        XCTAssertEqual(texts(session.handle(.remove).state), ["墨玉"])
        XCTAssertTrue(RemovedWords.load().isEmpty)
        type(" ")
        XCTAssertEqual(engine.forgotten, ["moyu 摸鱼"])
    }

    func testRemovingAnAddedWordThatStaysFirstRemovesItForGood() throws {
        engine.lists = ["cizu": ["词组", "次序"]]
        try add("cizu", "词组", taught: false)
        type("cizu")
        XCTAssertEqual(texts(session.handle(.remove).state), ["次序"])
        XCTAssertTrue(AddedWords.load().isEmpty)
        XCTAssertEqual(RemovedWords.load(), ["词组"])
    }

    func testIdleWordKeysAreTheHostApps() {
        for key in [RimeKey.remove, .pin, .undo] {
            XCTAssertEqual(session.handle(key), .pass)
            XCTAssertEqual(session.handle(key, isRepeat: true), .pass)
        }
        XCTAssertEqual(wordChanges, 0)
    }

    func testAWordKeyHeldDownActsOnce() {
        engine.lists = ["haigou": ["海狗", "还够", "海沟"]]
        type("haigou")
        for key in [RimeKey.remove, .pin, .undo] {
            _ = session.handle(key)
            for _ in 0..<3 { XCTAssertEqual(session.handle(key, isRepeat: true), .swallow) }
        }
        XCTAssertEqual(RemovedWords.load(), ["海狗"])
        XCTAssertTrue(AddedWords.load().isEmpty)
        XCTAssertEqual(session.handle(RimeKey(keysym: Keysym.nextCandidate), isRepeat: true).state?.highlightedIndex, 1,
                       "the arrows go on")
    }

    func testShiftBackSpaceWhileComposingIsAPlainBackSpace() {
        engine.lists = ["l": ["了"], "le": ["了", "乐"]]
        type("le")
        XCTAssertEqual(press(Keysym.backSpace, RimeKey.Mask.shift)?.composition?.text, "l")
        XCTAssertTrue(RemovedWords.load().isEmpty)
    }

    // MARK: - ⌘Z (D29)

    func testUndoTakesBackOneEditAtATime() {
        engine.lists = ["haigou": ["海狗", "还够", "海沟"]]
        type("haigou")
        _ = session.handle(.remove)
        press(Keysym.nextCandidate)
        _ = session.handle(.pin)
        XCTAssertEqual(AddedWords.load().map(\.word), ["海沟"])

        let once = session.handle(.undo).state
        XCTAssertEqual(texts(once), ["还够", "海沟"])
        XCTAssertEqual(once?.highlightedIndex, 1)
        let twice = session.handle(.undo).state
        XCTAssertEqual(texts(twice), ["海狗", "还够", "海沟"])
        XCTAssertTrue(AddedWords.load().isEmpty)
        XCTAssertTrue(RemovedWords.load().isEmpty)
        XCTAssertEqual(session.handle(.undo), .pass, "nothing of HAL's is left to undo")

        type(" ")
        XCTAssertTrue(engine.forgotten.isEmpty)
    }

    func testUndoTakesAWordApartAgain() {
        engine.lists = ["zhizhi": ["制止", "芷"], "zhi": ["只", "之", "芷"]]
        engine.lengths = ["芷": 3]
        type("zhizhi")
        press(Keysym.nextCandidate)
        _ = session.handle(.pin)
        _ = session.handle(.pin)

        let once = session.handle(.undo).state
        XCTAssertTrue(AddedWords.load().isEmpty)
        XCTAssertEqual(once?.composition?.text, "芷zhi")
        XCTAssertEqual(texts(once), ["芷", "只", "之"])
        let twice = session.handle(.undo).state
        XCTAssertEqual(twice?.composition?.text, "zhizhi")
        XCTAssertEqual(texts(twice), ["制止", "芷"])
        XCTAssertEqual(twice?.highlightedIndex, 1, "back on the character")
        XCTAssertEqual(session.handle(.undo), .pass)
    }

    func testUndoKeepsWhatWasTypedSince() {
        engine.lists = ["shi": ["是", "时", "事"], "shiq": ["事情", "时期"]]
        type("shi")
        press(Keysym.nextCandidate)
        _ = session.handle(.remove)
        type("q")
        let state = session.handle(.undo).state
        XCTAssertTrue(RemovedWords.load().isEmpty)
        XCTAssertEqual(texts(state), ["事情", "时期"])
        XCTAssertEqual(state?.highlightedIndex, 0, "the second word of another list is nobody's choice")
    }

    func testUndoEndsWithTheComposition() {
        engine.lists = ["haigou": ["海狗", "还够"]]
        type("haigou")
        _ = session.handle(.remove)
        type(" ")
        type("haigou")
        XCTAssertEqual(session.handle(.undo), .pass)
        XCTAssertEqual(RemovedWords.load(), ["海狗"])
    }

    // MARK: - Nothing to pick

    /// An address while it is typed: nothing on offer, but it must not trap the arrow keys.
    func testNavigationWithNothingToPickCommitsAndGoesToTheHostApp() {
        type("foo")
        let reply = session.handle(RimeKey(keysym: Keysym.previousCandidate))
        XCTAssertEqual(reply.state?.commitText, "foo")
        XCTAssertFalse(reply.isHandled)
        XCTAssertFalse(session.isComposing)
    }

    func testEditingWithNothingToPickGoesToTheEngine() {
        type("foo")
        XCTAssertEqual(press(Keysym.backSpace)?.composition?.text, "fo")
        XCTAssertEqual(press(Keysym.ret)?.commitText, "fo")
    }
}

final class CandidatePipelineTests: XCTestCase {
    private func arrange(_ words: [(String, String)], _ input: String,
                         _ candidates: [String] = ["次序", "词组", "词库"]) -> [CandidateSlot] {
        CandidatePipeline(processors: [
            AddedWordsProcessor(words: words.compactMap { AddedWord(input: $0.0, word: $0.1) })
        ]).arrange(candidates.map { Candidate(text: $0) }, input: input)
    }

    func testSlotsRememberWhereTheEngineKeepsThem() {
        XCTAssertEqual(arrange([("cizu", "词组")], "cizu").map(\.engineIndex), [1, 0, 2])
        XCTAssertEqual(arrange([("cizu", "词组")], "ciku").map(\.engineIndex), [0, 1, 2])
    }

    func testAnUnknownWordHasNoPlaceInTheEngine() {
        XCTAssertEqual(arrange([("cizu", "不在")], "cizu").map(\.engineIndex), [nil, 0, 1, 2])
    }

    func testSeparatorsAndCaseAreIgnored() {
        XCTAssertEqual(arrange([("CiZu", "词组")], "ci'zu").map(\.engineIndex), [1, 0, 2])
    }

    func testAWordTheEngineOffersTwiceIsShownOnce() {
        XCTAssertEqual(arrange([("cizu", "词组")], "cizu", ["次序", "词组", "词组"]).map(\.candidate.text),
                       ["词组", "次序"])
    }
}
