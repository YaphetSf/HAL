import Foundation
import Observation

/// The words the user added and removed (D25, D29), as the Words page shows them. Every
/// change is written at once, told to the input method, and can be undone.
@MainActor @Observable
final class WordLists {
    /// Newest first, both of them.
    private(set) var added: [AddedWord] = []
    private(set) var removed: [String] = []
    private var codes: [String: String] = [:]

    init() {
        reload()
        // ⌘⇧↩ and ⌘⇧⌫ while the page is open.
        SharedChange.inputMethod.observe { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func reload() {
        added = AddedWords.load()
        removed = RemovedWords.load().reversed()
        for word in removed where codes[word] == nil { codes[word] = Self.code(for: word) }
    }

    /// Finds a word by itself or by the way it is typed.
    func added(matching query: String) -> [AddedWord] {
        let code = AddedWord.code(query)
        return query.isEmpty ? added : added.filter {
            $0.word.localizedCaseInsensitiveContains(query) || !code.isEmpty && $0.input.hasPrefix(code)
        }
    }

    func removed(matching query: String) -> [String] {
        let code = AddedWord.code(query)
        return query.isEmpty ? removed : removed.filter {
            $0.localizedCaseInsensitiveContains(query) || !code.isEmpty && codes[$0]?.hasPrefix(code) == true
        }
    }

    // MARK: Changes

    func add(_ word: AddedWord, undo: UndoManager?) {
        let wasRemoved = removed.contains(word.word)
        change("Add \(word.word)", undo) {
            AddedWords.add(word)
        } back: {
            AddedWords.remove(word)
            if wasRemoved { RemovedWords.add(word.word) }
        }
    }

    func delete(_ word: AddedWord, undo: UndoManager?) {
        change("Delete \(word.word)", undo) {
            AddedWords.remove(word)
        } back: {
            AddedWords.add(word.untaught)
        }
    }

    func change(_ word: AddedWord, to input: String, undo: UndoManager?) {
        guard let changed = AddedWord(input: input, word: word.word), changed.id != word.id else { return }
        change("Change \(word.word)", undo) {
            AddedWords.remove(word)
            AddedWords.add(changed)
        } back: {
            AddedWords.remove(changed)
            AddedWords.add(word.untaught)
        }
    }

    /// Takes a word off the removed list.
    func restore(_ word: String, undo: UndoManager?) {
        change("Restore \(word)", undo) {
            RemovedWords.restore(word)
        } back: {
            RemovedWords.add(word)
        }
    }

    /// Undoing a change makes the opposite one, which is how it can be done over. Neither
    /// puts an old list back: the input method may have changed it in between.
    private func change(_ name: String, _ undo: UndoManager?,
                        _ change: @escaping () -> Void, back: @escaping () -> Void) {
        change()
        reload()
        SharedChange.controlCenter.announce()
        undo?.registerUndo(withTarget: self) { lists in
            MainActor.assumeIsolated { lists.change(name, undo, back, back: change) }
        }
        undo?.setActionName(name)
    }

    // MARK: Pinyin

    /// How a word is typed. The tokenizer knows words, so 银行 is yinhang and not yinxing.
    static func code(for word: String) -> String {
        let text = word as NSString
        let tokenizer = CFStringTokenizerCreate(nil, text, CFRange(location: 0, length: text.length),
                                                kCFStringTokenizerUnitWord, Locale(identifier: "zh_Hans") as CFLocale)
        var code = ""
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let reading = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer,
                                                                     kCFStringTokenizerAttributeLatinTranscription)
            code += reading as? String ?? text.substring(with: NSRange(location: range.location, length: range.length))
        }
        return AddedWord.code(code.applyingTransform(.stripDiacritics, reverse: false) ?? code)
    }
}

private extension AddedWord {
    /// For putting a word back: the input method may have made librime forget it by now.
    var untaught: AddedWord {
        var word = self
        word.taught = nil
        return word
    }
}
