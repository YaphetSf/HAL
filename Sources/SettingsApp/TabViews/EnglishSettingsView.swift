import SwiftUI

/// How long EN+ waits before it suggests a word (D22).
struct EnglishSettingsView: View {
    let scheme: CandidateColorScheme

    @State private var milliseconds = SettingsStore.load().englishCompletionDelay * 1000

    var body: some View {
        Page {
            Stage {
                VStack(alignment: .leading, spacing: -6) {
                    TypedLine(text: "hel")
                        .padding(.leading, PanelSurface.margin)
                    EnglishCompletionView(prefix: "hel", suggestions: ["hello", "help", "helpful"],
                                          highlightedIndex: 0, scheme: scheme)
                }
                .padding(.top, 20)
                .padding(.bottom, 6)
                .padding(.horizontal, 4)
            }
            Setting(name: "Delay") {
                ValueSlider(value: $milliseconds,
                            range: UserSettings.englishCompletionDelayRange.lowerBound * 1000
                                ... UserSettings.englishCompletionDelayRange.upperBound * 1000,
                            step: 25, name: "Delay", label: "\(Int(milliseconds)) ms")
            }
        }
        .autosave(milliseconds) { SettingsStore.saveEnglishCompletionDelay($0 / 1000) }
    }
}
