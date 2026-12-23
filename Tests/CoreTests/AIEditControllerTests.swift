import XCTest

/// The panel's steps and keys against a scripted engine (D27).
@MainActor
final class AIEditControllerTests: XCTestCase {
    private var engine = ScriptedEngine()
    private var settings = AIEditSettings()

    override func setUp() async throws {
        engine = ScriptedEngine()
        settings = AIEditSettings()
    }

    private func makeController(open: Bool = true) -> AIEditController {
        let controller = AIEditController(settings: { [self] in settings }, engine: { [self] _ in engine })
        if open { controller.begin(Self.snapshot, anchor: Self.anchor) }
        return controller
    }

    // MARK: - Running

    func testOpeningWarmsTheEngineUpAndWaitsForAChoice() {
        let controller = makeController()
        XCTAssertEqual(controller.state.phase, .choosing)
        XCTAssertEqual(controller.state.anchor, Self.anchor)
        XCTAssertTrue(controller.state.canRun)
        XCTAssertEqual(engine.preparations, 1)
        XCTAssertTrue(engine.requests.isEmpty)
    }

    func testTheReplyShowsWhileItIsWrittenAndThenAsAResult() async {
        let controller = makeController()
        XCTAssertEqual(controller.handle(Self.one, isRepeat: false), .swallow)
        XCTAssertEqual(engine.requests, [AIEditRequest(.correct, text: "Hello wrold", settings: settings)])

        engine.write("Hello")
        await controller.reaches { $0.reply == "Hello" }
        XCTAssertEqual(controller.state.phase, .generating)
        XCTAssertNil(controller.state.diff)

        engine.write("Hello world")
        engine.finish()
        await controller.reaches { $0.phase == .result }
        XCTAssertEqual(controller.state.reply, "Hello world")
        XCTAssertEqual(controller.state.diff, AIEditDiff(from: "Hello wrold", to: "Hello world"))
    }

    func testFailuresSayWhatHappenedAndCanBeRetried() async {
        let controller = makeController()
        controller.select(.correct)
        engine.finish(throwing: AIEditError.cutShort)
        await controller.reaches { $0.phase == .failure }
        XCTAssertEqual(controller.state.message, "The model stopped before the end")

        XCTAssertEqual(controller.handle(Self.two, isRepeat: false), .swallow)
        XCTAssertEqual(controller.state.phase, .generating)
        XCTAssertEqual(controller.state.action, .rephrase)
    }

    func testAReplyOfNothingButThinkingIsNotAResult() async {
        let controller = makeController()
        controller.select(.correct)
        engine.write("<think>The user wants")
        engine.write("<think>The user wants a proofread.</think>\n")
        engine.finish()
        await controller.reaches { $0.phase == .failure }
        XCTAssertEqual(controller.state.message, AIEditError.onlyThinking.localizedDescription)
    }

    func testSilenceEndsARunButSlowWritingDoesNot() async {
        settings.timeout = 0.2
        let controller = makeController()
        controller.select(.correct)
        for text in ["H", "He", "Hel", "Hell"] {
            try? await Task.sleep(for: .milliseconds(80))
            engine.write(text)
            await controller.reaches { $0.reply == text }
        }
        XCTAssertEqual(controller.state.phase, .generating, "0.32 s in all, but never 0.2 s of silence")
        await controller.reaches { $0.phase == .failure }
        XCTAssertEqual(controller.state.message, "No answer in 0 s")
        await fulfillment(of: [engine.cancelled], timeout: 2)
    }

    // MARK: - Keys

    func testReturnAppliesOnlyAFinishedResult() async {
        let controller = makeController()
        controller.select(.correct)
        XCTAssertEqual(controller.handle(Self.enter, isRepeat: false), .swallow,
                       "in the document it would replace the selection with a line break")
        XCTAssertEqual(controller.state.phase, .generating)

        engine.write("Hello world")
        engine.finish()
        await controller.reaches { $0.phase == .result }
        XCTAssertEqual(controller.handle(Self.enter, isRepeat: false),
                       .apply(AIEditReplacement(snapshot: Self.snapshot, action: .correct, text: "Hello world",
                                                diff: AIEditDiff(from: "Hello wrold", to: "Hello world"))))
    }

    func testReturnJustClosesAnUnchangedResultOrAFailure() async {
        let controller = makeController()
        controller.select(.correct)
        engine.write("Hello wrold")
        engine.finish()
        await controller.reaches { $0.phase == .result }
        XCTAssertEqual(controller.handle(Self.enter, isRepeat: false), .swallow)
        XCTAssertEqual(controller.state.phase, .hidden)

        controller.fail(.nothingSelected, anchor: Self.anchor)
        XCTAssertFalse(controller.state.canRun)
        XCTAssertEqual(controller.handle(Self.enter, isRepeat: false), .swallow)
        XCTAssertEqual(controller.state.phase, .hidden)
    }

    func testTheOtherActionReplacesTheRunInFlight() async {
        let controller = makeController()
        controller.select(.correct)
        XCTAssertEqual(controller.handle(Self.two, isRepeat: false), .swallow)
        await fulfillment(of: [engine.cancelled], timeout: 2)
        XCTAssertEqual(controller.state.phase, .generating)
        XCTAssertEqual(controller.state.action, .rephrase)
        XCTAssertEqual(engine.requests.count, 2)
    }

    func testAHeldKeyStaysThePanelsEvenAfterItCloses() {
        let controller = makeController()
        XCTAssertEqual(controller.handle(Self.one, isRepeat: false), .swallow)
        XCTAssertEqual(controller.handle(Self.one, isRepeat: true), .swallow)
        XCTAssertEqual(engine.requests.count, 1)

        XCTAssertEqual(controller.handle(Self.escape, isRepeat: false), .swallow)
        XCTAssertEqual(controller.state.phase, .hidden)
        XCTAssertEqual(controller.handle(Self.escape, isRepeat: true), .swallow)
        XCTAssertEqual(controller.handle(Self.escape, isRepeat: false), .pass, "a new press is the host's")
        XCTAssertEqual(controller.handle(Self.escape, isRepeat: true), .pass)
    }

    func testTypingAndShortcutsCloseThePanelAndGoToTheHost() async {
        let others = [Self.key(0x00, "a"), Self.key(0x12, "!", .shift), Self.key(0x12, "1", .command),
                      Self.key(0x24, "\r", .command), Self.key(0x7B, nil), Self.key(0x35, nil, .control)]
        for key in others {
            let controller = makeController()
            controller.select(.correct)
            XCTAssertEqual(controller.handle(key, isRepeat: false), .pass)
            XCTAssertEqual(controller.state, AIEditController.State())
            await fulfillment(of: [engine.cancelled], timeout: 2)
            engine = ScriptedEngine()
        }
    }

    func testOptionIsIgnoredBecauseItOpenedThePanel() {
        let controller = makeController()
        XCTAssertEqual(controller.handle(Self.key(0x12, "\u{a1}", .option), isRepeat: false), .swallow)
        XCTAssertEqual(controller.state.phase, .generating)
    }

    func testAClosedPanelTakesNoKeys() {
        let controller = makeController(open: false)
        for key in [Self.one, Self.two, Self.enter, Self.escape] {
            XCTAssertEqual(controller.handle(key, isRepeat: false), .pass)
        }
        XCTAssertFalse(controller.select(.correct))
    }

    func testANewSelectionStartsOver() async {
        let controller = makeController()
        controller.select(.correct)
        controller.begin(Self.snapshot, anchor: Self.anchor)
        await fulfillment(of: [engine.cancelled], timeout: 2)
        XCTAssertEqual(controller.state.phase, .choosing)
    }

    // MARK: - Fixtures

    private static let snapshot = AIEditSnapshot(text: "Hello wrold", range: NSRange(location: 3, length: 11),
                                                 selection: NSRange(location: 3, length: 12),
                                                 clientID: "com.example.editor")
    private static let anchor = CGRect(x: 10, y: 20, width: 80, height: 17)
    private static let one = key(0x12, "1"), two = key(0x13, "2"), enter = key(0x24, "\r"), escape = key(0x35, "\u{1b}")

    private static func key(_ code: UInt16, _ characters: String?, _ modifiers: KeyEvent.Modifiers = []) -> KeyEvent {
        KeyEvent(keyCode: code, characters: characters, modifiers: modifiers)
    }
}

/// Writes what the test tells it to. Used from the main actor only.
private final class ScriptedEngine: AIEditEngine {
    nonisolated(unsafe) private(set) var preparations = 0
    nonisolated(unsafe) private(set) var requests: [AIEditRequest] = []
    nonisolated(unsafe) private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    let cancelled = {
        let expectation = XCTestExpectation(description: "the run is cancelled")
        expectation.assertForOverFulfill = false
        return expectation
    }()

    func prepare() { preparations += 1 }

    func edit(_ request: AIEditRequest) -> AsyncThrowingStream<String, Error> {
        requests.append(request)
        return AsyncThrowingStream { continuation in
            self.continuation = continuation
            continuation.onTermination = { [cancelled] reason in
                if case .cancelled = reason { cancelled.fulfill() }
            }
        }
    }

    func write(_ text: String) { continuation?.yield(text) }
    func finish(throwing error: Error? = nil) { continuation?.finish(throwing: error) }
}

@MainActor
private extension AIEditController {
    /// Waits for the state the run in flight should lead to.
    func reaches(_ isReached: @escaping (State) -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        guard !isReached(state) else { return }
        let reached = XCTestExpectation(description: "state")
        reached.assertForOverFulfill = false
        onChange = { if isReached($0) { reached.fulfill() } }
        let result = await XCTWaiter().fulfillment(of: [reached], timeout: 2)
        XCTAssertEqual(result, .completed, "still at \(state)", file: file, line: line)
        onChange = nil
    }
}
