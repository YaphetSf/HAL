import AppKit
import InputMethodKit

/// AI editing's dealings with the client: reading the selection when the panel opens, and
/// putting the result in its place.
///
/// IMK's `sender` cannot cross into the main actor, so the client is read out here and only
/// plain values go in (see the isolation note on `InputController`).
enum AIEditClient {
    static func open(client sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        let caret = InputController.caretRect(client: client)
        let clientID = InputController.clientID(client)
        let snapshot = AIEditSnapshot.take(selection: client.selectedRange(), clientID: clientID) {
            client.attributedSubstring(from: $0)?.string
        }
        let anchor = (try? snapshot.get()).flatMap { bounds(of: $0.range, client: client) } ?? caret
        MainActor.assumeIsolated {
            switch snapshot {
            case .success(let snapshot): AIEditController.shared.begin(snapshot, anchor: anchor)
            case .failure(let error): AIEditController.shared.fail(error, anchor: anchor)
            }
        }
    }

    /// What became of a key while the panel was open, or nil if the key is not the panel's.
    static func handle(_ event: NSEvent, client sender: Any!) -> Bool? {
        let key = InputController.keyEvent(from: event)
        let isRepeat = event.isARepeat
        return perform(MainActor.assumeIsolated { AIEditController.shared.handle(key, isRepeat: isRepeat) },
                       client: sender)
    }

    /// A click on the Return key in the panel.
    static func confirm(client sender: Any!) {
        _ = perform(MainActor.assumeIsolated { AIEditController.shared.confirm() }, client: sender)
    }

    static func close() {
        MainActor.assumeIsolated {
            if AIEditController.shared.state.phase != .hidden { AIEditController.shared.dismiss() }
        }
    }

    private static func perform(_ reply: AIEditController.KeyReply, client sender: Any!) -> Bool? {
        switch reply {
        case .pass:
            return nil
        case .swallow:
            return true
        case .apply(let replacement):
            let error = (sender as? IMKTextInput).map { apply(replacement, client: $0) } ?? .selectionChanged
            MainActor.assumeIsolated {
                if let error { AIEditController.shared.fail(error) } else { AIEditController.shared.dismiss() }
            }
            return true
        }
    }

    /// The model may have taken seconds, so everything it started from is checked again: the
    /// result must never land on another selection, another document or another app.
    private static func apply(_ replacement: AIEditReplacement, client: any IMKTextInput) -> AIEditError? {
        let snapshot = replacement.snapshot
        guard InputController.clientID(client) == snapshot.clientID,
              client.selectedRange() == snapshot.selection,
              let current = client.attributedSubstring(from: snapshot.range),
              current.string == snapshot.text
        else { return .selectionChanged }
        guard !replacement.dropsAttachment else { return .attachmentDropped }

        guard current.hasMixedStyles else {
            client.insertText(replacement.text, replacementRange: snapshot.range)
            return nil
        }
        // Only the words that changed, so bold text and links around them stay. From the end,
        // because an edit moves everything behind it.
        for edit in replacement.diff.edits.reversed() {
            client.insertText(edit.text, replacementRange: NSRange(location: snapshot.range.location + edit.range.location,
                                                                   length: edit.range.length))
        }
        return nil
    }

    /// The selection on screen, first to last character, so the panel hangs next to all of it.
    private static func bounds(of range: NSRange, client: any IMKTextInput) -> NSRect? {
        let ends = [range.location, range.upperBound - 1].map {
            client.firstRect(forCharacterRange: NSRange(location: $0, length: 1), actualRange: nil)
        }.filter { $0.height > 0 }
        guard let first = ends.first else { return nil }
        return ends.dropFirst().reduce(first) { $0.union($1) }
    }
}
