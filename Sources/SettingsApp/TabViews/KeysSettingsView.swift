import SwiftUI

/// D30: every key HAL remaps, drawn as keys. A top-row key flips between its system
/// function and its plain F-key and applies at once; Caps Lock's mode switch is fixed and
/// listed beside it so the whole mapping lives on one page.
struct KeysSettingsView: View {
    let scheme: CandidateColorScheme

    @State private var functionKeys = SettingsStore.load().functionKeys

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                topRow
                capsLockRow
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .scrollIndicators(.never)
        .onChange(of: functionKeys) { _, keys in
            SettingsStore.saveFunctionKeys(keys)
        }
    }

    private var topRow: some View {
        HStack(spacing: 5) {
            ForEach(TopRowKey.allCases) { key in
                TopRowKeycap(key: key, isFunctionKey: functionKeys.contains(key), scheme: scheme) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        if functionKeys.contains(key) {
                            functionKeys.remove(key)
                        } else {
                            functionKeys.insert(key)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .glassCard()
    }

    private var capsLockRow: some View {
        HStack(spacing: 14) {
            Image(systemName: "capslock")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 64, height: 42)
                .background(KeycapFace())
            Image(systemName: "arrow.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
            Text("中 / EN")
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            Image(systemName: "lock.fill")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Fixed")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}

/// One top-row key with both legends, the active one large: the system glyph while the key
/// keeps its function, the F-key name on accent glass once it sends a plain F-key.
private struct TopRowKeycap: View {
    let key: TopRowKey
    let isFunctionKey: Bool
    let scheme: CandidateColorScheme
    let toggle: () -> Void

    private static let corner: CGFloat = 8

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 3) {
                if isFunctionKey {
                    Text(key.name)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Image(systemName: key.symbol)
                        .font(.system(size: 8, weight: .medium))
                        .opacity(0.5)
                } else {
                    Image(systemName: key.symbol)
                        .font(.system(size: 13, weight: .medium))
                    Text(key.name)
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .opacity(0.5)
                }
            }
            .foregroundStyle(.white.opacity(isFunctionKey ? 1 : 0.82))
            .frame(maxWidth: .infinity, minHeight: 46)
            .background {
                KeycapFace(corner: Self.corner)
                    .overlay {
                        if isFunctionKey {
                            Color.clear
                                .accentGlass(scheme, corner: Self.corner, glowing: true)
                                .transition(.opacity)
                        }
                    }
            }
            .contentShape(RoundedRectangle(cornerRadius: Self.corner))
        }
        .buttonStyle(.plain)
        .hoverLift(glow: scheme.glow.color)
        .help(key.systemFunction)
        .accessibilityLabel(key.systemFunction)
        .accessibilityValue(isFunctionKey ? key.name : "")
    }
}

/// The face of a physical key: a top-lit gradient under a hairline rim, as `Keycap` draws.
private struct KeycapFace: View {
    var corner: CGFloat = 7

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner)
        shape
            .fill(LinearGradient(colors: [.white.opacity(0.17), .white.opacity(0.06)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(.white.opacity(0.2), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
    }
}

private extension TopRowKey {
    /// The glyph printed on the physical key.
    var symbol: String {
        switch self {
        case .f1: "sun.min"
        case .f2: "sun.max"
        case .f3: "rectangle.3.group"
        case .f4: "magnifyingglass"
        case .f5: "mic"
        case .f6: "moon"
        case .f7: "backward"
        case .f8: "playpause"
        case .f9: "forward"
        case .f10: "speaker.slash"
        case .f11: "speaker.wave.1"
        case .f12: "speaker.wave.3"
        }
    }

    var systemFunction: String {
        switch self {
        case .f1: "Brightness Down"
        case .f2: "Brightness Up"
        case .f3: "Mission Control"
        case .f4: "Spotlight"
        case .f5: "Dictation"
        case .f6: "Do Not Disturb"
        case .f7: "Previous Track"
        case .f8: "Play/Pause"
        case .f9: "Next Track"
        case .f10: "Mute"
        case .f11: "Volume Down"
        case .f12: "Volume Up"
        }
    }
}
