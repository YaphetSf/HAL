/// What became of a key press.
struct KeyReply: Equatable {
    /// What to draw, or nil when nothing changed.
    var state: EngineState?
    /// Whether HAL used the key up; if not, the host app gets it after `state` is drawn.
    var isHandled: Bool

    static let pass = KeyReply(state: nil, isHandled: false)
    static let swallow = KeyReply(state: nil, isHandled: true)

    static func draw(_ state: EngineState) -> KeyReply {
        KeyReply(state: state, isHandled: true)
    }
}

/// The composing/idle state machine. It owns the engine and the candidate list built on top
/// of the engine's own (D32), and decides what the front end has to render. Knows nothing
/// about IMK or librime.
///
/// There is one for the whole input method: only one client can be composing at a time, and
/// leaving a client finishes its composition.
final class InputSession {
    private typealias Keysym = RimeKey.Keysym

    /// How much of the engine's list is fetched at a time.
    static let fetchSize = 30

    private let engine: InputEngine
    /// Called whenever ⌘⇧⌫, ⌘⇧↩ or ⌘Z changed a word list.
    private let wordsDidChange: () -> Void

    private var update = EngineUpdate.idle
    /// The engine's list as far as anyone has looked, and what the user sees of it.
    private var fetched: [Candidate] = []
    private var isFetchedToTheEnd = true
    private var slots: [CandidateSlot] = []
    /// Index into `slots`; the page on display is the one it falls on.
    private var highlighted = 0
    /// What has been picked of this composition, piece by piece.
    private var picks: [Pick] = []

    /// This composition's word edits, so ⌘Z can take them back while it lasts.
    private var edits: [Edit] = []
    private var removals = 0

    private struct Pick: Equatable {
        var text: String
        /// The letters it was picked for.
        var input: String
        /// Whether ⌘⇧↩ took it, as part of the word being added.
        var isTaken = false
    }

    private struct Edit {
        /// Both lists and the composition as they were before.
        var added: [AddedWord]
        var removed: [String]
        var picks: [Pick]
        var input: String
        var highlighted: Int
        /// What librime has to forget once the composition is over.
        var forgotten: (word: String, input: String)?
    }

    init(engine: InputEngine, wordsDidChange: @escaping () -> Void = {}) {
        self.engine = engine
        self.wordsDidChange = wordsDidChange
    }

    var isComposing: Bool { update.composition != nil }

    func handle(_ key: RimeKey, isRepeat: Bool = false) -> KeyReply {
        guard isComposing else {
            guard !key.isCommand, key != .unused,
                  let next = engine.process(keysym: key.keysym, modifiers: key.mask)
            else { return .pass }
            return .draw(adopt(next))
        }
        switch key {
        // Held down, these would go through one word after the other.
        case _ where isRepeat && [.remove, .pin, .undo].contains(key): return .swallow
        case .remove: return .draw(removeHighlighted())
        case .pin: return .draw(pinHighlighted())
        case .undo: return undoEdit().map(KeyReply.draw) ?? .pass
        default: break
        }
        // Any other Command chord is the host app's (D10).
        guard !key.isCommand else { return .pass }

        if slots.isEmpty {
            if let reply = handleWithoutCandidates(key) { return reply }
        } else if key.typesBeyondASCII {
            // A mark librime does not have ends a word the way its own do.
            return KeyReply(state: commitEverything(), isHandled: false)
        } else if let state = moveHighlight(key) ?? commitLiteral(key) {
            return .draw(state)
        }

        var key = key
        // librime has no Shift+BackSpace binding, and a Shift still held is no reason to
        // ignore the key. Idle Shift+⌫ still reaches librime as it is.
        if key == RimeKey(keysym: Keysym.backSpace, mask: RimeKey.Mask.shift) { key.mask = 0 }

        // While composing the keyboard is HAL's: what librime has no use for goes nowhere (D9).
        guard key != .unused,
              let next = engine.process(keysym: key.keysym, modifiers: key.mask)
        else { return .swallow }

        // librime is set up to never pick or page by itself. A digit or a minus that made the
        // input longer belongs to it (R12, v1, cC1+2); otherwise it is meant for the list.
        if next.commitText == nil, next.input == update.input,
           let character = key.character, "0123456789-=".contains(character) {
            update = next
            return .draw(useOnList(character))
        }
        return .draw(adopt(next))
    }

    /// Commits what is on screen the way Return does: the client is going away or the mode is
    /// changing, and neither is a reason to lose what was typed (D9).
    func finish() -> EngineState? {
        guard isComposing else { return nil }
        let visible = update.composition?.text.filter { $0 != " " }
        return adopt(engine.process(keysym: Keysym.ret, modifiers: 0)
                     ?? EngineUpdate(commitText: visible))
    }

    /// A click on a candidate of the page on display.
    func pick(onPageIndex index: Int) -> EngineState? {
        let target = pageStart + index
        guard slots.indices.contains(target) else { return nil }
        return pick(target)
    }

    /// A click on one of the arrows beside the candidates.
    func turnPage(forward: Bool) -> EngineState? {
        guard !slots.isEmpty else { return nil }
        movePage(by: forward ? 1 : -1)
        return state()
    }

    // MARK: - The candidate list (D32)

    private var pageSize: Int { SettingsStore.load().candidatePageSize }
    private var pageStart: Int { highlighted / pageSize * pageSize }

    /// Takes over what the engine reports and rebuilds the list from it.
    private func adopt(_ next: EngineUpdate) -> EngineState {
        update = next
        trackPicks()
        rebuildList()
        // librime points past its first candidate only after ⌫ reopened a pick.
        highlighted = next.highlightedIndex == 0 ? 0 : position(ofEngineIndex: next.highlightedIndex)
        followHighlight()
        let state = state(commitText: next.commitText)
        if !isComposing { settleEdits() }
        return state
    }

    private func rebuildList() {
        fetched = []
        slots = []
        isFetchedToTheEnd = !isComposing
        // Before anything is arranged: an added word librime offers too is an ordinary pick.
        fetchMore()
        if let repeated {
            while !fetched.contains(where: { $0.text == repeated }), !isFetchedToTheEnd { fetchMore() }
        }
        reach(1)
    }

    private func fetchMore() {
        guard !isFetchedToTheEnd else { return }
        let more = engine.candidates(from: fetched.count, count: Self.fetchSize)
        fetched += more
        isFetchedToTheEnd = more.count < Self.fetchSize
        arrange()
    }

    /// Fetches until the list has `count` entries or the engine has no more.
    private func reach(_ count: Int) {
        while slots.count < count, !isFetchedToTheEnd { fetchMore() }
    }

    /// Applies the user's word lists to what has been fetched so far.
    private func arrange() {
        // A word HAL taught librime is still in this composition's list when the user takes
        // it back.
        let withdrawn = edits.compactMap(\.forgotten?.word)
        var processors: [CandidateProcessor] = [
            RemovedWordsProcessor(words: Set(RemovedWords.load() + withdrawn))
        ]
        // Next to a radical HAL has nothing to add: it does not know which words have it.
        if !update.isNarrowed {
            processors += [AddedWordsProcessor(words: AddedWords.load()),
                           RepeatedPickProcessor(text: repeated)]
        }
        slots = CandidatePipeline(processors: processors).arrange(fetched, input: update.input)
        // Nothing but removed words: an empty row would leave Space nothing to commit.
        if slots.isEmpty, isFetchedToTheEnd {
            slots = CandidatePipeline(processors: []).arrange(fetched, input: update.input)
        }
    }

    /// The last pick, when the same letters follow it. A lone initial says too little.
    private var repeated: String? {
        guard let last = picks.last, !update.isNarrowed else { return nil }
        let code = AddedWord.code(last.input)
        return code.count > 1 && code == AddedWord.code(update.letters) ? last.text : nil
    }

    /// The engine reports what has been picked as one text; the steps it grew by are the picks.
    private func trackPicks() {
        // ⌫ right after a pick reopens it.
        while !picks.isEmpty, !update.picked.hasPrefix(picks.map(\.text).joined()) { picks.removeLast() }
        let text = update.picked.dropFirst(picks.map(\.text).joined().count)
        guard !text.isEmpty else { return }
        let input = update.pickedInput.dropFirst(picks.map(\.input).joined().count)
        picks.append(Pick(text: String(text), input: String(input)))
    }

    /// Goes back to where just `picks` had been picked, with the whole list for the rest.
    private func recompose(picking picks: [Pick]) {
        self.picks = picks
        update = engine.compose(update.pickedInput + update.letters, after: update.after,
                                picking: picks.map(\.text))
        trackPicks()
        rebuildList()
    }

    private func position(ofEngineIndex index: Int) -> Int {
        reach(index + 1)
        return slots.firstIndex { $0.engineIndex == index } ?? 0
    }

    /// Keeps librime's highlight on the candidate the user sees highlighted, so punctuation,
    /// `[` and `]` act on that one. A literal has nowhere to put it.
    private func followHighlight() {
        guard slots.indices.contains(highlighted),
              let index = slots[highlighted].engineIndex,
              index != update.highlightedIndex
        else { return }
        update = engine.highlight(index)
    }

    private func state(commitText: String? = nil, removal: CandidateRemoval? = nil) -> EngineState {
        guard isComposing else { return EngineState(commitText: commitText) }
        let start = pageStart, size = pageSize
        reach(start + size + 1)
        let end = min(start + size, slots.count)
        return EngineState(composition: update.composition,
                           candidates: slots[start..<end].map(\.candidate),
                           highlightedIndex: highlighted - start,
                           page: slots.isEmpty ? .none : .init(index: start / size, hasPrev: start > 0,
                                                               hasNext: slots.count > end),
                           commitText: commitText, removal: removal)
    }

    /// The arrow and page keys, which librime never sees while there is a list to move in.
    private func moveHighlight(_ key: RimeKey) -> EngineState? {
        guard key.mask == 0 else { return nil }
        switch key.keysym {
        case Keysym.previousCandidate: move(to: highlighted - 1)
        case Keysym.nextCandidate: move(to: highlighted + 1)
        case Keysym.pageUp: movePage(by: -1)
        case Keysym.pageDown: movePage(by: 1)
        default: return nil
        }
        return state()
    }

    private func movePage(by pages: Int) {
        let target = highlighted + pages * pageSize
        reach(target + 1)
        // The last page may be shorter than the slot the highlight is in.
        let start = target / pageSize * pageSize
        move(to: slots.count > start ? min(target, slots.count - 1) : target)
    }

    /// Stops at both ends of the list.
    private func move(to target: Int) {
        reach(target + 1)
        guard slots.indices.contains(target) else { return }
        highlighted = target
        followHighlight()
    }

    private func useOnList(_ character: Character) -> EngineState {
        switch character {
        case "-": movePage(by: -1)
        case "=": movePage(by: 1)
        default:
            // 1–9 name the candidates on display.
            let target = pageStart + (character.wholeNumberValue ?? 0) - 1
            if character != "0", slots.indices.contains(target), target < pageStart + pageSize {
                return pick(target)
            }
        }
        followHighlight()
        return state()
    }

    private func pick(_ index: Int) -> EngineState {
        let slot = slots[index]
        return adopt(slot.engineIndex.map(engine.select) ?? engine.commit(slot.candidate.text))
    }

    /// Commits the highlighted candidate and whatever it leaves over.
    private func commitEverything() -> EngineState {
        var text = ""
        while isComposing {
            let left = update.input.count
            text += pick(highlighted).commitText ?? ""
            if isComposing, slots.isEmpty || update.input.count >= left {
                text += finish()?.commitText ?? ""
                break
            }
        }
        return EngineState(commitText: text)
    }

    /// The keys that act on "the current candidate" inside librime, which knows nothing of a
    /// literal (D25).
    private func commitLiteral(_ key: RimeKey) -> EngineState? {
        guard slots.indices.contains(highlighted), slots[highlighted].engineIndex == nil,
              let character = key.character
        else { return nil }
        let word = slots[highlighted].candidate.text
        switch character {
        case " ": return adopt(engine.commit(word))
        case "[": return adopt(engine.commit(String(word.prefix(1))))
        case "]": return adopt(engine.commit(String(word.suffix(1))))
        // More input, paging, or the @ that makes it an address.
        case "a"..."z", "A"..."Z", "0"..."9", "'", "`", "@", "-", "=": return nil
        default:
            let committed = engine.commit(word)
            var next = engine.process(keysym: key.keysym, modifiers: key.mask)
                ?? EngineUpdate(commitText: String(character))
            next.commitText = (committed.commitText ?? "") + (next.commitText ?? "")
            return adopt(next)
        }
    }

    /// Text is being composed that offers nothing to pick: an address, or a separator librime
    /// holds after a digit until it knows whether 3,000 or a sentence follows.
    private func handleWithoutCandidates(_ key: RimeKey) -> KeyReply? {
        let separator = update.composition.flatMap { $0.text.count == 1 ? $0.text.first : nil }
            .flatMap { ",.:".contains($0) ? $0 : nil }
        if let character = key.character {
            // Letters mean Chinese follows, where the comma and the colon are full width;
            // the period stays as it is for "1.首先". Typing the separator a second time is
            // how librime is told.
            guard let separator, separator != ".", character.isLetter,
                  let resolved = engine.process(keysym: Int32(separator.asciiValue ?? 0), modifiers: 0),
                  var next = engine.process(keysym: key.keysym, modifiers: key.mask)
            else { return nil }
            next.commitText = (resolved.commitText ?? "") + (next.commitText ?? "")
            return .draw(adopt(next))
        }
        switch key.keysym {
        case Keysym.backSpace, Keysym.escape: return nil
        // On a held separator Return is the host app's newline, not the end of a word.
        case Keysym.ret where separator == nil: return nil
        default: return KeyReply(state: finish(), isHandled: false)
        }
    }

    // MARK: - Word lists (D25, D29)

    /// ⌘⇧⌫. A word that is here because the user added it stops being added; any other joins
    /// the removed words. When librime keeps an added word in the very same place, taking it
    /// back would look like nothing happened, so it goes for good.
    private func removeHighlighted() -> EngineState {
        guard slots.indices.contains(highlighted) else { return state() }
        let shown = state()
        let word = slots[highlighted].candidate.text
        let input = update.letters
        let added = AddedWords.load().first { $0.input == AddedWord.code(input) && $0.word == word }

        rememberForUndo()
        if let added {
            AddedWords.remove(added)
            if added.taught == true { forgetLater(word, input: input) }
            arrange()
        }
        if slots.indices.contains(highlighted), slots[highlighted].candidate.text == word {
            RemovedWords.add(word)
            forgetLater(word, input: input)
            arrange()
        }
        reach(highlighted + 1)
        highlighted = max(0, min(highlighted, slots.count - 1))
        followHighlight()
        wordsDidChange()

        removals += 1
        return state(removal: CandidateRemoval(candidates: shown.candidates, page: shown.page,
                                               index: shown.highlightedIndex, serial: removals))
    }

    /// ⌘⇧↩. The highlighted candidate comes first for this code from now on. One that leaves
    /// part of the input over is the beginning of a word nobody offers: it is picked, and the
    /// ⌘⇧↩ that uses up the input adds the whole word.
    private func pinHighlighted() -> EngineState {
        guard slots.indices.contains(highlighted) else { return state() }
        let slot = slots[highlighted]
        if let index = slot.engineIndex {
            // librime's highlight does not move while the caret is in front of everything.
            guard index == update.highlightedIndex else { return state() }
            guard update.coversInput else { return takeHighlighted() }
        }

        let beginning = beginning(of: slot.candidate.text)
        // Whether librime offers a word put together here is for `alignWords` to find out.
        guard let word = AddedWord(input: beginning.map(\.input).joined() + update.letters,
                                   word: beginning.map(\.text).joined() + slot.candidate.text,
                                   taught: beginning.isEmpty ? false : nil)
        else { return state() }
        let isInPlace = beginning.isEmpty && !update.isNarrowed
        if isInPlace, AddedWords.load().first(where: { $0.input == word.input })?.id == word.id {
            return state()
        }
        rememberForUndo()
        AddedWords.add(word)
        if isInPlace { arrange() } else { recompose(picking: picks.dropLast(beginning.count)) }
        highlighted = 0
        followHighlight()
        wordsDidChange()
        return state()
    }

    private func takeHighlighted() -> EngineState {
        rememberForUndo()
        let state = pick(highlighted)
        if let last = picks.indices.last { picks[last].isTaken = true }
        return state
    }

    /// The picks that make one word with `text`: what ⌘⇧↩ took, and characters picked one by
    /// one in front of another.
    private func beginning(of text: String) -> [Pick] {
        picks.reversed().prefix { $0.isTaken || ($0.text.count == 1 && text.count == 1) }.reversed()
    }

    private func rememberForUndo() {
        edits.append(Edit(added: AddedWords.load(), removed: RemovedWords.load(),
                          picks: picks, input: update.input, highlighted: highlighted))
    }

    /// ⌘Z, only as long as this composition has an edit to take back.
    private func undoEdit() -> EngineState? {
        guard let edit = edits.popLast() else { return nil }
        AddedWords.save(edit.added)
        RemovedWords.save(edit.removed)
        if picks == edit.picks { arrange() } else { recompose(picking: edit.picks) }
        // Behind other letters the highlight would be on a word nobody chose.
        let target = update.input == edit.input ? edit.highlighted : 0
        reach(target + 1)
        highlighted = max(0, min(target, slots.count - 1))
        followHighlight()
        wordsDidChange()
        return state()
    }

    private func forgetLater(_ word: String, input: String) {
        edits[edits.count - 1].forgotten = (word, input)
    }

    /// The composition is over, so its edits can no longer be taken back.
    private func settleEdits() {
        edits.compactMap(\.forgotten).forEach { engine.forget($0.word, input: $0.input) }
        edits = []
    }
}
