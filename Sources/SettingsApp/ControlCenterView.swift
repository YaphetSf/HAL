import Carbon.HIToolbox
import SwiftUI

/// Root of HAL's control center: the canvas, the sidebar and the current page (D21).
struct ControlCenterView: View {
    enum Destination: String, CaseIterable, Identifiable {
        case home
        case words
        case fuzzy
        case english
        case aiEdit
        case appearance
        case keys
        case about

        var id: Self { self }

        var title: String {
            switch self {
            case .home: "Home"
            case .words: "Words"
            case .fuzzy: "Fuzzy pinyin"
            case .english: "EN+"
            case .aiEdit: "AI editing"
            case .appearance: "Appearance"
            case .keys: "Keys"
            case .about: "About"
            }
        }

        var symbol: String {
            switch self {
            case .home: "house"
            case .words: "character.book.closed"
            case .fuzzy: "character.magnify"
            case .english: "text.bubble"
            case .aiEdit: "arrow.2.squarepath"
            case .appearance: "paintpalette"
            case .keys: "keyboard"
            case .about: "info.circle"
            }
        }
    }

    @State private var selection: Destination = .home
    @State private var schemes = ColorSchemes()
    @State private var words = WordLists()
    /// Whether HAL is among the system's input sources. Only System Settings can change that:
    /// macOS silently refuses an app that tries to enable its own.
    @State private var isActivated = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let scheme = schemes.current
        HStack(spacing: 12) {
            Sidebar(selection: $selection, scheme: scheme, isActivated: isActivated)
                .frame(width: 204)
                .glassPane()
            page(scheme)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassPane()
        }
        // The title bar above is empty but for the traffic lights.
        .padding([.horizontal, .bottom], 12)
        .background(AmbientBackground(scheme: scheme))
        .tint(scheme.accentStart.color)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.85), value: selection)
        .animation(.easeInOut(duration: 0.9), value: scheme)
        .animation(.easeInOut(duration: 0.3), value: isActivated)
        .frame(minWidth: 820, minHeight: 560)
        .onAppear { isActivated = HALInputSourceStatus.isEnabled }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String))) { _ in
            isActivated = HALInputSourceStatus.isEnabled
        }
    }

    private func page(_ scheme: CandidateColorScheme) -> some View {
        Group {
            switch selection {
            case .home: HomeView(scheme: scheme, isActivated: isActivated)
            case .words: WordsSettingsView(lists: words, scheme: scheme)
            case .fuzzy: FuzzySettingsView(scheme: scheme)
            case .english: EnglishSettingsView(scheme: scheme)
            case .aiEdit: AIEditSettingsView(scheme: scheme)
            case .appearance: AppearanceSettingsView(schemes: schemes)
            case .keys: KeysSettingsView(scheme: scheme)
            case .about: AboutView(scheme: scheme)
            }
        }
        .id(selection)
        // Pages travel vertically (user rule, 2026-08-26): the incoming page rises from
        // below while the outgoing one leaves through the top.
        .transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.97)),
            removal: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.99))))
    }
}

/// The pages, set like a row of candidates standing on end.
private struct Sidebar: View {
    @Binding var selection: ControlCenterView.Destination
    let scheme: CandidateColorScheme
    let isActivated: Bool

    @Namespace private var highlight
    @FocusState private var isFocused: Bool
    @State private var hovered: ControlCenterView.Destination?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                HALMark()
                    .frame(width: 34, height: 34)
                Text("HAL")
                    .font(.system(size: 17, weight: .semibold))
            }
            .padding(.horizontal, 6)
            .padding(.top, 8)
            .padding(.bottom, 14)

            ForEach(ControlCenterView.Destination.allCases, content: row)

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                Circle()
                    .fill(isActivated ? .green : .red)
                    .frame(width: 7, height: 7)
                Text(isActivated ? "Activated" : "Not activated")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            .accessibilityElement(children: .combine)
        }
        .padding(10)
        .frame(maxHeight: .infinity)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .defaultFocus($isFocused, true)
        .onMoveCommand { direction in
            let pages = ControlCenterView.Destination.allCases
            guard let index = pages.firstIndex(of: selection) else { return }
            let next = direction == .up ? index - 1 : direction == .down ? index + 1 : index
            if pages.indices.contains(next) { selection = pages[next] }
        }
    }

    private func row(_ page: ControlCenterView.Destination) -> some View {
        let isCurrent = page == selection
        return Button {
            selection = page
            isFocused = true
        } label: {
            HStack(spacing: 9) {
                Image(systemName: page.symbol)
                    .frame(width: 20)
                Text(page.title)
                Spacer(minLength: 0)
            }
            .fontWeight(isCurrent ? .semibold : .regular)
            .foregroundStyle(isCurrent ? scheme.onAccent : .white.opacity(0.75))
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background {
                if isCurrent {
                    AccentHighlight(scheme: scheme, corner: 8)
                        .matchedGeometryEffect(id: "highlight", in: highlight)
                } else if hovered == page {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.07))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? page : hovered == page ? nil : hovered }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
