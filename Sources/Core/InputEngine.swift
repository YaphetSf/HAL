/// Everything Core knows about an input engine. The only implementation is RimeEngine;
/// the protocol exists so Core never sees librime (PLAN.md §7.1).
///
/// Candidate indexes count through the engine's whole list: pages belong to `InputSession`
/// (D32).
protocol InputEngine {
    /// Feeds one key press to the engine.
    /// - Parameters:
    ///   - keysym: X11 keysym, which for printable ASCII is the character's own code point.
    ///   - modifiers: librime modifier mask.
    /// - Returns: nil when the engine had no use for the key.
    func process(keysym: Int32, modifiers: Int32) -> EngineUpdate?

    /// The engine's own candidates from `index` on; fewer than `count` only at the end.
    func candidates(from index: Int, count: Int) -> [Candidate]

    /// Makes `index` the candidate the engine itself would commit.
    func highlight(_ index: Int) -> EngineUpdate

    /// Picks the candidate at `index`.
    func select(_ index: Int) -> EngineUpdate

    /// Commits `word`, which the engine does not offer, in place of the current `input`.
    func commit(_ word: String) -> EngineUpdate

    /// Composes `input` anew, with `words` picked one after the other from its beginning and
    /// `after` behind the caret.
    func compose(_ input: String, after: String, picking words: [String]) -> EngineUpdate

    /// Drops what the engine learned about `word` from being typed as `input` (D29).
    func forget(_ word: String, input: String)
}

/// Where the engine stands after a key. The candidates are fetched separately, only as far
/// as anyone looks.
struct EngineUpdate: Equatable {
    /// nil when nothing is being composed.
    var composition: Composition?
    /// The text part of the input has been turned into already, and the letters that went
    /// into it.
    var picked = ""
    var pickedInput = ""
    /// What the candidates stand for: everything typed, or what is left of it once part has
    /// been picked.
    var input = ""
    /// Letters behind the caret, which the candidates leave alone.
    var after = ""
    /// The candidate the engine itself would commit.
    var highlightedIndex = 0
    /// Whether that candidate uses up all of `letters`.
    var coversInput = false
    /// Non-nil when this key produced text the client must insert.
    var commitText: String?

    static let idle = EngineUpdate()

    /// `input` up to the backquote behind which a radical is spelled (D25).
    var letters: String { String(input.prefix { $0 != "`" }) }
    /// Whether a radical narrows the list down.
    var isNarrowed: Bool { input.count > letters.count + 1 }
}
