import XCTest

final class RimeSpellerPatchTests: XCTestCase {
    private var directory: URL!
    private var url: URL { RimeSpellerPatch.schemaPatchURL(in: directory) }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RimeSpellerPatchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    private func write(rules: [SpellerRule] = [], phrases: [String] = [],
                       removed: [String] = []) throws -> String {
        RimeSpellerPatch.write(settings: UserSettings(spellerRules: rules, asciiPhrases: phrases),
                               removedWords: removed, in: directory)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func modificationSecond() throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return Int(try XCTUnwrap(attributes[.modificationDate] as? Date).timeIntervalSince1970)
    }

    /// D32: without these two lines librime would page and pick by itself.
    func testTheMenuIsAlwaysHandedOver() throws {
        let content = try write()
        XCTAssertTrue(content.contains(#""menu/page_size": 1"#))
        XCTAssertTrue(content.contains(#""menu/alternative_select_keys": "\t1234567890""#))
        XCTAssertFalse(content.contains("speller/algebra"))
        XCTAssertFalse(content.contains("dictionary_exclude"))
    }

    func testWritesOnlyEnabledValidRulesAndPreservesForeignContent() throws {
        try """
        # my own patch, do not touch
        patch:
          "translator/enable_user_dict": true
        """.write(to: url, atomically: true, encoding: .utf8)

        let content = try write(rules: [
            SpellerRule(input: "din", match: "ding"),
            SpellerRule(input: "an", match: "ang$", isEnabled: false),
            SpellerRule(input: "ang", match: "an"),
            SpellerRule(input: "c", match: "a/b")
        ])
        XCTAssertTrue(content.contains("derive/^ding$/din/"))
        XCTAssertTrue(content.contains("derive/^an$/ang/"))
        XCTAssertFalse(content.contains("derive/ang$/an/"))
        XCTAssertFalse(content.contains("a/b"))
        XCTAssertTrue(content.hasPrefix("# my own patch, do not touch"))
    }

    func testStripsTheLegacyDinDingBlock() throws {
        try """
        # HAL fuzzy din-ding begin
        patch:
          "speller/algebra/+":
            - derive/^din$/ding/
        # HAL fuzzy din-ding end
        """.write(to: url, atomically: true, encoding: .utf8)

        let content = try write(rules: [SpellerRule(input: "ing", match: "in")])
        XCTAssertFalse(content.contains("din-ding"))
        XCTAssertTrue(content.contains("derive/^in$/ing/"))
    }

    /// D33: a redeploy interrupts typing, so nothing changed has to mean nothing written.
    func testOnlyAChangeIsWritten() {
        func write(_ removed: [String]) -> Bool {
            RimeSpellerPatch.write(settings: UserSettings(), removedWords: removed, in: directory)
        }
        XCTAssertTrue(write(["原神"]))
        XCTAssertFalse(write(["原神"]))
        XCTAssertTrue(write(["原神", "海狗"]))
        XCTAssertFalse(write(["原神", "海狗", "给"]), "one character never reaches the patch")
    }

    /// librime notices a change by its whole-second modification time.
    func testTwoChangesWithinASecondHaveDifferentTimes() throws {
        try write(removed: ["原神"])
        let first = try modificationSecond()
        try write(removed: ["海狗"])
        let second = try modificationSecond()
        try write(removed: ["次序"])
        XCTAssertGreaterThan(second, first)
        XCTAssertGreaterThan(try modificationSecond(), second)
    }

    func testAsciiPhrasesProduceRecognizerPatternInPatch() throws {
        let content = try write(phrases: ["e.g.", "etc."])
        let pattern = try XCTUnwrap(RimeSpellerPatch.recognizerPattern(forAsciiPhrases: ["e.g.", "etc."]))
        XCTAssertTrue(content.contains("recognizer/patterns/hal_ascii_pass"))
        XCTAssertTrue(content.contains(pattern.replacingOccurrences(of: "\\", with: "\\\\")))
    }

    func testRecognizerPatternMatchesEveryTypingPrefixOfAPhrase() throws {
        let pattern = try XCTUnwrap(RimeSpellerPatch.recognizerPattern(forAsciiPhrases: ["e.g."]))
        let regex = try NSRegularExpression(pattern: pattern)
        for prefix in ["e", "e.", "e.g", "e.g."] {
            let range = NSRange(prefix.startIndex..., in: prefix)
            XCTAssertNotNil(regex.firstMatch(in: prefix, range: range),
                            "prefix \(prefix) must full-match")
        }
        for other in ["x", "ex", "a.", "e.g.x", "E.G."] {
            let range = NSRange(other.startIndex..., in: other)
            XCTAssertNil(regex.firstMatch(in: other, range: range), "\(other) must not match")
        }
    }

    func testInvalidAsciiPhrasesAreRejected() {
        XCTAssertFalse(RimeSpellerPatch.isValidAsciiPhrase(".e.g"))
        XCTAssertFalse(RimeSpellerPatch.isValidAsciiPhrase("e g"))
        XCTAssertFalse(RimeSpellerPatch.isValidAsciiPhrase("e/g"))
        XCTAssertFalse(RimeSpellerPatch.isValidAsciiPhrase("e。g"))
        XCTAssertNil(RimeSpellerPatch.recognizerPattern(forAsciiPhrases: ["", "e g", ".x"]))
    }

    func testRemovedWordsBecomeTheDictionaryExcludeList() throws {
        XCTAssertTrue(try write(removed: ["L", "无双铭文", "给", "DC", "🙅‍♂️"]).contains("""
              "translator/dictionary_exclude":
                - "无双铭文"
                - "DC"
            # HAL speller rules end
            """))
    }

    /// One line YAML cannot parse would cost the whole patch.
    func testAWordIsWrittenAsAYamlString() throws {
        let content = try write(removed: ["'t", "[1]", #"a"b\c"#])
        XCTAssertTrue(content.contains(#"- "'t""#))
        XCTAssertTrue(content.contains(#"- "[1]""#))
        XCTAssertTrue(content.contains(#"- "a\"b\\c""#))
    }
}
