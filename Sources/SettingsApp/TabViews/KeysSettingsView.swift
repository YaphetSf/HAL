import SwiftUI

/// Every key HAL remaps (D30), drawn as keys. A top-row key switches between its system
/// function and its plain F-key at a click.
struct KeysSettingsView: View {
    let scheme: CandidateColorScheme

    @State private var functionKeys = SettingsStore.load().functionKeys

    var body: some View {
        Page {
            HStack(spacing: 5) {
                ForEach(TopRowKey.allCases) { key in
                    TopRowKeycap(key: key, isFunctionKey: functionKeys.contains(key), scheme: scheme) {
                        functionKeys.formSymmetricDifference([key])
                    }
                }
            }
            Setting(name: "Chinese or English") { Keycap(legend: "Caps Lock") }
        }
        .animation(.snappy(duration: 0.2), value: functionKeys)
        .onChange(of: functionKeys) { SettingsStore.saveFunctionKeys(functionKeys) }
    }
}

/// One top-row key with both legends, the one in force large.
private struct TopRowKeycap: View {
    let key: TopRowKey
    let isFunctionKey: Bool
    let scheme: CandidateColorScheme
    let toggle: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 4) {
                if isFunctionKey {
                    Text(key.name)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Image(systemName: key.symbol)
                        .font(.system(size: 8, weight: .medium))
                        .opacity(0.6)
                } else {
                    Image(systemName: key.symbol)
                        .font(.system(size: 13, weight: .medium))
                    Text(key.name)
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .opacity(0.6)
                }
            }
            .foregroundStyle(isFunctionKey ? scheme.onAccent : .white.opacity(isHovered ? 1 : 0.82))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background {
                if isFunctionKey {
                    AccentHighlight(scheme: scheme, corner: 8)
                } else {
                    KeycapFace(corner: 8)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(key.systemFunction)
        .accessibilityLabel(key.systemFunction)
        .accessibilityValue(isFunctionKey ? key.name : "")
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
