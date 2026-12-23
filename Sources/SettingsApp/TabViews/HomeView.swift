import SwiftUI

/// The keys HAL listens to, and how to switch it on while it is off.
struct HomeView: View {
    let scheme: CandidateColorScheme
    let isActivated: Bool

    var body: some View {
        Page {
            if !isActivated { activation }
            Rows {
                shortcut("Chinese or English", ["Caps Lock"])
                shortcut("EN or EN+", ["⇧", "Caps Lock"])
                shortcut("Edit the selection with AI", ["⌥", "Caps Lock"])
            }
            PageSection(title: "Typing Chinese") {
                Rows {
                    shortcut("Add the word, or put it first", ["⌘", "⇧", "↩"])
                    shortcut("Remove the word", ["⌘", "⇧", "⌫"])
                    shortcut("Undo either", ["⌘", "Z"])
                    shortcut("Next syllable", ["Tab"])
                    shortcut("Delete a syllable", ["⌥", "⌫"])
                    shortcut("First or last character of the word", ["["], ["]"])
                    shortcut("Only characters with the radical 女", ["`", "N", "V"])
                    shortcut("Turn the page", ["↑"], ["↓"])
                    shortcut("Keep the letters", ["↩"])
                }
            }
            PageSection(title: "Typing in EN+") {
                Rows {
                    shortcut("Take the suggestion", ["Tab"])
                    shortcut("Next suggestion", ["⇧", "Tab"])
                }
            }
        }
    }

    private var activation: some View {
        PageSection(title: "Add HAL to the input sources") {
            Rows {
                Text("Keyboard \u{203A} Input Sources \u{203A} Edit")
                Text("+ \u{203A} Chinese, Simplified \u{203A} HAL")
            }
        } accessory: {
            Button("Open System Settings") {
                if let url = URL(string: HALInputSourceStatus.keyboardSettingsURL) {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(PaneButtonStyle(accent: scheme))
        }
    }

    /// Each array is one chord.
    private func shortcut(_ name: String, _ chords: [String]...) -> some View {
        Setting(name: name) {
            HStack(spacing: 10) {
                ForEach(chords, id: \.self) { keys in
                    HStack(spacing: 4) {
                        ForEach(keys, id: \.self) { Keycap(legend: $0) }
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
