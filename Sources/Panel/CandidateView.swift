import AppKit
import SwiftUI

/// One horizontal row of candidates. Reworked per user request (PLAN.md M5, pulled
/// forward from M6): sliding gradient highlight with spring motion + glow, entrance
/// pop when the panel goes from hidden to visible. The colors come from a
/// `CandidateColorScheme` (D21) — user-picked, not idle/continuous animation, to
/// keep this cheap while composing.
struct CandidateView: View {
    let candidates: [Candidate]
    let highlightedIndex: Int
    let page: EngineState.Page
    /// True only on the show() call that takes the panel from hidden to visible;
    /// drives the entrance pop so retyping/paging doesn't replay it every keystroke.
    var justAppeared: Bool = false
    var scheme: CandidateColorScheme = .aurora
    /// Hard cap on the row width (D21). When set, a candidate longer than the remaining
    /// room is ellipsized instead of stretching the row off screen; nil keeps the old
    /// unlimited "fit everything" behavior.
    var maxWidth: CGFloat? = nil
    /// The ⌘⇧⌫ that produced this page (D29). The removed word plays its exit where it
    /// stood, over a row that already has the new page's size, so the panel never resizes
    /// mid-animation.
    var removal: CandidateRemoval? = nil

    @Namespace private var highlight
    @State private var appear: CGFloat = 0
    /// Drops to 0 on a removal and springs back to 1: the slots after the gap glide into it.
    @State private var settle: CGFloat = 1

    private static let horizontalInset: CGFloat = 8
    private static let outerInset: CGFloat = 10

    var body: some View {
        let capped = maxWidth != nil
        return CandidateRow(candidates: candidates, highlightedIndex: highlightedIndex,
                            page: page, scheme: scheme, highlight: highlight,
                            glideFrom: removal?.index, settle: settle)
        .overlay(alignment: .leading) {
            if let removal {
                // The page as it was, laid out under the live row's proposal, so the removed
                // chip starts exactly where it stood.
                sizedLikeTheLiveRow(CandidateRow(candidates: removal.candidates,
                                                 highlightedIndex: removal.index,
                                                 page: removal.page, scheme: scheme,
                                                 removedIndex: removal.index))
                    .id(removal)
                    .transition(.identity)
            }
        }
        .padding(.horizontal, Self.horizontalInset)
        .padding(.vertical, 6)
        // The cap binds the row inside the window, not the window itself, so an overlong
        // page ellipsizes within a whole rounded panel instead of one sliced off at the cap.
        .frame(maxWidth: maxWidth.map { $0 - 2 * Self.outerInset }, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(scheme.rowAccent.opacity(0.55), lineWidth: 1))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(Self.outerInset)
        .shadow(color: scheme.glow.color.opacity(0.35), radius: 10, y: 2)
        // Capped: flex up to maxWidth and let overlong candidates ellipsize. Uncapped:
        // the old fixed natural size, everything always visible.
        .fixedSize(horizontal: !capped, vertical: true)
        .scaleEffect(0.85 + 0.15 * appear)
        .opacity(appear)
        .animation(.spring(response: 0.32, dampingFraction: 0.72), value: highlightedIndex)
        .animation(.spring(response: 0.32, dampingFraction: 0.8), value: page.index)
        .onChange(of: justAppeared, initial: true) { _, isFresh in
            guard isFresh else { return }
            appear = 0
            withAnimation(.spring(response: 0.34, dampingFraction: 0.68)) { appear = 1 }
        }
        .onChange(of: removal) { _, removal in
            guard removal != nil else { return }
            settle = 0
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { settle = 1 }
        }
    }

    /// The live row gets the cap minus every inset as its proposal, or its natural width
    /// when uncapped; a row given the same proposal truncates and places its chips the same.
    @ViewBuilder private func sizedLikeTheLiveRow(_ row: CandidateRow) -> some View {
        if let maxWidth {
            row.frame(width: max(0, maxWidth - 2 * (Self.outerInset + Self.horizontalInset)),
                      alignment: .leading)
        } else {
            row.fixedSize()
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
    var highlight: Namespace.ID? = nil
    /// Live row after a removal: the slots from here on glide in as `settle` goes 0 → 1.
    var glideFrom: Int? = nil
    var settle: CGFloat = 1
    /// Ghost row: only this chip is drawn, and it plays the exit.
    var removedIndex: Int? = nil

    var body: some View {
        let isGhost = removedIndex != nil
        HStack(spacing: 4) {
            arrow("chevron.left", visible: page.hasPrev)
                .opacity(isGhost ? 0 : 1)
            ForEach(Array(candidates.enumerated()), id: \.offset) { index, candidate in
                let gliding = glideFrom.map { index >= $0 } ?? false
                // Descending priority: when the cap leaves the page short of room, the
                // candidates most likely to be picked keep their text and the tail
                // ellipsizes, instead of every candidate losing an equal slice.
                CandidateChip(number: (index + 1) % 10, text: candidate.text,
                              isHighlighted: index == highlightedIndex, scheme: scheme,
                              highlight: highlight, isRemoved: index == removedIndex)
                    .opacity(isGhost && index != removedIndex ? 0 : 1)
                    .offset(x: gliding ? (1 - settle) * 18 : 0)
                    .opacity(gliding ? 0.3 + 0.7 * settle : 1)
                    .layoutPriority(Double(candidates.count - index))
            }
            arrow("chevron.right", visible: page.hasNext)
                .opacity(isGhost ? 0 : 1)
        }
    }

    private func arrow(_ name: String, visible: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(visible ? AnyShapeStyle(scheme.rowAccent) : AnyShapeStyle(.clear))
            .opacity(visible ? 1 : 0)
            .frame(width: visible ? nil : 0)
            .layoutPriority(Double(candidates.count + 1))
    }
}

/// A selection number and its candidate, on the accent when highlighted.
private struct CandidateChip: View {
    let number: Int
    let text: String
    let isHighlighted: Bool
    let scheme: CandidateColorScheme
    var highlight: Namespace.ID?
    /// Plays the ⌘⇧⌫ exit once it appears (D29): struck through in red, then lifted away.
    var isRemoved = false

    @State private var struck = false
    @State private var gone = false

    var body: some View {
        HStack(spacing: 3) {
            // Selection keys are 1-9 then 0, matching what librime accepts.
            Text("\(number)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(isHighlighted ? .white.opacity(0.85) : .secondary)
                .fixedSize()
                .layoutPriority(1)
            Text(text)
                .font(.system(size: 16, weight: isHighlighted ? .semibold : .regular))
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.tail)
                .overlay(alignment: .leading) {
                    if isRemoved {
                        Capsule()
                            .fill(.white)
                            .frame(height: 1.5)
                            .scaleEffect(x: struck ? 1 : 0, anchor: .leading)
                    }
                }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 6)
                    .fill(scheme.rowAccent)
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
        .scaleEffect(isHighlighted ? (gone ? 0.9 : 1.06) : 1.0)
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

private extension CandidateColorScheme {
    /// The candidate row keeps its two-stop ramp rather than `accentGradient`'s metal.
    var rowAccent: LinearGradient {
        LinearGradient(colors: [accentStart.color, accentEnd.color],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// EN+ shows up to three completions without the Chinese chooser's selection numbers.
struct EnglishCompletionView: View {
    let prefix: String
    let suggestions: [String]
    let highlightedIndex: Int
    var justAppeared: Bool = false
    var scheme: CandidateColorScheme = .aurora

    @State private var appear: CGFloat = 0

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
                EnglishSuggestionItem(prefix: prefix,
                                      suggestion: suggestion,
                                      isHighlighted: index == highlightedIndex,
                                      scheme: scheme)
            }
        }
        .font(.system(size: 15, design: .rounded))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(scheme.accentStart.color.opacity(0.32), lineWidth: 1)
                }
        )
        .padding(8)
        .shadow(color: scheme.glow.color.opacity(0.18), radius: 7, y: 2)
        .fixedSize()
        .scaleEffect(0.94 + 0.06 * appear)
        .opacity(appear)
        .animation(.snappy(duration: 0.16), value: highlightedIndex)
        .onChange(of: justAppeared, initial: true) { _, isFresh in
            guard isFresh else {
                appear = 1
                return
            }
            appear = 0
            withAnimation(.snappy(duration: 0.2)) { appear = 1 }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("English suggestions: \(suggestions.joined(separator: ", ")). Press Shift+Tab to cycle, then Tab to accept.")
    }
}

private struct EnglishSuggestionItem: View {
    let prefix: String
    let suggestion: String
    let isHighlighted: Bool
    let scheme: CandidateColorScheme

    private var suffix: String {
        let split = suggestion.index(suggestion.startIndex,
                                     offsetBy: prefix.count,
                                     limitedBy: suggestion.endIndex) ?? suggestion.endIndex
        return String(suggestion[split...])
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(prefix)
                .foregroundStyle(isHighlighted ? .white.opacity(0.7) : .secondary)
            Text(suffix)
                .foregroundStyle(isHighlighted ? .white : .primary)
                .fontWeight(.semibold)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 6)
                    .fill(LinearGradient(colors: [scheme.accentStart.color,
                                                  scheme.accentEnd.color],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
            }
        }
    }
}

extension RGB {
    var color: Color { Color(red: red, green: green, blue: blue) }
}
