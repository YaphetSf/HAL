import AppKit

/// The selection an edit will replace, taken once when the panel opens (D27).
struct AIEditSnapshot: Sendable, Equatable {
    /// Enough for a paragraph or two, and what fits the on-device model's context window.
    static let limit = 1_500

    /// The selected text without the white space around it. A triple click takes the line
    /// break along, and a model does not give it back.
    let text: String
    /// Where `text` stands in the document.
    let range: NSRange
    /// What the client called selected, white space included.
    let selection: NSRange
    let clientID: String

    /// - Parameter read: the client's text in a range.
    static func take(selection: NSRange, clientID: String,
                     read: (NSRange) -> String?) -> Result<AIEditSnapshot, AIEditError> {
        guard selection.location != NSNotFound else { return .failure(.selectionNotShared) }
        guard selection.length > 0 else { return .failure(.nothingSelected) }
        guard selection.length <= limit else { return .failure(.selectionTooLong(selection.length)) }
        guard let selected = read(selection), selected.utf16.count == selection.length
        else { return .failure(.selectionNotShared) }
        let leading = selected.prefix(while: \.isWhitespace)
        let text = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.nothingSelected) }
        return .success(AIEditSnapshot(
            text: text,
            range: NSRange(location: selection.location + leading.utf16.count, length: text.utf16.count),
            selection: selection, clientID: clientID))
    }
}

/// A finished edit, ready to be checked against the client once more and inserted.
struct AIEditReplacement: Sendable, Equatable {
    let snapshot: AIEditSnapshot
    let action: AIEditAction
    let text: String
    let diff: AIEditDiff

    private static let attachment: Character = "\u{FFFC}"

    /// An image in the text is one character that a model may well leave out.
    var dropsAttachment: Bool {
        text.count { $0 == Self.attachment } < snapshot.text.count { $0 == Self.attachment }
    }
}

extension NSAttributedString {
    /// Whether replacing all of the text at once would lose formatting inside it. A font by
    /// itself does not count: the system switches fonts between Chinese and Latin on its own.
    var hasMixedStyles: Bool {
        struct Style: Equatable {
            var traits: NSFontDescriptor.SymbolicTraits = []
            var size: CGFloat = 0
            var underline = 0
            var strikethrough = 0
            var link: String?
            var color: NSColor?
            var background: NSColor?
        }
        var first: Style?
        var isMixed = false
        enumerateAttributes(in: NSRange(location: 0, length: length)) { attributes, _, stop in
            let font = attributes[.font] as? NSFont
            let style = Style(traits: font?.fontDescriptor.symbolicTraits.intersection([.bold, .italic]) ?? [],
                              size: font?.pointSize ?? 0,
                              underline: attributes[.underlineStyle] as? Int ?? 0,
                              strikethrough: attributes[.strikethroughStyle] as? Int ?? 0,
                              link: attributes[.link].map { "\($0)" },
                              color: attributes[.foregroundColor] as? NSColor,
                              background: attributes[.backgroundColor] as? NSColor)
            isMixed = attributes[.attachment] != nil || (first != nil && first != style)
            first = first ?? style
            if isMixed { stop.pointee = true }
        }
        return isMixed
    }
}
