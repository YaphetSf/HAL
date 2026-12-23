import XCTest

/// The Words page's model: every change is on disk at once, and undo makes the opposite one.
@MainActor
final class WordsPageTests: XCTestCase {
    private var directory: URL!
    private let undo = UndoManager()

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hal-words-page-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        SettingsStore.directoryOverride = directory
        RemovedWords.save(["海狗", "西安"])
    }

    override func tearDown() async throws {
        SettingsStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func word(_ input: String, _ word: String, taught: Bool? = nil) throws -> AddedWord {
        try XCTUnwrap(AddedWord(input: input, word: word, taught: taught))
    }

    func testAnAddedWordCanBeTakenBackAndPutBack() throws {
        let lists = WordLists()
        let new = try word("cizu", "词组")
        lists.add(new, undo: undo)
        XCTAssertEqual(AddedWords.load(), [new])
        XCTAssertEqual(lists.added, [new])
        undo.undo()
        XCTAssertEqual(AddedWords.load(), [])
        XCTAssertEqual(lists.added, [])
        undo.redo()
        XCTAssertEqual(AddedWords.load(), [new])
    }

    func testAddingARemovedWordRestoresItUntilUndone() throws {
        let lists = WordLists()
        XCTAssertEqual(lists.removed, ["西安", "海狗"], "newest first")
        lists.add(try word("xian", "西安"), undo: undo)
        XCTAssertEqual(lists.removed, ["海狗"])
        undo.undo()
        XCTAssertEqual(lists.added, [])
        XCTAssertEqual(Set(RemovedWords.load()), ["海狗", "西安"])
    }

    func testADeletedWordComesBackToBeTaughtAgain() throws {
        AddedWords.add(try word("bj", "编辑", taught: true))
        let lists = WordLists()
        lists.delete(try XCTUnwrap(lists.added.first), undo: undo)
        XCTAssertEqual(AddedWords.load(), [])
        undo.undo()
        XCTAssertEqual(AddedWords.load(), [try word("bj", "编辑")])
    }

    func testTheCodeOfAWordCanBeChanged() throws {
        AddedWords.add(try word("bj", "编辑"))
        let lists = WordLists()
        let old = try XCTUnwrap(lists.added.first)
        lists.change(old, to: "B'J", undo: undo)
        lists.change(old, to: " ", undo: undo)
        XCTAssertFalse(undo.canUndo, "neither is a change")
        lists.change(old, to: "Bian Ji", undo: undo)
        XCTAssertEqual(AddedWords.load().map(\.input), ["bianji"])
        undo.undo()
        XCTAssertEqual(AddedWords.load().map(\.input), ["bj"])
    }

    func testARemovedWordCanBeRestored() {
        let lists = WordLists()
        lists.restore("西安", undo: undo)
        XCTAssertEqual(RemovedWords.load(), ["海狗"])
        undo.undo()
        XCTAssertEqual(RemovedWords.load(), ["海狗", "西安"])
    }

    func testWordsAreFoundByThemselvesAndByTheirPinyin() throws {
        for (input, text) in [("bj", "编辑"), ("jufeng", "锯缝"), ("schematics", "schematics")] {
            AddedWords.add(try word(input, text))
        }
        let lists = WordLists()
        XCTAssertEqual(lists.added(matching: "").count, 3)
        XCTAssertEqual(lists.added(matching: "缝").map(\.word), ["锯缝"])
        XCTAssertEqual(lists.added(matching: "ju").map(\.word), ["锯缝"])
        XCTAssertEqual(lists.added(matching: "MATIC").map(\.word), ["schematics"])
        XCTAssertEqual(lists.removed(matching: "xi'an"), ["西安"])
        XCTAssertEqual(lists.removed(matching: "狗"), ["海狗"])
        XCTAssertEqual(lists.removed(matching: "q"), [])
    }

    func testPinyinFollowsTheWordAndNotTheCharacter() {
        for (word, code) in ["银行": "yinhang", "重庆": "chongqing", "音乐": "yinyue", "厦门": "xiamen", "绿色": "lvse",
                             "没关系": "meiguanxi", "USB接口": "usbjiekou", "schematics": "schematics", "": ""] {
            XCTAssertEqual(WordLists.code(for: word), code, word)
        }
    }
}
