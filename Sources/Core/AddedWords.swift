import Foundation

/// One word the user added (D25): composing exactly `input` puts `word` in front.
struct AddedWord: Codable, Equatable, Identifiable {
    /// Lowercase letters and digits only, the form codes are compared in.
    let input: String
    let word: String
    /// nil until the input method has looked at it. True when librime learned the word from
    /// HAL, which is then undone if the word goes; false when librime offers it by itself or
    /// cannot spell it with this code.
    var taught: Bool?

    var id: String { "\(input) \(word)" }

    init?(input: String, word: String, taught: Bool? = nil) {
        let code = Self.code(input)
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !word.isEmpty else { return nil }
        self.input = code
        self.word = word
        self.taught = taught
    }

    static func code(_ input: String) -> String {
        input.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

/// The words the user added, newest first. Like `RemovedWords` this file has two writers, the
/// input method on ⌘⇧↩ and the control center, and both re-read it right before writing.
enum AddedWords {
    /// Main-thread only, the same contract as `SettingsStore`.
    nonisolated(unsafe) private static let file = SharedFile<[AddedWord]>("AddedWords.json",
                                                                          fallback: [])

    static func load() -> [AddedWord] {
        file.load()
    }

    static func save(_ words: [AddedWord]) {
        file.save(words)
    }

    /// Puts the word in front of every other word for its code. Adding is also how a removed
    /// word comes back.
    static func add(_ word: AddedWord) {
        var word = word
        var words = load()
        if let index = words.firstIndex(where: { $0.id == word.id }) {
            word.taught = words.remove(at: index).taught
        }
        save([word] + words)
        RemovedWords.restore(word.word)
    }

    /// Notes what the input method found out about a word, unless it has gone meanwhile.
    static func settle(_ word: AddedWord, taught: Bool) {
        var words = load()
        guard let index = words.firstIndex(where: { $0.id == word.id }) else { return }
        words[index].taught = taught
        save(words)
    }

    static func remove(_ word: AddedWord) {
        save(load().filter { $0.id != word.id })
    }

    /// Until 0.1.5 the words lived in Settings.json as `weightedCandidates`, which no longer
    /// survives a save of that file. Both processes call this before anything else.
    static func adoptWeights() {
        struct Settings: Decodable {
            struct Weight: Decodable {
                var input: String
                var candidate: String
            }
            var weightedCandidates: [Weight]?
        }
        guard !file.exists,
              let data = try? Data(contentsOf: SettingsStore.url),
              let weights = (try? JSONDecoder().decode(Settings.self, from: data))?.weightedCandidates,
              !weights.isEmpty
        else { return }
        save(weights.compactMap { AddedWord(input: $0.input, word: $0.candidate) })
    }
}
