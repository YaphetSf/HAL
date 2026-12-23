import AppKit
import SwiftUI

/// The candidate window, shared by every controller, since only one client can be composing
/// at a time. A click picks; the client keeps the keyboard throughout.
@MainActor
final class CandidatePanel {
    static let shared = CandidatePanel()

    /// Away for longer than this, the window makes an entrance; between two words it is
    /// simply there again.
    private static let pause: TimeInterval = 1.5

    private let panel: FloatingPanel<CandidatePanelView>
    private var entrance = 0
    private var hiddenAt = -TimeInterval.infinity

    private init() {
        panel = FloatingPanel(rootView: CandidatePanelView(content: nil))
    }

    func show(_ state: EngineState, caret: NSRect) {
        guard !state.candidates.isEmpty else { return hide() }
        // Read on every show rather than cached: the control center writes this file
        // directly, and an unchanged file costs one stat.
        let settings = SettingsStore.load()
        present(.chinese(state, scheme: settings.candidateColorScheme,
                         maxWidth: settings.candidateWindowMaxWidth), caret: caret)
    }

    func showEnglish(prefix: String, suggestions: [String], highlightedIndex: Int, caret: NSRect) {
        guard !prefix.isEmpty, !suggestions.isEmpty else { return hide() }
        present(.english(prefix: prefix, suggestions: suggestions, highlightedIndex: highlightedIndex,
                         scheme: SettingsStore.load().candidateColorScheme), caret: caret)
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        hiddenAt = ProcessInfo.processInfo.systemUptime
    }

    /// Laying out a first page loads the fonts and SwiftUI's machinery, which takes about as
    /// long as twenty later ones.
    func warmUp() {
        let page = ["你好", "你", "拟好"].map { Candidate(text: $0) }
        panel.rootView = CandidatePanelView(content: .chinese(EngineState(candidates: page), scheme: .aurora,
                                                              maxWidth: UserSettings.defaultCandidateWindowMaxWidth))
        _ = panel.fittingSize()
    }

    private func present(_ content: CandidatePanelView.Content, caret: NSRect) {
        if !panel.isVisible, ProcessInfo.processInfo.systemUptime - hiddenAt > Self.pause { entrance += 1 }
        panel.rootView = CandidatePanelView(content: content, entrance: entrance)
        let caret = PanelAnchoring.anchor(caret)
        let size = panel.fittingSize()
        let side = PanelAnchoring.side(for: size.height - 2 * PanelSurface.margin, caret: caret)
        panel.setFrame(PanelAnchoring.frame(for: size, margin: PanelSurface.margin, caret: caret, side: side),
                       display: true)
        panel.orderFrontRegardless()
    }
}

private struct CandidatePanelView: View {
    enum Content {
        case chinese(EngineState, scheme: CandidateColorScheme, maxWidth: CGFloat)
        case english(prefix: String, suggestions: [String], highlightedIndex: Int, scheme: CandidateColorScheme)
    }

    let content: Content?
    var entrance = 0

    var body: some View {
        switch content {
        case let .chinese(state, scheme, maxWidth):
            CandidateView(candidates: state.candidates, highlightedIndex: state.highlightedIndex,
                          page: state.page, scheme: scheme, maxWidth: maxWidth, entrance: entrance,
                          removal: state.removal, onPick: InputController.pickCandidate,
                          onTurnPage: InputController.turnPage)
        case let .english(prefix, suggestions, highlightedIndex, scheme):
            EnglishCompletionView(prefix: prefix, suggestions: suggestions, highlightedIndex: highlightedIndex,
                                  scheme: scheme, entrance: entrance, onPick: InputController.acceptEnglish)
        case nil:
            EmptyView()
        }
    }
}
