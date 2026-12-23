import SwiftUI

/// One horizontal row of candidates: a gradient highlight that slides on a spring and glows,
/// in the colors of a `CandidateColorScheme` (D21). Nothing moves while it is idle, which
/// keeps it cheap during composing.
struct CandidateView: View {
    let candidates: [Candidate]
    let highlightedIndex: Int
    let page: EngineState.Page
    var scheme: CandidateColorScheme = .aurora
    /// Hard cap on the row width (D21): a candidate longer than the remaining room is
    /// ellipsized instead of stretching the row off screen.
    var maxWidth: CGFloat = UserSettings.defaultCandidateWindowMaxWidth
    /// Counts the times the window came up after a pause; each one replays the entrance.
    var entrance = 0
    /// The ⌘⇧⌫ that produced this page (D29). The removed word plays its exit where it
    /// stood, over a row that already has the new page's size, so the panel never resizes
    /// mid-animation.
    var removal: CandidateRemoval?
    var onPick: (Int) -> Void = { _ in }
    var onTurnPage: (_ forward: Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlight
    /// Drops to 0 on a removal and springs back to 1: the slots after the gap glide into it.
    @State private var settle: CGFloat = 1

    private static let inset: CGFloat = 8

    var body: some View {
        CandidateRow(candidates: candidates, highlightedIndex: highlightedIndex,
                     page: page, scheme: scheme, highlight: highlight,
                     glideFrom: removal?.index, settle: settle,
                     onPick: onPick, onTurnPage: onTurnPage)
            .overlay(alignment: .leading) {
                if let removal, !reduceMotion {
                    // The page as it was, laid out under the live row's proposal, so the
                    // removed chip starts exactly where it stood.
                    CandidateRow(candidates: removal.candidates, highlightedIndex: removal.index,
                                 page: removal.page, scheme: scheme, removedIndex: removal.index)
                        .frame(width: maxWidth - 2 * Self.inset, alignment: .leading)
                        .allowsHitTesting(false)
                        .id(removal)
                        .transition(.identity)
                }
            }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 6)
            // The cap binds the row inside the window, not the window itself, so an overlong
            // page ellipsizes within a whole rounded panel instead of one sliced off at the cap.
            .frame(maxWidth: maxWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(PanelSurface(scheme: scheme, entrance: entrance))
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.76), value: highlightedIndex)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82), value: page.index)
            .onChange(of: removal) { _, removal in
                guard removal != nil, !reduceMotion else { return }
                settle = 0
                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { settle = 1 }
            }
    }
}

/// The glass every panel next to the caret sits on, its shadow, and the entrance.
struct PanelSurface: ViewModifier {
    /// The transparent border the shadow falls into.
    static let margin: CGFloat = 18

    let scheme: CandidateColorScheme
    let entrance: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appear: CGFloat = 1

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .background {
                shape.fill(.regularMaterial)
                    .overlay(shape.strokeBorder(scheme.accent.opacity(0.55), lineWidth: 1))
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.26), radius: 6, y: 3)
            .shadow(color: scheme.glow.color.opacity(0.32), radius: 9)
            .padding(Self.margin)
            .scaleEffect(0.88 + 0.12 * appear)
            .opacity(appear)
            .onChange(of: entrance, initial: true) { _, entrance in
                guard entrance > 0, !reduceMotion else { return }
                appear = 0
                withAnimation(.spring(response: 0.26, dampingFraction: 0.7)) { appear = 1 }
            }
    }
}

/// The arrows and chips of one page. The live row and a removal's ghost share it, so the
/// ghost's chip lands on the spot its word held.
private struct CandidateRow: View {
    let candidates: [Candidate]
    let highlightedIndex: Int
    let page: EngineState.Page
    let scheme: CandidateColorScheme
    /// The live row's highlight, which slides between chips.
    var highlight: Namespace.ID?
    /// Live row after a removal: the slots from here on glide in as `settle` goes 0 → 1.
    var glideFrom: Int?
    var settle: CGFloat = 1
    /// Ghost row: only this chip is drawn, and it plays the exit.
    var removedIndex: Int?
    var onPick: (Int) -> Void = { _ in }
    var onTurnPage: (_ forward: Bool) -> Void = { _ in }

    var body: some View {
        let isGhost = removedIndex != nil
        HStack(spacing: 4) {
            if page.hasPrev { arrow("chevron.left", forward: false).opacity(isGhost ? 0 : 1) }
            ForEach(Array(candidates.enumerated()), id: \.offset) { index, candidate in
                let gliding = glideFrom.map { index >= $0 } ?? false
                // Descending priority: when the cap leaves the page short of room, the
                // candidates most likely to be picked keep their text and the tail
                // ellipsizes, instead of every candidate losing an equal slice.
                CandidateChip(number: index + 1, candidate: candidate,
                              isHighlighted: index == highlightedIndex, scheme: scheme,
                              highlight: highlight, isRemoved: index == removedIndex)
                    .contentShape(Rectangle())
                    .onTapGesture { onPick(index) }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(index == highlightedIndex ? [.isButton, .isSelected] : .isButton)
                    .opacity(isGhost && index != removedIndex ? 0 : 1)
                    .offset(x: gliding ? (1 - settle) * 18 : 0)
                    .opacity(gliding ? 0.3 + 0.7 * settle : 1)
                    .layoutPriority(Double(candidates.count - index))
            }
            if page.hasNext { arrow("chevron.right", forward: true).opacity(isGhost ? 0 : 1) }
        }
    }

    private func arrow(_ name: String, forward: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(scheme.accent)
            .frame(width: 14, height: 22)
            .contentShape(Rectangle())
            .onTapGesture { onTurnPage(forward) }
            .accessibilityLabel(forward ? "Next page" : "Previous page")
            .accessibilityAddTraits(.isButton)
            .layoutPriority(Double(candidates.count + 1))
    }
}

/// A selection number and its candidate, on the accent when highlighted.
struct CandidateChip: View {
    let number: Int
    let candidate: Candidate
    let isHighlighted: Bool
    let scheme: CandidateColorScheme
    var highlight: Namespace.ID?
    /// Plays the ⌘⇧⌫ exit once it appears (D29): struck through in red, then lifted away.
    var isRemoved = false

    @State private var struck = false
    @State private var gone = false

    /// librime's own note on a candidate: the reading of a looked-up character, the date
    /// behind a number.
    private var comment: String? {
        let text = candidate.comment?.trimmingCharacters(in: CharacterSet(charactersIn: "〔〕 "))
        return text?.isEmpty == false ? text : nil
    }

    var body: some View {
        HStack(spacing: 3) {
            Text("\(number)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(isHighlighted ? scheme.onAccent.opacity(0.8) : .secondary)
                .fixedSize()
                .layoutPriority(1)
            Text(candidate.text)
                .font(.system(size: 16, weight: isHighlighted ? .semibold : .regular))
                .foregroundStyle(isHighlighted ? scheme.onAccent : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
                // However long the one before it: a number without a word is no use.
                .frame(minWidth: 16 * CGFloat(candidate.text.unicodeScalars.prefix(2).count(where: \.isHan)),
                       alignment: .leading)
                .overlay(alignment: .leading) {
                    if isRemoved {
                        Capsule()
                            .fill(.white)
                            .frame(height: 1.5)
                            .scaleEffect(x: struck ? 1 : 0, anchor: .leading)
                    }
                }
            if let comment {
                Text(comment)
                    .font(.system(size: 11))
                    .foregroundStyle(isHighlighted ? scheme.onAccent.opacity(0.8) : .secondary)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 6)
                    .fill(scheme.accent)
                    .overlay {
                        if isRemoved {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(nsColor: .systemRed))
                                .opacity(struck ? 1 : 0)
                        }
                    }
                    .shadow(color: scheme.glow.color.opacity(0.6), radius: 6)
                    .matchedHighlight(highlight)
            }
        }
        // The same few points for a word and for a whole sentence.
        .visualEffect { [isHighlighted, gone] content, chip in
            content.scaleEffect(gone ? 0.9 : isHighlighted ? 1 + min(0.06, 4 / max(chip.size.width, 1)) : 1)
        }
        .offset(y: gone ? -4 : 0)
        .blur(radius: gone ? 3 : 0)
        .opacity(gone ? 0 : 1)
        .onAppear {
            guard isRemoved else { return }
            withAnimation(.easeOut(duration: 0.14)) { struck = true }
            withAnimation(.easeIn(duration: 0.26).delay(0.14)) { gone = true }
        }
    }
}

private extension View {
    @ViewBuilder func matchedHighlight(_ namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedGeometryEffect(id: "highlight", in: namespace)
        } else {
            self
        }
    }
}

/// EN+ shows up to three completions without the Chinese chooser's selection numbers.
struct EnglishCompletionView: View {
    let prefix: String
    let suggestions: [String]
    let highlightedIndex: Int
    var scheme: CandidateColorScheme = .aurora
    var entrance = 0
    var onPick: (Int) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
                EnglishSuggestionItem(prefix: prefix, suggestion: suggestion,
                                      isHighlighted: index == highlightedIndex, scheme: scheme)
                    .contentShape(Rectangle())
                    .onTapGesture { onPick(index) }
            }
        }
        .font(.system(size: 15, design: .rounded))
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .fixedSize()
        .modifier(PanelSurface(scheme: scheme, entrance: entrance))
        .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: highlightedIndex)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("English suggestions: \(suggestions.joined(separator: ", ")). Press Shift+Tab to cycle, then Tab to accept.")
    }
}

private struct EnglishSuggestionItem: View {
    let prefix: String
    let suggestion: String
    let isHighlighted: Bool
    let scheme: CandidateColorScheme

    private var suffix: Substring { suggestion.dropFirst(prefix.count) }

    var body: some View {
        HStack(spacing: 0) {
            Text(prefix)
                .foregroundStyle(isHighlighted ? scheme.onAccent.opacity(0.7) : .secondary)
            Text(suffix)
                .foregroundStyle(isHighlighted ? scheme.onAccent : .primary)
                .fontWeight(.semibold)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 6).fill(scheme.accent)
            }
        }
    }
}
