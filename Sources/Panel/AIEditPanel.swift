import AppKit
import SwiftUI

/// Draws AI editing next to the selected text (D27): the two actions as a row of candidates,
/// and under it the model's text while it is being written, then what it changed.
///
/// The window is as large as the panel can get from the start, and the visible part grows
/// inside it, away from the text. Nothing moves while the model writes.
@MainActor
final class AIEditPanel {
    static let shared = AIEditPanel()

    private let panel: FloatingPanel<AIEditView>
    private var placement = AIEditView.Placement()
    private var entrance = 0
    private var outsideClickMonitor: Any?

    private init() {
        panel = FloatingPanel(rootView: AIEditView(state: AIEditController.State()))
    }

    /// Called once at launch; before it, the controller's states have no window to reach.
    func install(controller: AIEditController = .shared) {
        controller.onChange = { [weak self] in self?.draw($0) }
    }

    private func draw(_ state: AIEditController.State) {
        guard state.phase != .hidden else { return hide() }
        if !panel.isVisible || panel.rootView.state.anchor != state.anchor { place(at: state.anchor) }
        let previous = panel.rootView.state
        panel.rootView = AIEditView(state: state, scheme: SettingsStore.load().candidateColorScheme,
                                    placement: placement, entrance: entrance)
        if state.phase != previous.phase { announce(state) }
    }

    private func place(at anchor: NSRect) {
        let anchor = PanelAnchoring.anchor(anchor)
        let size = AIEditView.canvas
        let side = PanelAnchoring.side(for: AIEditView.maxHeight, caret: anchor)
        let frame = PanelAnchoring.frame(for: size, margin: PanelSurface.margin, caret: anchor, side: side)
        // At the edge of the screen the window has moved over, but a small panel need not.
        placement = AIEditView.Placement(side: side, indent: max(0, anchor.minX - PanelSurface.margin - frame.minX))
        panel.setFrame(frame, display: false)
        guard !panel.isVisible else { return }
        entrance += 1
        panel.orderFrontRegardless()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in
            MainActor.assumeIsolated { AIEditController.shared.dismiss() }
        }
    }

    private func hide() {
        panel.orderOut(nil)
        panel.rootView = AIEditView(state: AIEditController.State())
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }

    private func announce(_ state: AIEditController.State) {
        let text: String
        switch state.phase {
        case .hidden, .generating: return
        case .choosing: text = "1 \(AIEditAction.correct.title), 2 \(AIEditAction.rephrase.title)"
        case .result: text = state.diff?.isUnchanged == true ? AIEditView.unchanged : "\(state.reply). Return to replace"
        case .failure: text = state.message
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

struct AIEditView: View {
    /// Where the panel sits in its window: against the edge next to the text, and as far
    /// right as the text begins.
    struct Placement: Equatable {
        var side = PanelAnchoring.Side.below
        var indent: CGFloat = 0
    }

    static let unchanged = "No changes"
    static let width: CGFloat = 400
    static let maxHeight: CGFloat = 240
    static let canvas = NSSize(width: width + 2 * PanelSurface.margin, height: maxHeight + 2 * PanelSurface.margin)

    let state: AIEditController.State
    var scheme: CandidateColorScheme = .aurora
    var placement = Placement()
    var entrance = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(minWidth: 0, maxWidth: placement.indent, maxHeight: 0)
            content
                .modifier(PanelSurface(scheme: scheme, entrance: entrance))
                .layoutPriority(1)
        }
        .frame(width: Self.canvas.width, height: Self.canvas.height,
               alignment: placement.side == .below ? .topLeading : .bottomLeading)
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82), value: state.phase)
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.76), value: state.action)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.canRun { actions }
            if state.canRun, text != nil { Divider().padding(.horizontal, 10) }
            if let text {
                // Once there is more than fits, the newest line stays in view.
                AtMost(height: Self.maxHeight - (state.canRun ? 41 : 0)) {
                    ViewThatFits(in: .vertical) {
                        reading(text)
                        ScrollView { reading(text) }
                            .defaultScrollAnchor(state.phase == .generating ? .bottom : .top)
                            .scrollBounceBehavior(.basedOnSize)
                    }
                }
            }
        }
        .frame(width: text == nil || !state.canRun ? nil : Self.width, alignment: .leading)
        .frame(maxWidth: Self.width, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var actions: some View {
        HStack(spacing: 4) {
            ForEach(Array(AIEditAction.allCases.enumerated()), id: \.element) { index, action in
                CandidateChip(number: index + 1, candidate: Candidate(text: action.title),
                              isHighlighted: action == state.action, scheme: scheme, highlight: highlight)
                    .contentShape(Rectangle())
                    .onTapGesture { AIEditController.shared.select(action) }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(action == state.action ? [.isButton, .isSelected] : .isButton)
            }
            if state.phase == .generating || canReplace {
                Spacer(minLength: 12)
                if canReplace {
                    Image(systemName: "return")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 28, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.primary.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(.primary.opacity(0.15), lineWidth: 1))
                        .contentShape(Rectangle())
                        .onTapGesture { InputController.confirmAIEdit() }
                        .accessibilityLabel("Replace")
                        .accessibilityAddTraits(.isButton)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .frame(height: 40)
    }

    private func reading(_ text: Text) -> some View {
        text
            .font(.system(size: 14))
            .lineSpacing(3)
            .frame(maxWidth: state.canRun ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
    }

    private var canReplace: Bool {
        state.phase == .result && state.diff?.isUnchanged == false
    }

    /// What stands under the actions, if anything does yet.
    private var text: Text? {
        switch state.phase {
        case .hidden, .choosing: return nil
        case .generating: return state.reply.isEmpty ? nil : Text(state.reply)
        case .failure: return Text(state.message)
        case .result:
            guard let diff = state.diff, !diff.isUnchanged else {
                return Text(Self.unchanged).foregroundStyle(.secondary)
            }
            return diff.isRewrite ? Text(state.reply) : Text(marked(diff))
        }
    }

    /// New words on a tint of the accent, which also shows for a comma or a space; the ones
    /// they replace struck through.
    private func marked(_ diff: AIEditDiff) -> AttributedString {
        diff.segments.reduce(into: AttributedString()) { text, segment in
            var part = AttributedString(segment.text)
            switch segment.kind {
            case .same: break
            case .inserted: part.backgroundColor = scheme.accentStart.color.opacity(0.38)
            case .removed:
                part.strikethroughStyle = .single
                part.foregroundColor = .secondary
            }
            text += part
        }
    }
}

/// As tall as its content wants to be, up to a limit.
private struct AtMost: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}
