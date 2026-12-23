/// One candidate of the list the user sees, and where it comes from.
struct CandidateSlot: Equatable {
    var candidate: Candidate
    /// Its place in the engine's list; nil for a word only HAL knows (D25).
    var engineIndex: Int?
}

/// One step between the engine's list and the one the user sees (D32). Steps get the list as
/// far as it has been fetched and may be asked again once more of it is there, so a longer
/// list must arrange to the same beginning.
protocol CandidateProcessor {
    func arrange(_ slots: [CandidateSlot], input: String) -> [CandidateSlot]
}

struct CandidatePipeline {
    let processors: [CandidateProcessor]

    func arrange(_ candidates: [Candidate], input: String) -> [CandidateSlot] {
        let slots = candidates.enumerated().map { CandidateSlot(candidate: $1, engineIndex: $0) }
        return processors.reduce(slots) { $1.arrange($0, input: input) }
    }
}

/// The words the user removed with ⌘⇧⌫ (D29); the ones behind them move up.
struct RemovedWordsProcessor: CandidateProcessor {
    let words: Set<String>

    func arrange(_ slots: [CandidateSlot], input: String) -> [CandidateSlot] {
        slots.filter { !words.contains($0.candidate.text) }
    }
}

/// The words the user added for exactly this code come first (D25). One the engine offers
/// keeps its place there, so picking it is an ordinary pick; HAL supplies the others.
struct AddedWordsProcessor: CandidateProcessor {
    let words: [AddedWord]

    func arrange(_ slots: [CandidateSlot], input: String) -> [CandidateSlot] {
        let code = AddedWord.code(input)
        let front = words.filter { $0.input == code }.map(\.word)
        guard !front.isEmpty else { return slots }
        return front.map { word in
            slots.first { $0.candidate.text == word }
                ?? CandidateSlot(candidate: Candidate(text: word), engineIndex: nil)
        } + slots.filter { !front.contains($0.candidate.text) }
    }
}

/// The same letters twice in a row are mostly the same character twice, so what was picked for
/// the first ones is in front for the second.
struct RepeatedPickProcessor: CandidateProcessor {
    /// nil when it is not the same letters again.
    let text: String?

    func arrange(_ slots: [CandidateSlot], input: String) -> [CandidateSlot] {
        guard let index = slots.firstIndex(where: { $0.candidate.text == text }) else { return slots }
        var slots = slots
        slots.insert(slots.remove(at: index), at: 0)
        return slots
    }
}
