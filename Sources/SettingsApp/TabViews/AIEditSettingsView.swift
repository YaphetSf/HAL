import SwiftUI

/// Which model edits the selection, and how Rephrase should write (D28).
struct AIEditSettingsView: View {
    let scheme: CandidateColorScheme

    @State private var settings: AIEditSettings
    /// The editor's own copy: the setting reads as HAL's prompt again the moment it is
    /// empty, which would refill the editor under the user's cursor.
    @State private var prompt: String
    @State private var trial = Trial.none
    @State private var trialNumber = 0
    @FocusState private var isEditingAddress: Bool

    /// What came of one short edit by the chosen model.
    private enum Trial: Equatable {
        case none
        case running
        case answered(Duration)
        case failed(String)
    }

    private static let recommendedModel = "Qwen3.5-9B-MLX-4bit"

    init(scheme: CandidateColorScheme) {
        self.scheme = scheme
        let settings = SettingsStore.load().aiEdit
        _settings = State(initialValue: settings)
        _prompt = State(initialValue: settings.rephrasePrompt)
    }

    var body: some View {
        Page {
            Rows {
                Setting(name: "Model") {
                    Choice(name: "Model", options: AIEditProvider.allCases, selection: $settings.provider,
                           scheme: scheme, label: \.label)
                }
                if settings.provider == .openAICompatible {
                    Setting(name: "Address") {
                        Field(placeholder: "localhost:8080", text: $settings.endpointURL, scheme: scheme, isCode: true)
                            .focused($isEditingAddress)
                            .onSubmit { trialNumber += 1 }
                            .frame(maxWidth: 420)
                    }
                    Setting(name: "Timeout") {
                        Choice(name: "Timeout", options: AIEditSettings.timeoutChoices, selection: $settings.timeout,
                               scheme: scheme) { "\(Int($0)) s" }
                    }
                    Setting(name: "Recommended model") {
                        ExternalLink(title: Self.recommendedModel,
                                     url: "https://huggingface.co/mlx-community/\(Self.recommendedModel)", scheme: scheme)
                    }
                }
                HStack(spacing: 12) {
                    Button("Test") { trialNumber += 1 }
                        .buttonStyle(PaneButtonStyle())
                        .disabled(trial == .running)
                    outcome
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
            }
            PageSection(title: "Rephrase prompt") {
                TextEditor(text: $prompt)
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .padding(10)
                    .frame(height: 230)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.32)))
                    .accessibilityLabel("Rephrase prompt")
            } accessory: {
                if settings.customRephrasePrompt != nil {
                    Button("Reset") { prompt = AIEditAction.rephrase.prompt.instructions }
                        .buttonStyle(.plain)
                        .foregroundStyle(scheme.accentEnd.color)
                }
            }
        }
        .onChange(of: prompt) { settings.rephrasePrompt = prompt }
        .autosave(settings, SettingsStore.saveAIEdit)
        .onChange(of: settings.provider) { trialNumber += 1 }
        .onChange(of: settings.endpointURL) { trial = .none }
        .onChange(of: isEditingAddress) { _, isEditing in
            if !isEditing, trial == .none, settings.endpoint != nil { trialNumber += 1 }
        }
        .task(id: trialNumber) {
            guard trialNumber > 0 else { return }
            trial = .running
            let result = await Self.tryOut(settings)
            if !Task.isCancelled { trial = result }
        }
    }

    @ViewBuilder private var outcome: some View {
        switch trial {
        case .none:
            // What HAL made of an address that was not typed in full.
            if settings.provider == .openAICompatible, let endpoint = settings.endpoint?.absoluteString,
               endpoint != settings.endpointURL {
                Text(endpoint)
                    .fontDesign(.monospaced)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        case .running:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Testing")
        case .answered(let time):
            Text("Answered in \((time / .seconds(1)).formatted(.number.precision(.fractionLength(1)))) s")
                .foregroundStyle(.secondary)
        case .failed(let reason):
            Text(reason)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
    }

    /// One sentence through the engine the settings describe, the way the input method runs it.
    private static func tryOut(_ settings: AIEditSettings) async -> Trial {
        let request = AIEditRequest(.correct, text: "There is two mistake here.", settings: settings)
        let start = ContinuousClock.now
        return await withTaskGroup(of: Trial.self) { group in
            group.addTask {
                do {
                    for try await _ in AIEditEngineFactory.active(settings: settings).edit(request) {}
                    return .answered(ContinuousClock.now - start)
                } catch {
                    return .failed(error.localizedDescription)
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(settings.timeout))
                return .failed(AIEditError.noAnswer(seconds: Int(settings.timeout)).localizedDescription)
            }
            defer { group.cancelAll() }
            return await group.next() ?? .none
        }
    }
}
