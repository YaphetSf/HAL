import Foundation
import OSLog
import RimeBridge

private let log = Logger(subsystem: "com.hal.inputmethod", category: "engine")

/// One librime session. Everything HAL needs from librime about a composition goes through
/// here; the process itself, its deployment and its files are `RimeRuntime`'s.
///
/// Every `RIME_STRUCT` librime fills in has to be freed through librime's matching free
/// function, so each read below is paired with one.
final class RimeEngine: InputEngine {
    /// The input method's only session: one client composes at a time (D32), and it keeps the
    /// dictionary in memory between clients. Main-thread only, like `RimeRuntime.api`.
    nonisolated(unsafe) static let shared = RimeEngine()

    private var sessionID: RimeSessionId = 0

    deinit {
        guard sessionID != 0, let api = RimeRuntime.api else { return }
        _ = api.destroy_session(sessionID)
    }

    func process(keysym: Int32, modifiers: Int32) -> EngineUpdate? {
        guard let api = readyAPI(), api.process_key(sessionID, keysym, modifiers) != 0 else { return nil }
        return read(api)
    }

    func candidates(from index: Int, count: Int) -> [Candidate] {
        guard let api = readyAPI() else { return [] }
        var iterator = RimeCandidateListIterator()
        guard api.candidate_list_from_index(sessionID, &iterator, Int32(index)) != 0 else { return [] }
        defer { api.candidate_list_end(&iterator) }
        var candidates: [Candidate] = []
        while candidates.count < count, api.candidate_list_next(&iterator) != 0 {
            let item = iterator.candidate
            candidates.append(Candidate(text: item.text.map { String(cString: $0) } ?? "",
                                        comment: item.comment.map { String(cString: $0) }))
        }
        return candidates
    }

    func highlight(_ index: Int) -> EngineUpdate {
        guard let api = readyAPI() else { return .idle }
        _ = api.highlight_candidate(sessionID, index)
        return read(api)
    }

    func select(_ index: Int) -> EngineUpdate {
        guard let api = readyAPI() else { return .idle }
        _ = api.select_candidate(sessionID, index)
        return read(api)
    }

    func commit(_ word: String) -> EngineUpdate {
        guard let api = readyAPI() else { return EngineUpdate(commitText: word) }
        let position = position(api)
        api.clear_composition(sessionID)
        // Letters behind the caret were not part of the choice and go on being composed.
        if !position.after.isEmpty { _ = api.set_input(sessionID, position.after) }
        var update = read(api)
        update.commitText = position.picked + word
        return update
    }

    func compose(_ input: String, after: String, picking words: [String]) -> EngineUpdate {
        guard let api = readyAPI() else { return .idle }
        api.clear_composition(sessionID)
        _ = api.set_input(sessionID, input + after)
        for word in words {
            guard let index = index(of: word) else { break }
            _ = api.select_candidate(sessionID, index)
        }
        if !after.isEmpty { api.set_caret_pos(sessionID, input.utf8.count) }
        return read(api)
    }

    // MARK: - What librime learned

    /// Composes `word` once from the letters of `input`, so that librime learns it with the
    /// reading it finds there and uses it in sentences from then on (D25).
    /// - Returns: false when librime offers the word there by itself, or cannot spell it.
    func teach(_ word: String, input: String) -> Bool {
        guard let api = readyAPI(), api.set_input(sessionID, input) != 0 else { return false }
        defer { finishLearning(api) }
        guard !candidates(from: 0, count: InputSession.fetchSize).contains(where: { $0.text == word })
        else { return false }

        var rest = Substring(word)
        while !rest.isEmpty {
            let match = candidates(from: 0, count: Self.homophones).enumerated()
                .filter { !$0.element.text.isEmpty && rest.hasPrefix($0.element.text) }
                .max { $0.element.text.count < $1.element.text.count }
            guard let match else { return false }
            let update = select(match.offset)
            rest = rest.dropFirst(match.element.text.count)
            if rest.isEmpty { return update.commitText == word }
            guard update.composition != nil else { return false }
        }
        return false
    }

    func forget(_ word: String, input: String) {
        guard let api = readyAPI(), api.set_input(sessionID, input) != 0 else { return }
        defer { finishLearning(api) }
        guard let index = index(of: word) else { return }
        // librime answers true whether or not there was a learned entry to forget.
        _ = api.delete_candidate(sessionID, index)
    }

    /// The characters of a single syllable run into the hundreds.
    private static let homophones = 400

    private func index(of word: String) -> Int? {
        candidates(from: 0, count: Self.homophones).firstIndex { $0.text == word }
    }

    /// Brings librime's own dictionary in line with the added words: teaches the new ones and
    /// forgets those it only knew because of HAL. Only while nobody is composing (D33).
    func alignWords() {
        let words = AddedWords.load()
        let stillAdded = Set(words.map(\.word))
        for gone in Self.taught where !stillAdded.contains(gone.word) {
            forget(gone.word, input: gone.input)
        }
        for word in words where word.taught == nil {
            // Settled before it is tried: a word that takes librime down must not do so again
            // at every start.
            AddedWords.settle(word, taught: false)
            // Deleted and put back since the last time: librime still has it from HAL.
            let isStillTaught = Self.taught.contains { $0.id == word.id }
            if isStillTaught || teach(word.word, input: word.input) { AddedWords.settle(word, taught: true) }
        }
        Self.taught = AddedWords.load().filter { $0.taught == true }
    }

    /// As of the last `alignWords`, to notice the ones the control center has since removed.
    nonisolated(unsafe) private static var taught: [AddedWord] = []

    /// The first word after a start would otherwise wait for the dictionary to be read in.
    func warmUp() {
        guard let api = readyAPI() else { return }
        _ = api.set_input(sessionID, "nihao")
        _ = candidates(from: 0, count: InputSession.fetchSize)
        api.clear_composition(sessionID)
    }

    /// librime keeps the last thing it learned open for a moment, so that ⌫ right after a
    /// commit takes it back. An idle key it has no use for makes it final.
    private func finishLearning(_ api: RimeApi) {
        api.clear_composition(sessionID)
        _ = takeCommit(api)
        _ = api.process_key(sessionID, RimeKey.Keysym.ret, 0)
    }

    // MARK: - Session

    /// The API with a live session behind it. A redeploy drops every session (D33);
    /// rebuilding one costs at most a composition, which beats any alternative (D13).
    private func readyAPI() -> RimeApi? {
        guard let api = RimeRuntime.api else { return nil }
        if sessionID != 0, api.find_session(sessionID) != 0 { return api }
        sessionID = api.create_session()
        guard sessionID != 0 else {
            log.error("could not create a rime session")
            return nil
        }
        return api
    }

    // MARK: - Reading state

    private func read(_ api: RimeApi) -> EngineUpdate {
        var update = EngineUpdate(commitText: takeCommit(api))
        var context = RimeContext()
        rimeStructInit(&context)
        guard api.get_context(sessionID, &context) != 0 else { return update }
        defer { _ = api.free_context(&context) }
        guard context.composition.length > 0, let preedit = context.composition.preedit else { return update }

        let text = String(cString: preedit)
        let cursor = Int(context.composition.cursor_pos)
        update.composition = Composition(text: text, cursor: Self.utf16Offset(ofUTF8Byte: cursor, in: text))
        let position = position(api)
        (update.picked, update.pickedInput) = (position.picked, position.pickedInput)
        (update.input, update.after) = (position.input, position.after)
        update.highlightedIndex = Int(context.menu.page_no * context.menu.page_size
                                      + context.menu.highlighted_candidate_index)
        // No candidate reaches into the radical behind a backquote.
        update.coversInput = position.covered >= update.letters.utf8.count
        return update
    }

    /// Where the candidates stand in what was typed.
    private struct Position {
        /// Text that part of the input has already been turned into, and the letters of it.
        var picked = ""
        var pickedInput = ""
        /// The letters the candidates stand for.
        var input = ""
        /// Letters behind the caret.
        var after = ""
        /// How many letters of `input` the highlighted candidate uses up.
        var covered = 0
    }

    /// librime reports what the candidates cover in terms of the preedit, HAL needs it in
    /// letters typed. Behind the last pick the preedit is still one character per letter plus
    /// the spaces between syllables, so counting back from the end finds where they start.
    private func position(_ api: RimeApi) -> Position {
        var context = RimeContext()
        rimeStructInit(&context)
        guard api.get_context(sessionID, &context) != 0 else { return Position() }
        defer { _ = api.free_context(&context) }
        guard let preedit = context.composition.preedit,
              let typed = api.get_input(sessionID).map({ Array(String(cString: $0).utf8) })
        else { return Position() }

        let shown = Array(String(cString: preedit).utf8)
        let start = min(max(0, Int(context.composition.sel_start)), shown.count)
        let stop = min(max(start, Int(context.composition.sel_end)), shown.count)
        let lettersFrom = { (offset: Int) in shown[offset...].count { $0 != UInt8(ascii: " ") } }
        let begin = start == 0 ? 0 : max(0, typed.count - lettersFrom(start))
        let caret = min(Int(api.get_caret_pos(sessionID)), typed.count)
        // With the caret in front of everything librime offers candidates for all of it.
        let end = caret > begin ? caret : typed.count
        return Position(picked: String(decoding: shown[..<start], as: UTF8.self),
                        pickedInput: String(decoding: typed[..<begin], as: UTF8.self),
                        input: String(decoding: typed[begin..<end], as: UTF8.self),
                        after: String(decoding: typed[end...], as: UTF8.self),
                        covered: typed.count - lettersFrom(stop) - begin)
    }

    private func takeCommit(_ api: RimeApi) -> String? {
        var commit = RimeCommit()
        rimeStructInit(&commit)
        guard api.get_commit(sessionID, &commit) != 0 else { return nil }
        defer { _ = api.free_commit(&commit) }
        return commit.text.map { String(cString: $0) }
    }

    /// librime reports the caret as a byte offset into the UTF-8 preedit, while everything
    /// above wants an offset it can hand to AppKit. They only agree while the preedit is
    /// pure ASCII, which stops being true as soon as part of a phrase is picked.
    private static func utf16Offset(ofUTF8Byte byte: Int, in text: String) -> Int {
        let bytes = Array(text.utf8)
        guard byte > 0 else { return 0 }
        guard byte < bytes.count else { return text.utf16.count }
        return String(decoding: bytes[0..<byte], as: UTF8.self).utf16.count
    }
}
