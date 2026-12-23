import XCTest

/// The two word lists as files: two processes write them, and one of them used to be part of
/// Settings.json.
final class WordListsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hal-word-lists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        SettingsStore.directoryOverride = directory
    }

    override func tearDown() {
        SettingsStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func word(_ input: String, _ word: String, taught: Bool? = nil) throws -> AddedWord {
        try XCTUnwrap(AddedWord(input: input, word: word, taught: taught))
    }

    /// What the other process does: writes behind this one's back.
    private func writeRaw(_ json: String, to name: String) throws {
        try Data(json.utf8).write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    func testCodeIsComparedWithoutSeparatorsAndCase() throws {
        XCTAssertEqual(try word(" Ci'Zu ", " 词组 ").input, "cizu")
        XCTAssertEqual(try word("cizu", " 词组 ").word, "词组")
        XCTAssertNil(AddedWord(input: "' ", word: "词组"))
        XCTAssertNil(AddedWord(input: "cizu", word: " "))
    }

    func testAddingPutsTheWordInFrontAndKeepsWhatIsKnownAboutIt() throws {
        AddedWords.add(try word("bj", "编辑", taught: true))
        AddedWords.add(try word("bj", "背景"))
        XCTAssertEqual(AddedWords.load().map(\.word), ["背景", "编辑"])
        AddedWords.add(try word("bj", "编辑", taught: false))
        XCTAssertEqual(AddedWords.load(), [try word("bj", "编辑", taught: true), try word("bj", "背景")])
    }

    func testAddingAWordBringsItBack() throws {
        RemovedWords.save(["西安", "海狗"])
        AddedWords.add(try word("xian", "西安"))
        XCTAssertEqual(RemovedWords.load(), ["海狗"])
    }

    func testTheOtherProcessIsHeardAtOnce() throws {
        RemovedWords.save(["海狗"])
        XCTAssertEqual(RemovedWords.load(), ["海狗"])
        // The same size, and most likely the same timestamp tick.
        try writeRaw(#"["西安"]"#, to: "RemovedWords.json")
        XCTAssertEqual(RemovedWords.load(), ["西安"])
    }

    func testAMissingListOfRemovedWordsMeansTheDefaults() {
        XCTAssertEqual(RemovedWords.load(), RemovedWords.defaults)
        RemovedWords.restore("原神")
        XCTAssertFalse(RemovedWords.load().contains("原神"))
        XCTAssertEqual(RemovedWords.load().count, RemovedWords.defaults.count - 1)
    }

    func testWeightsBecomeAddedWordsOnce() throws {
        try writeRaw("""
            {"candidatePageSize":6,"weightedCandidates":[
              {"id":"1","input":"Moyu","candidate":"摸鱼"},
              {"id":"2","input":"","candidate":"坏"},
              {"id":"3","input":"bj","candidate":"编辑"}]}
            """, to: "Settings.json")
        AddedWords.adoptWeights()
        XCTAssertEqual(AddedWords.load(), [try word("moyu", "摸鱼"), try word("bj", "编辑")])

        AddedWords.remove(try word("moyu", "摸鱼"))
        AddedWords.adoptWeights()
        XCTAssertEqual(AddedWords.load(), [try word("bj", "编辑")], "what was removed stays removed")
    }

    func testNothingToAdoptWritesNothing() throws {
        AddedWords.adoptWeights()
        try writeRaw(#"{"candidatePageSize":6}"#, to: "Settings.json")
        AddedWords.adoptWeights()
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("AddedWords.json").path))
    }
}
