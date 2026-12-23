import Foundation
import XCTest

final class EnglishCompletionSessionTests: XCTestCase {
    func testThreeContinuousLettersBecomeEligibleForCompletion() {
        let session = EnglishCompletionSession()

        XCTAssertTrue(session.append("h", caretLocation: 10))
        XCTAssertTrue(session.append("e", caretLocation: 11))
        XCTAssertFalse(session.canRequestSuggestion)
        XCTAssertTrue(session.append("l", caretLocation: 12))

        XCTAssertEqual(session.prefix, "hel")
        XCTAssertTrue(session.canRequestSuggestion)
    }

    func testCaretJumpStartsANewWordInsteadOfLeakingTheOldPrefix() {
        let session = EnglishCompletionSession()
        _ = session.append("h", caretLocation: 10)
        _ = session.append("e", caretLocation: 11)

        _ = session.append("n", caretLocation: 40)

        XCTAssertEqual(session.prefix, "n")
        XCTAssertFalse(session.canRequestSuggestion)
    }

    func testBackspaceKeepsAContinuousPrefixButSelectionDeletionResets() {
        let session = EnglishCompletionSession()
        _ = session.append("h", caretLocation: 0)
        _ = session.append("e", caretLocation: 1)
        _ = session.append("l", caretLocation: 2)

        session.deleteBackward(caretLocation: 3, selectionLength: 0)
        XCTAssertEqual(session.prefix, "he")

        session.deleteBackward(caretLocation: 2, selectionLength: 2)
        XCTAssertEqual(session.prefix, "")
    }

    func testAcceptReplacesTheTypedPrefixAndClearsState() {
        let session = EnglishCompletionSession()
        _ = session.append("h", caretLocation: 0)
        _ = session.append("e", caretLocation: 1)
        _ = session.append("l", caretLocation: 2)
        session.updateSuggestions(["hel", "hello", "help", "held", "helmet"])

        XCTAssertEqual(session.suggestions, ["hello", "help", "held"])
        XCTAssertEqual(session.handleSuggestionKey(
            KeyEvent(keyCode: 0x30, characters: "\t", modifiers: []),
            selection: NSRange(location: 3, length: 0), visible: true
        ), .replace(text: "hello", range: NSRange(location: 0, length: 3)))
        XCTAssertEqual(session.prefix, "")
        XCTAssertTrue(session.suggestions.isEmpty)
    }

    func testCompletionPreservesTypedCapitalisation() {
        let title = EnglishCompletionSession()
        _ = title.append("H", caretLocation: 0)
        _ = title.append("e", caretLocation: 1)
        _ = title.append("l", caretLocation: 2)
        title.updateSuggestions(["hello"])

        let upper = EnglishCompletionSession()
        _ = upper.append("H", caretLocation: 0)
        _ = upper.append("E", caretLocation: 1)
        _ = upper.append("L", caretLocation: 2)
        upper.updateSuggestions(["hello"])

        XCTAssertEqual(title.suggestions, ["Hello"])
        XCTAssertEqual(upper.suggestions, ["HELLO"])
    }

    func testShiftTabSelectsOneOfThreeSuggestions() {
        let session = EnglishCompletionSession()
        _ = session.append("h", caretLocation: 0)
        _ = session.append("e", caretLocation: 1)
        _ = session.append("l", caretLocation: 2)
        session.updateSuggestions(["hello", "help", "held", "helmet"])

        _ = session.handleSuggestionKey(
            KeyEvent(keyCode: 0x30, characters: "\t", modifiers: .shift),
            selection: NSRange(location: 3, length: 0), visible: true
        )
        XCTAssertEqual(session.suggestions[session.highlightedIndex], "help")
        XCTAssertEqual(session.handleSuggestionKey(
            KeyEvent(keyCode: 0x30, characters: "\t", modifiers: []),
            selection: NSRange(location: 3, length: 0), visible: true
        ), .replace(text: "help", range: NSRange(location: 0, length: 3)))
    }

    func testShiftTabCyclesBackToTheFirstCandidate() {
        let session = EnglishCompletionSession()
        _ = session.append("h", caretLocation: 0)
        _ = session.append("e", caretLocation: 1)
        _ = session.append("l", caretLocation: 2)
        session.updateSuggestions(["hello", "help"])

        XCTAssertEqual(session.highlightedIndex, 0)
        let shiftTab = KeyEvent(keyCode: 0x30, characters: "\t", modifiers: .shift)
        _ = session.handleSuggestionKey(shiftTab,
                                       selection: NSRange(location: 3, length: 0), visible: true)
        XCTAssertEqual(session.highlightedIndex, 1)
        _ = session.handleSuggestionKey(shiftTab,
                                       selection: NSRange(location: 3, length: 0), visible: true)
        XCTAssertEqual(session.highlightedIndex, 0)
    }

    func testAClickTakesTheSuggestionUnderIt() {
        let session = EnglishCompletionSession()
        for (offset, letter) in ["h", "e", "l"].enumerated() { session.append(letter, caretLocation: 5 + offset) }
        session.updateSuggestions(["hello", "help"])

        XCTAssertNil(session.pick(2, selection: NSRange(location: 8, length: 0)))
        XCTAssertNil(session.pick(1, selection: NSRange(location: 20, length: 0)), "the caret has gone elsewhere")
        XCTAssertEqual(session.pick(1, selection: NSRange(location: 8, length: 0)),
                       .replace(text: "help", range: NSRange(location: 5, length: 3)))
        XCTAssertEqual(session.prefix, "")
    }

    func testPunctuationResetsTheWord() {
        let session = EnglishCompletionSession()
        _ = session.append("h", caretLocation: 0)
        _ = session.append("e", caretLocation: 1)

        XCTAssertFalse(session.append("_", caretLocation: 2))
        XCTAssertEqual(session.prefix, "")
    }
}

final class UserSettingsTests: XCTestCase {
    func testOldSettingsWithoutEnglishDelayUseTheFasterDefault() throws {
        let settings = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))

        XCTAssertEqual(settings.englishCompletionDelay,
                       UserSettings.defaultEnglishCompletionDelay)
    }

    func testEnglishDelayIsClampedToTheExposedRange() {
        XCTAssertEqual(UserSettings(englishCompletionDelay: -1).englishCompletionDelay, 0)
        XCTAssertEqual(UserSettings(englishCompletionDelay: 1).englishCompletionDelay, 0.3)
    }

    func testCandidatePageSizeDefaultsAndClamps() {
        XCTAssertEqual(UserSettings().candidatePageSize,
                       UserSettings.defaultCandidatePageSize)
        XCTAssertEqual(UserSettings(candidatePageSize: 2).candidatePageSize, 3)
        XCTAssertEqual(UserSettings(candidatePageSize: 12).candidatePageSize, 9)
        XCTAssertEqual(UserSettings(candidatePageSize: 7).candidatePageSize, 7)
    }

    func testCandidatePageSizeRoundTrips() throws {
        let settings = UserSettings(candidatePageSize: 8)
        let decoded = try JSONDecoder().decode(UserSettings.self,
                                               from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.candidatePageSize, 8)
    }

    func testLegacySettingsWithoutPageSizeDecodeToTheDefault() throws {
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.candidatePageSize, UserSettings.defaultCandidatePageSize)
    }

    func testLegacyFuzzyFlagMigratesToSeededSpellerRule() throws {
        let enabled = try JSONDecoder().decode(UserSettings.self,
                                               from: Data(#"{"fuzzyDinToDing":true}"#.utf8))
        let disabled = try JSONDecoder().decode(UserSettings.self,
                                                from: Data(#"{"fuzzyDinToDing":false}"#.utf8))
        let untouched = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))

        var expected = SpellerRule.dinToDing
        expected.isEnabled = true
        XCTAssertEqual(enabled.spellerRules, [expected])
        XCTAssertEqual(disabled.spellerRules, [SpellerRule.dinToDing])
        XCTAssertEqual(untouched.spellerRules, [SpellerRule.dinToDing])
    }

    func testSpellerRulesRoundTrip() throws {
        var rule = SpellerRule(input: "ing", match: "in$")
        rule.isEnabled = false
        let settings = UserSettings(spellerRules: [rule])

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: data)

        XCTAssertEqual(decoded.spellerRules, [rule])
    }

    func testSpellerRuleValidation() {
        XCTAssertTrue(SpellerRule.isValid(input: "din", match: "ding"))
        XCTAssertFalse(SpellerRule.isValid(input: "", match: "ding"))
        XCTAssertFalse(SpellerRule.isValid(input: "d/in", match: "ding"))
        XCTAssertFalse(SpellerRule.isValid(input: "d in", match: "d\ning"))
    }

    func testAsciiPhrasesDefaultAndRoundTrip() throws {
        let fresh = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(fresh.asciiPhrases, UserSettings.defaultAsciiPhrases)

        var settings = UserSettings()
        settings.asciiPhrases = ["e.g."]
        let decoded = try JSONDecoder().decode(UserSettings.self,
                                               from: try JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.asciiPhrases, ["e.g."])
    }
}
