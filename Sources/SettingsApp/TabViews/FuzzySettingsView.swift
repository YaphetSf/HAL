import SwiftUI

/// Pinyin that may be typed for other pinyin (D21), and phrases that stay as they are typed
/// (D23). The input method picks a change up within a second (D33).
struct FuzzySettingsView: View {
    let scheme: CandidateColorScheme

    @State private var rules = SettingsStore.load().spellerRules
    @State private var phrases = SettingsStore.load().asciiPhrases
    @State private var input = ""
    @State private var match = ""
    @State private var phrase = ""

    private var newRule: SpellerRule? {
        let rule = SpellerRule(input: input.trimmingCharacters(in: .whitespaces),
                               match: match.trimmingCharacters(in: .whitespaces))
        guard SpellerRule.isValid(input: rule.input, match: rule.match),
              !rules.contains(where: { $0.input == rule.input && $0.match == rule.match })
        else { return nil }
        return rule
    }

    private var newPhrase: String? {
        let phrase = phrase.trimmingCharacters(in: .whitespaces)
        guard phrase.count > 1, RimeSpellerPatch.isValidAsciiPhrase(phrase), !phrases.contains(phrase)
        else { return nil }
        return phrase
    }

    var body: some View {
        Page {
            Rows {
                ForEach($rules) { $rule in
                    HStack(spacing: 12) {
                        Spelling(input: rule.input, match: rule.match)
                            .foregroundStyle(SpellerRule.isValid(input: rule.input, match: rule.match)
                                             ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
                            .opacity(rule.isEnabled ? 1 : 0.45)
                        Spacer(minLength: 0)
                        IconButton(symbol: "xmark", name: "Delete") {
                            rules.removeAll { $0.id == rule.id }
                        }
                        Toggle("\(rule.input) for \(rule.match)", isOn: $rule.isEnabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }
                }
                HStack(spacing: 8) {
                    Field(placeholder: "lin", text: $input, scheme: scheme, isCode: true)
                        .frame(width: 130)
                    Arrow()
                    Field(placeholder: "ling", text: $match, scheme: scheme, isCode: true)
                        .frame(width: 130)
                    Button("Add", action: addRule)
                        .buttonStyle(PaneButtonStyle(accent: scheme))
                        .disabled(newRule == nil)
                }
                .onSubmit(addRule)
                .padding(.vertical, 10)
            }
            PageSection(title: "Stays as typed") {
                Rows {
                    ForEach(phrases, id: \.self) { phrase in
                        HStack(spacing: 12) {
                            Text(phrase)
                                .fontDesign(.monospaced)
                                .foregroundStyle(RimeSpellerPatch.isValidAsciiPhrase(phrase)
                                                 ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
                            Spacer(minLength: 0)
                            IconButton(symbol: "xmark", name: "Delete") {
                                phrases.removeAll { $0 == phrase }
                            }
                        }
                        .padding(.trailing, -IconButton.inset)
                    }
                    HStack(spacing: 8) {
                        Field(placeholder: "a.m.", text: $phrase, scheme: scheme, isCode: true)
                            .frame(width: 130)
                        Button("Add", action: addPhrase)
                            .buttonStyle(PaneButtonStyle(accent: scheme))
                            .disabled(newPhrase == nil)
                    }
                    .onSubmit(addPhrase)
                    .padding(.vertical, 10)
                }
            }
        }
        .onChange(of: rules) { SettingsStore.saveSpellerRules(rules) }
        .onChange(of: phrases) { SettingsStore.saveAsciiPhrases(phrases) }
    }

    private func addRule() {
        guard let newRule else { return }
        rules.append(newRule)
        input = ""
        match = ""
    }

    private func addPhrase() {
        guard let newPhrase else { return }
        phrases.append(newPhrase)
        phrase = ""
    }
}

private struct Spelling: View {
    let input: String
    let match: String

    var body: some View {
        HStack(spacing: 10) {
            Text(input)
            Arrow()
            Text(match)
        }
        .fontDesign(.monospaced)
    }
}

private struct Arrow: View {
    var body: some View {
        Image(systemName: "arrow.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityLabel("for")
    }
}
