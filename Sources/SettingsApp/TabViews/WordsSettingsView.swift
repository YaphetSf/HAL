import SwiftUI

/// The words the user added and removed (D25, D29). One field looks a word up and adds it;
/// clicking a removed word brings it back.
struct WordsSettingsView: View {
    let lists: WordLists
    let scheme: CandidateColorScheme

    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var word = ""
    @State private var code = ""
    /// The user has a code of their own in mind, so the pinyin stops being filled in.
    @State private var hasOwnCode = false

    private var query: String { word.trimmingCharacters(in: .whitespaces) }

    private var newWord: AddedWord? {
        guard let new = AddedWord(input: code, word: word), !lists.added.contains(where: { $0.id == new.id })
        else { return nil }
        return new
    }

    var body: some View {
        let added = lists.added(matching: query)
        let removed = lists.removed(matching: query)
        Page {
            if !added.isEmpty {
                PageSection(title: "Added", count: added.count) {
                    Rows {
                        ForEach(added) { word in
                            AddedWordRow(word: word) {
                                lists.change(word, to: $0, undo: undoManager)
                            } delete: {
                                lists.delete(word, undo: undoManager)
                            }
                        }
                    }
                }
            }
            if !removed.isEmpty {
                PageSection(title: "Removed", count: removed.count) {
                    FlowLayout {
                        ForEach(removed, id: \.self) { word in
                            RemovedWordButton(word: word, scheme: scheme) {
                                lists.restore(word, undo: undoManager)
                            }
                        }
                    }
                    .padding(.horizontal, -8)
                }
            }
        } header: {
            entry
                .padding(.top, 28)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: lists.added)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: lists.removed)
    }

    private var entry: some View {
        HStack(spacing: 8) {
            Field(placeholder: "Word", text: $word, scheme: scheme)
            Field(placeholder: "pinyin", text: Binding(get: { code }, set: { typed in
                guard typed != code else { return }
                code = typed
                hasOwnCode = !typed.isEmpty
            }), scheme: scheme, isCode: true)
                .frame(width: 180)
            Button("Add", action: add)
                .buttonStyle(PaneButtonStyle(accent: scheme))
                .disabled(newWord == nil)
        }
        .onSubmit(add)
        .onChange(of: word) {
            if query.isEmpty { hasOwnCode = false }
            if !hasOwnCode { code = WordLists.code(for: query) }
        }
    }

    private func add() {
        guard let newWord else { return }
        lists.add(newWord, undo: undoManager)
        hasOwnCode = false
        word = ""
        code = ""
    }
}

private struct AddedWordRow: View {
    let word: AddedWord
    let change: (String) -> Void
    let delete: () -> Void

    /// What the field holds while it is being edited.
    @State private var draft: String?
    @FocusState private var isEditing: Bool

    var body: some View {
        HStack(spacing: 16) {
            Text(word.word)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            TextField("pinyin", text: Binding(get: { draft ?? word.input }, set: { draft = $0 }))
                .textFieldStyle(.plain)
                .fontDesign(.monospaced)
                .foregroundStyle(isEditing ? .primary : .secondary)
                .autocorrectionDisabled()
                .frame(maxWidth: .infinity)
                .focused($isEditing)
                .onSubmit { isEditing = false }
                .onChange(of: isEditing) { _, isEditing in
                    guard !isEditing, let typed = draft else { return }
                    draft = nil
                    change(typed)
                }
                .accessibilityLabel("Typed as")
            IconButton(symbol: "xmark", name: "Delete", action: delete)
        }
        .padding(.trailing, -IconButton.inset)
    }
}

private struct RemovedWordButton: View {
    let word: String
    let scheme: CandidateColorScheme
    let restore: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: restore) {
            Text(word)
                .lineLimit(1)
                .foregroundStyle(isHovered ? AnyShapeStyle(scheme.onAccent) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background {
                    if isHovered { AccentHighlight(scheme: scheme) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Restore")
        .accessibilityHint("Restores the word")
    }
}
