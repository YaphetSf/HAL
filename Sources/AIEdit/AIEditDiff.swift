import Foundation

/// What an edit changed: word by word in Latin text, character by character in Chinese.
struct AIEditDiff: Sendable, Equatable {
    enum Kind: Sendable { case same, removed, inserted }

    struct Segment: Sendable, Equatable {
        let kind: Kind
        var text: String
    }

    struct Edit: Sendable, Equatable {
        /// In UTF-16 units of the original.
        let range: NSRange
        let text: String
    }

    let segments: [Segment]

    init(from original: String, to replacement: String) {
        segments = Self.tidied(Self.compare(Self.tokens(original), Self.tokens(replacement)))
    }

    var isUnchanged: Bool { segments.allSatisfy { $0.kind == .same } }

    /// More of it is new than is not, so marks would only get in the way of reading it.
    var isRewrite: Bool {
        let changed = segments.reduce(0) { $0 + ($1.kind == .same ? 0 : $1.text.count) }
        let kept = segments.reduce(0) { $0 + ($1.kind == .same ? 2 * $1.text.count : 0) }
        return changed > kept
    }

    /// The changes one by one, first to last.
    var edits: [Edit] {
        var edits: [Edit] = []
        var location = 0
        var start = 0
        var inserted = ""
        for segment in segments + [Segment(kind: .same, text: "")] {
            switch segment.kind {
            case .same:
                if start < location || !inserted.isEmpty {
                    edits.append(Edit(range: NSRange(location: start, length: location - start), text: inserted))
                }
                location += segment.text.utf16.count
                start = location
                inserted = ""
            case .removed:
                location += segment.text.utf16.count
            case .inserted:
                inserted += segment.text
            }
        }
        return edits
    }

    private static func tokens(_ text: String) -> [Substring] {
        var tokens: [Substring] = []
        var index = text.startIndex
        while index < text.endIndex {
            var end = text.index(after: index)
            if isWordPart(text[index]) {
                while end < text.endIndex, isWordPart(text[end]) { end = text.index(after: end) }
            }
            tokens.append(text[index..<end])
            index = end
        }
        return tokens
    }

    private static func isWordPart(_ character: Character) -> Bool {
        (character.isLetter || character.isNumber || character == "'" || character == "\u{2019}")
            && !character.unicodeScalars.contains { $0.isHan }
    }

    private static func compare(_ old: [Substring], _ new: [Substring]) -> [Segment] {
        let difference = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var segments: [Segment] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, removed.contains(i) {
                segments.append(Segment(kind: .removed, text: String(old[i])))
                i += 1
            } else if j < new.count, inserted.contains(j) {
                segments.append(Segment(kind: .inserted, text: String(new[j])))
                j += 1
            } else {
                segments.append(Segment(kind: .same, text: String(old[i])))
                i += 1
                j += 1
            }
        }
        return segments
    }

    /// Joins neighbours, and lets a run of changed words read as one change: the space that
    /// two of them happen to share is not a part of the text that stayed.
    private static func tidied(_ segments: [Segment]) -> [Segment] {
        var result: [Segment] = []
        var kept = "", removed = "", inserted = ""
        func flush() {
            if !removed.isEmpty { result.append(Segment(kind: .removed, text: removed)) }
            if !inserted.isEmpty { result.append(Segment(kind: .inserted, text: inserted)) }
            removed = ""
            inserted = ""
        }
        for segment in segments {
            if segment.kind == .same {
                kept += segment.text
                continue
            }
            if !kept.isEmpty {
                if !(removed.isEmpty && inserted.isEmpty), kept.allSatisfy({ $0 == " " }) {
                    removed += kept
                    inserted += kept
                } else {
                    flush()
                    result.append(Segment(kind: .same, text: kept))
                }
                kept = ""
            }
            if segment.kind == .removed { removed += segment.text } else { inserted += segment.text }
        }
        flush()
        if !kept.isEmpty { result.append(Segment(kind: .same, text: kept)) }
        return result
    }
}
