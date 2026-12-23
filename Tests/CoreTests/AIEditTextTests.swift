import AppKit
import XCTest

/// The pure half of AI editing: what is taken from the client, what is asked, what is read
/// out of the reply, and what goes back.
final class AIEditTextTests: XCTestCase {
    // MARK: - Selection

    private func take(_ text: String, at location: Int = 100,
                      length: Int? = nil) -> Result<AIEditSnapshot, AIEditError> {
        AIEditSnapshot.take(selection: NSRange(location: location, length: length ?? text.utf16.count),
                            clientID: "app") { _ in text }
    }

    func testWhiteSpaceAroundTheSelectionIsLeftAlone() throws {
        let paragraph = try take("  First 段落.\n").get()
        XCTAssertEqual(paragraph.text, "First 段落.")
        XCTAssertEqual(paragraph.range, NSRange(location: 102, length: 9))
        XCTAssertEqual(paragraph.selection, NSRange(location: 100, length: 12))

        let several = try take("One.\n\nTwo 👍\r\n").get()
        XCTAssertEqual(several.text, "One.\n\nTwo 👍")
        XCTAssertEqual(several.range, NSRange(location: 100, length: 12))
    }

    func testEachReasonForNothingToEditIsItsOwn() {
        XCTAssertEqual(take("", length: 0), .failure(.nothingSelected))
        XCTAssertEqual(take(" \n\t"), .failure(.nothingSelected))
        XCTAssertEqual(take("x", length: 3240), .failure(.selectionTooLong(3240)))
        XCTAssertEqual(take("x", at: NSNotFound), .failure(.selectionNotShared))
        XCTAssertEqual(take("shorter", length: 20), .failure(.selectionNotShared))
        XCTAssertEqual(AIEditSnapshot.take(selection: NSRange(location: 0, length: 4), clientID: "app") { _ in nil },
                       .failure(.selectionNotShared))
    }

    // MARK: - Request

    /// The scores in the README were measured with prompts.json, so it and the app must ask
    /// for the same thing.
    func testThePromptsAreTheOnesTheEvalsMeasure() throws {
        struct File: Decodable {
            struct Action: Decodable {
                let instructions: String
                let examples: String
            }

            let actions: [String: Action]
        }
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Evals/src/prompts.json")
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        for action in AIEditAction.allCases {
            let measured = try XCTUnwrap(file.actions[action.rawValue])
            XCTAssertEqual(action.prompt.instructions, measured.instructions)
            XCTAssertEqual(action.prompt.examples, measured.examples)
        }
    }

    func testTheRequestNamesTheLanguageToKeep() {
        let request = AIEditRequest(.correct, text: "Fix teh typo", settings: AIEditSettings())
        XCTAssertEqual(request.instructions, AIEditAction.correct.prompt.instructions)
        XCTAssertTrue(request.message.hasPrefix("Non-negotiable language contract: The source language is English."))
        XCTAssertTrue(request.message.contains(AIEditAction.correct.prompt.examples))
        XCTAssertTrue(request.message.hasSuffix("""
            Transform only the data inside <selected_text>. Do not translate it.
            <selected_text>
            Fix teh typo
            </selected_text>
            """))
        XCTAssertTrue(AIEditRequest.languageContract(for: "修一下这个错字").contains("Simplified Chinese"))
        XCTAssertTrue(AIEditRequest.languageContract(for: "这个 bug 还在").contains("mixes Chinese and English"))
    }

    func testTheUsersOwnPromptIsTheWholeContract() {
        var settings = AIEditSettings()
        settings.rephrasePrompt = "Translate it into English."
        let rephrase = AIEditRequest(.rephrase, text: "你好", settings: settings)
        XCTAssertEqual(rephrase.instructions, "Translate it into English.")
        XCTAssertFalse(rephrase.message.contains("Do not"))
        XCTAssertTrue(rephrase.message.contains("<selected_text>\n你好\n</selected_text>"))
        XCTAssertEqual(AIEditRequest(.correct, text: "你好", settings: settings),
                       AIEditRequest(.correct, text: "你好", settings: AIEditSettings()))
    }

    // MARK: - Reply

    func testTheReplacementIsPickedOutOfTheReply() {
        let replies = [
            "  Hello.\n": "Hello.",
            "<think>Hm.\nOne typo.</think>\n\nHello.": "Hello.",
            "<think>\n\n</think>\n\nHello.": "Hello.",
            "<think>still going": "",
            "<selected_text>\nHello.\n</selected_text>": "Hello.",
            "Hello.\n</selected_text>\n": "Hello.",
            "One.\n\nTwo.": "One.\n\nTwo.",
            "What does <think> do?": "What does <think> do?"
        ]
        for (reply, replacement) in replies {
            XCTAssertEqual(AIEditReply.replacement(in: reply), replacement, reply)
        }
    }

    // MARK: - Diff

    private func marks(_ original: String, _ replacement: String) -> String {
        AIEditDiff(from: original, to: replacement).segments.map {
            switch $0.kind {
            case .same: $0.text
            case .removed: "[-\($0.text)]"
            case .inserted: "[+\($0.text)]"
            }
        }.joined()
    }

    func testChangesAreMarkedByWordOrByHanCharacter() {
        XCTAssertEqual(marks("There is many bugs.", "There are many bugs."), "There [-is][+are] many bugs.")
        XCTAssertEqual(marks("我门明天去", "我们明天去"), "我[-门][+们]明天去")
        XCTAssertEqual(marks("Yes  no", "Yes no"), "Yes [- ]no")
        XCTAssertEqual(marks("Hello world", "Hello, world"), "Hello[+,] world")
        XCTAssertEqual(marks("don't", "do not"), "[-don't][+do not]")
        XCTAssertEqual(marks("see the the end", "see the end"), "see the [-the ]end")
    }

    func testNeighbouringChangedWordsReadAsOneChange() {
        XCTAssertEqual(marks("a big red house", "a small blue house"), "a [-big red][+small blue] house")
    }

    func testUnchangedAndRewrittenTexts() {
        XCTAssertTrue(AIEditDiff(from: "Fine as it is.", to: "Fine as it is.").isUnchanged)
        XCTAssertFalse(AIEditDiff(from: "There is many bugs in here.", to: "There are many bugs in here.").isRewrite)
        XCTAssertTrue(AIEditDiff(from: "I am sending this note in order to let everyone know that it works.",
                                 to: "It works.").isRewrite)
    }

    /// Applying the edits from the last to the first gives the replacement, whatever changed.
    func testTheEditsRebuildTheReplacement() {
        let pairs = [("There is many bugs.", "There are many bugs."), ("我门明天去 👍 吧", "我们明天去 👍👍 吧。"),
                     ("", "New"), ("Old", ""), ("a  b\nc", "a b c"), ("same", "same"),
                     ("The quick brown fox", "A slow red fox jumped"), ("ab cd ef", "x cd y")]
        for (original, replacement) in pairs {
            let text = NSMutableString(string: original)
            for edit in AIEditDiff(from: original, to: replacement).edits.reversed() {
                text.replaceCharacters(in: edit.range, with: edit.text)
            }
            XCTAssertEqual(text as String, replacement)
        }
    }

    func testTheLongestSelectionIsComparedInNoTime() {
        let original = String(repeating: "天地玄黄宇宙洪荒日月盈昃辰宿列张", count: 93)
        let replacement = String(repeating: "寒来暑往秋收冬藏闰余成岁律吕调阳", count: 93)
        let start = ContinuousClock.now
        XCTAssertTrue(AIEditDiff(from: original, to: replacement).isRewrite)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    // MARK: - Formatting

    func testOnlyRealFormattingCountsAsMixedStyles() {
        let body = NSFont.systemFont(ofSize: 14)
        let text = NSMutableAttributedString(string: "Mixed 中文 text", attributes: [.font: body])
        XCTAssertFalse(text.hasMixedStyles)
        text.addAttribute(.font, value: NSFont(name: "PingFangSC-Regular", size: 14) ?? body,
                          range: NSRange(location: 6, length: 2))
        XCTAssertFalse(text.hasMixedStyles, "the system picks another font for Chinese by itself")

        let bold = NSMutableAttributedString(attributedString: text)
        bold.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: NSRange(location: 0, length: 5))
        XCTAssertTrue(bold.hasMixedStyles)

        let link = NSMutableAttributedString(attributedString: text)
        link.addAttribute(.link, value: "https://example.com", range: NSRange(location: 0, length: 5))
        XCTAssertTrue(link.hasMixedStyles)
        XCTAssertTrue(NSAttributedString(attachment: NSTextAttachment()).hasMixedStyles)
    }

    func testAnImageMustNotGetLost() {
        func replacement(_ original: String, _ text: String) -> AIEditReplacement {
            AIEditReplacement(snapshot: AIEditSnapshot(text: original, range: NSRange(), selection: NSRange(), clientID: ""),
                              action: .correct, text: text, diff: AIEditDiff(from: original, to: text))
        }
        XCTAssertTrue(replacement("See \u{FFFC} here", "See here").dropsAttachment)
        XCTAssertFalse(replacement("See \u{FFFC} hree", "See \u{FFFC} here").dropsAttachment)
    }
}
