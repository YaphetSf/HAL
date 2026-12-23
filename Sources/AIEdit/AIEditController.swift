import Foundation
import OSLog

private let log = Logger(subsystem: "com.hal.inputmethod", category: "ai-edit")

/// AI editing from "the user made a selection" to "here is the text to insert" (D27): which
/// step the panel is on, the run in flight, and what each key means meanwhile. Knows nothing
/// about IMK or windows; the input controller feeds it keys and the panel draws `state`.
@MainActor
final class AIEditController {
    static let shared = AIEditController()

    enum Phase: Equatable {
        case hidden, choosing, generating, result, failure
    }

    struct State: Equatable {
        var phase: Phase = .hidden
        var action: AIEditAction?
        /// The model's text, as far as it has got.
        var reply = ""
        /// Set together with the result.
        var diff: AIEditDiff?
        var message = ""
        /// Whether there is a selection an action could run on.
        var canRun = false
        /// Around the selected text, in screen coordinates.
        var anchor = CGRect.zero
    }

    enum KeyReply: Equatable, Sendable {
        /// Not the panel's, which has closed if it was open: whoever starts typing is done
        /// with it.
        case pass
        case swallow
        case apply(AIEditReplacement)
    }

    private(set) var state = State() {
        didSet { if state != oldValue { onChange?(state) } }
    }
    var onChange: ((State) -> Void)?

    private let settings: () -> AIEditSettings
    private let engine: (AIEditSettings) -> any AIEditEngine
    private var snapshot: AIEditSnapshot?
    private var run: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var lastText = ContinuousClock.now
    /// The key the panel took last. Still held down, it goes on being the panel's, also after
    /// the panel has closed.
    private var heldKeyCode: UInt16?

    init(settings: @escaping () -> AIEditSettings = { SettingsStore.load().aiEdit },
         engine: @escaping (AIEditSettings) -> any AIEditEngine = AIEditEngineFactory.active) {
        self.settings = settings
        self.engine = engine
    }

    /// Opens the panel on a selection.
    func begin(_ snapshot: AIEditSnapshot, anchor: CGRect) {
        stop()
        self.snapshot = snapshot
        state = State(phase: .choosing, canRun: true, anchor: anchor)
        engine(settings()).prepare()
    }

    /// Opens the panel to say why there is nothing to edit, or turns the open one into that.
    func fail(_ error: AIEditError, anchor: CGRect? = nil) {
        stop()
        if anchor != nil { snapshot = nil }
        var next = state
        next.phase = .failure
        next.message = error.localizedDescription
        next.canRun = snapshot != nil
        next.anchor = anchor ?? state.anchor
        state = next
    }

    func dismiss() {
        stop()
        snapshot = nil
        state = State()
    }

    func handle(_ key: KeyEvent, isRepeat: Bool) -> KeyReply {
        if isRepeat, key.keyCode == heldKeyCode { return .swallow }
        heldKeyCode = nil
        guard state.phase != .hidden else { return .pass }
        let reply = reply(to: key)
        if reply == .pass { dismiss() } else { heldKeyCode = key.keyCode }
        return reply
    }

    /// Option is ignored: it is often still held from the chord that opened the panel.
    private func reply(to key: KeyEvent) -> KeyReply {
        guard key.modifiers.isDisjoint(with: [.command, .control, .shift]) else { return .pass }
        switch key.keyCode {
        case 0x35: // Escape
            dismiss()
            return .swallow
        case 0x12, 0x53: // 1, also on the keypad
            return select(.correct) ? .swallow : .pass
        case 0x13, 0x54: // 2
            return select(.rephrase) ? .swallow : .pass
        case 0x24, 0x4C: // Return, Enter
            return confirm()
        default:
            return .pass
        }
    }

    /// Return: takes the result, or closes a panel that has nothing more to give. It never
    /// reaches the document while one is open, where it would replace the selection.
    func confirm() -> KeyReply {
        switch state.phase {
        case .hidden, .choosing:
            return .pass
        case .generating:
            return .swallow
        case .failure:
            dismiss()
            return .swallow
        case .result:
            guard let snapshot, let action = state.action, let diff = state.diff, !diff.isUnchanged else {
                dismiss()
                return .swallow
            }
            return .apply(AIEditReplacement(snapshot: snapshot, action: action, text: state.reply, diff: diff))
        }
    }

    /// Runs an action on the selection, in place of one that is running or done.
    @discardableResult
    func select(_ action: AIEditAction) -> Bool {
        guard let snapshot else { return false }
        stop()
        // Read once per run, so provider and prompt belong together (D28).
        let settings = settings()
        let replies = engine(settings).edit(AIEditRequest(action, text: snapshot.text, settings: settings))
        state = State(phase: .generating, action: action, canRun: true, anchor: state.anchor)

        let start = ContinuousClock.now
        func finished(_ outcome: String) {
            let elapsed = (ContinuousClock.now - start) / .milliseconds(1)
            log.info("\(action.rawValue, privacy: .public) \(settings.provider.rawValue, privacy: .public) in=\(snapshot.text.count) \(Int(elapsed)) ms: \(outcome, privacy: .public)")
        }
        lastText = start
        run = Task {
            do {
                var reply = ""
                for try await text in replies {
                    guard !Task.isCancelled else { return }
                    lastText = .now
                    reply = text
                    state.reply = AIEditReply.replacement(in: text)
                }
                guard !Task.isCancelled else { return }
                let text = AIEditReply.replacement(in: reply)
                guard !text.isEmpty else {
                    throw reply.contains("<think>") ? AIEditError.onlyThinking : .emptyReply
                }
                watchdog?.cancel()
                var next = state
                next.phase = .result
                next.diff = AIEditDiff(from: snapshot.text, to: text)
                state = next
                finished("out=\(text.count)")
            } catch {
                guard !Task.isCancelled else { return }
                finished("failed")
                fail(error as? AIEditError ?? .model(error.localizedDescription))
            }
        }
        // A model may take its time, but not without writing anything.
        watchdog = Task {
            let limit = Duration.seconds(settings.timeout)
            while !Task.isCancelled {
                let silence = ContinuousClock.now - lastText
                guard silence < limit else {
                    finished("timed out")
                    return fail(.noAnswer(seconds: Int(settings.timeout)))
                }
                try? await Task.sleep(for: limit - silence)
            }
        }
        return true
    }

    private func stop() {
        run?.cancel()
        run = nil
        watchdog?.cancel()
        watchdog = nil
    }
}
