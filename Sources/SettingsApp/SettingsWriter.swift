import Foundation

/// Everything that writes Settings.json. The settings app is the single writer — the
/// input method process only ever reads — and this file compiling into the settings
/// app target, and not into the input method, is what enforces that.
extension SettingsStore {
    static func saveColorSchemes(_ current: CandidateColorScheme, custom: [CustomColorScheme]) {
        var settings = load()
        settings.candidateColorScheme = current
        settings.customColorSchemes = custom
        save(settings)
    }

    static func saveEnglishCompletionDelay(_ delay: TimeInterval) {
        var settings = load()
        settings.englishCompletionDelay = UserSettings(englishCompletionDelay: delay)
            .englishCompletionDelay
        save(settings)
    }

    static func saveCandidatePageSize(_ size: Int) {
        var settings = load()
        settings.candidatePageSize = UserSettings(candidatePageSize: size).candidatePageSize
        save(settings)
    }

    static func saveCandidateWindowMaxWidth(_ width: Double) {
        var settings = load()
        settings.candidateWindowMaxWidth = UserSettings(candidateWindowMaxWidth: width)
            .candidateWindowMaxWidth
        save(settings)
    }

    static func saveSpellerRules(_ rules: [SpellerRule]) {
        var settings = load()
        settings.spellerRules = rules
        save(settings)
    }

    static func saveAsciiPhrases(_ phrases: [String]) {
        var settings = load()
        settings.asciiPhrases = phrases
        save(settings)
    }

    static func saveSwitchAnimation(_ choice: SwitchAnimationChoice) {
        var settings = load()
        settings.switchAnimation = choice
        save(settings)
    }

    static func saveAIEdit(_ aiEdit: AIEditSettings) {
        var settings = load()
        settings.aiEdit = aiEdit
        save(settings)
    }

    static func saveFunctionKeys(_ keys: Set<TopRowKey>) {
        var settings = load()
        settings.functionKeys = keys
        save(settings)
    }

    /// Most settings are read at the next key press; the key mapping (D30) and librime's patch
    /// (D33) are not, so the input method is told as well.
    private static func save(_ settings: UserSettings) {
        file.save(settings)
        SharedChange.controlCenter.announce()
    }
}
