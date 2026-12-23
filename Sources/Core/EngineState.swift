/// One page of what the user should see. Produced by `InputSession`, consumed by the
/// renderer; nothing else crosses that boundary (PLAN.md §2.1).
struct EngineState: Equatable {
    struct Page: Hashable {
        var index: Int
        var hasPrev: Bool
        var hasNext: Bool

        static let none = Page(index: 0, hasPrev: false, hasNext: false)
    }

    /// nil when nothing is being composed.
    var composition: Composition?
    var candidates: [Candidate] = []
    var highlightedIndex = 0
    var page = Page.none
    /// Non-nil when this key produced text the client must insert.
    var commitText: String?
    /// Non-nil on the page a ⌘⇧⌫ produced (D29), so the renderer can animate the word out.
    var removal: CandidateRemoval?

    static let idle = EngineState()
}

struct Composition: Equatable {
    /// The text shown to the user while composing, e.g. "ni hao".
    var text: String
    /// Cursor position as a UTF-16 offset in `text`.
    var cursor: Int
}

/// The page as it was shown right before ⌘⇧⌫, and which of its slots went.
struct CandidateRemoval: Hashable {
    var candidates: [Candidate]
    var page: EngineState.Page
    var index: Int
    /// Counts removals in a session, so removing from an unchanged page still replays.
    var serial: Int
}

struct Candidate: Hashable {
    var text: String
    var comment: String?
}
