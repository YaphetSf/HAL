import Foundation
import OSLog

/// One fuzzy rule in user direction (D21): typing `input` also matches candidates whose
/// syllable is `match` — e.g. `din → ding` means typing "din" offers 定/顶/丁. Rime's
/// `derive` runs the other way (dictionary → derived spelling), so the patch writer
/// inverts it: `derive/^ding$/din/`.
struct SpellerRule: Codable, Equatable, Identifiable {
    var id = UUID()
    var input: String
    var match: String
    var isEnabled = true

    static let dinToDing = SpellerRule(input: "din", match: "ding", isEnabled: false)

    private static let regexMetacharacters = Set("^$()[]|*+?.\\")

    /// Plain matches anchor to whole syllables (`ding` becomes `^ding$`); anything
    /// containing regex metacharacters passes through untouched, which is how suffix
    /// rules like `ang$` (all -ang syllables) stay expressible.
    var anchoredMatch: String {
        match.contains(where: { Self.regexMetacharacters.contains($0) }) ? match : "^\(match)$"
    }

    /// `/` would break the derive expression and whitespace would break the yaml line.
    static func isValid(input: String, match: String) -> Bool {
        let characters = input + match
        guard !input.isEmpty, !match.isEmpty else { return false }
        return !characters.contains("/") && characters.allSatisfy { !$0.isWhitespace }
    }
}

/// The small settings payload shared by the input method and HAL control center (D21/D22). New fields decode
/// with defaults so an existing appearance-only Settings.json keeps working.
struct UserSettings: Codable, Equatable {
    static let defaultEnglishCompletionDelay: TimeInterval = 0.075
    static let englishCompletionDelayRange: ClosedRange<TimeInterval> = 0...0.3
    static let defaultAsciiPhrases = ["e.g.", "i.e.", "etc."]
    /// Selection numbers 1-9 stay unambiguous, so the ceiling is 9 (D21).
    static let candidatePageSizeRange = 3...9
    static let defaultCandidatePageSize = 5
    /// How wide the candidate window may grow before a single long candidate gets
    /// ellipsized instead of pushing the row off screen (D21). Applied by the panel on
    /// every show, so a change reaches the next candidate window without a restart.
    static let candidateWindowMaxWidthRange = 200.0...900.0
    static let defaultCandidateWindowMaxWidth = 640.0

    var candidateColorScheme: CandidateColorScheme
    /// The user-built schemes (D21), selectable beside the presets; the live one is named
    /// by `candidateColorScheme.customID`.
    var customColorSchemes: [CustomColorScheme]
    var englishCompletionDelay: TimeInterval
    /// Candidates per page in the candidate window (D21, D32), 3-9.
    var candidatePageSize: Int
    /// Hard cap on the candidate window's width (D21); a single candidate longer than
    /// the cap is ellipsized instead of stretching the row off screen. Read live by the
    /// panel on every show, so it applies to the next candidate window without a restart.
    var candidateWindowMaxWidth: Double
    var spellerRules: [SpellerRule]
    var asciiPhrases: [String]
    /// What a mode switch plays: an artwork stamp or the tennis serve (D26).
    var switchAnimation: SwitchAnimationChoice
    /// AI-edit provider and its endpoint configuration (D28).
    var aiEdit: AIEditSettings
    /// Top-row keys that send their plain F-key instead of their system function (D30).
    var functionKeys: Set<TopRowKey>

    init(candidateColorScheme: CandidateColorScheme = .mono,
         customColorSchemes: [CustomColorScheme] = [],
         englishCompletionDelay: TimeInterval = Self.defaultEnglishCompletionDelay,
         candidatePageSize: Int = Self.defaultCandidatePageSize,
         candidateWindowMaxWidth: Double = Self.defaultCandidateWindowMaxWidth,
         spellerRules: [SpellerRule] = [SpellerRule.dinToDing],
         asciiPhrases: [String] = UserSettings.defaultAsciiPhrases,
         switchAnimation: SwitchAnimationChoice = .miku,
         aiEdit: AIEditSettings = AIEditSettings(),
         functionKeys: Set<TopRowKey> = []) {
        self.candidateColorScheme = candidateColorScheme
        self.customColorSchemes = customColorSchemes
        self.englishCompletionDelay = Self.clamp(englishCompletionDelay)
        self.candidatePageSize = Self.clampPageSize(candidatePageSize)
        self.candidateWindowMaxWidth = Self.clampMaxWidth(candidateWindowMaxWidth)
        self.spellerRules = spellerRules
        self.asciiPhrases = asciiPhrases
        self.switchAnimation = switchAnimation
        self.aiEdit = aiEdit
        self.functionKeys = functionKeys
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        candidateColorScheme = try values.decodeIfPresent(CandidateColorScheme.self,
                                                           forKey: .candidateColorScheme) ?? .mono
        customColorSchemes = try values.decodeIfPresent([CustomColorScheme].self,
                                                          forKey: .customColorSchemes) ?? []
        let delay = try values.decodeIfPresent(TimeInterval.self,
                                                forKey: .englishCompletionDelay)
            ?? Self.defaultEnglishCompletionDelay
        englishCompletionDelay = Self.clamp(delay)
        candidatePageSize = Self.clampPageSize(
            try values.decodeIfPresent(Int.self, forKey: .candidatePageSize)
                ?? Self.defaultCandidatePageSize)
        candidateWindowMaxWidth = Self.clampMaxWidth(
            try values.decodeIfPresent(Double.self, forKey: .candidateWindowMaxWidth)
                ?? Self.defaultCandidateWindowMaxWidth)
        if let rules = try values.decodeIfPresent([SpellerRule].self, forKey: .spellerRules) {
            spellerRules = rules
        } else {
            // Settings.json written before 2026-08-26 only had the din-ding toggle.
            var migrated = SpellerRule.dinToDing
            migrated.isEnabled = try values.decodeIfPresent(Bool.self, forKey: .fuzzyDinToDing) ?? false
            spellerRules = [migrated]
        }
        asciiPhrases = try values.decodeIfPresent([String].self, forKey: .asciiPhrases)
            ?? Self.defaultAsciiPhrases
        switchAnimation = (try? values.decodeIfPresent(SwitchAnimationChoice.self,
                                                    forKey: .switchAnimation)) ?? .miku
        aiEdit = (try? values.decodeIfPresent(AIEditSettings.self,
                                                 forKey: .aiEdit)) ?? AIEditSettings()
        // Stored as F-key numbers; one hand-edited out of range drops alone.
        let functionKeyNumbers = (try? values.decodeIfPresent([Int].self, forKey: .functionKeys)) ?? []
        functionKeys = Set(functionKeyNumbers.compactMap(TopRowKey.init(rawValue:)))
    }

    /// `fuzzyDinToDing` exists only so pre-2026-08-26 Settings.json still decodes; it is
    /// never written back.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(candidateColorScheme, forKey: .candidateColorScheme)
        try container.encode(customColorSchemes, forKey: .customColorSchemes)
        try container.encode(englishCompletionDelay, forKey: .englishCompletionDelay)
        try container.encode(candidatePageSize, forKey: .candidatePageSize)
        try container.encode(candidateWindowMaxWidth, forKey: .candidateWindowMaxWidth)
        try container.encode(spellerRules, forKey: .spellerRules)
        try container.encode(asciiPhrases, forKey: .asciiPhrases)
        try container.encode(switchAnimation, forKey: .switchAnimation)
        try container.encode(aiEdit, forKey: .aiEdit)
        try container.encode(functionKeys.sorted().map(\.rawValue), forKey: .functionKeys)
    }

    private enum CodingKeys: String, CodingKey {
        case candidateColorScheme
        case customColorSchemes
        case englishCompletionDelay
        case candidatePageSize
        case candidateWindowMaxWidth
        case spellerRules
        case asciiPhrases
        case switchAnimation
        case aiEdit
        case functionKeys
        case fuzzyDinToDing
    }

    private static func clamp(_ delay: TimeInterval) -> TimeInterval {
        min(max(delay, englishCompletionDelayRange.lowerBound),
            englishCompletionDelayRange.upperBound)
    }

    /// Settings.json is hand-editable; anything outside the selectable range clamps in.
    private static func clampPageSize(_ size: Int) -> Int {
        min(max(size, candidatePageSizeRange.lowerBound),
            candidatePageSizeRange.upperBound)
    }

    private static func clampMaxWidth(_ width: Double) -> Double {
        min(max(width, candidateWindowMaxWidthRange.lowerBound),
            candidateWindowMaxWidthRange.upperBound)
    }
}

/// The directory HAL's two processes share, and Settings.json in it. No XPC or App Group: the
/// control center writes atomically and HAL loads at the next relevant event. The writer lives
/// in the settings app target (`SettingsWriter.swift`), which is what keeps Settings.json
/// single-writer.
enum SettingsStore {
    static let log = Logger(subsystem: "com.hal.inputmethod", category: "settings")

    /// Test isolation only: redirects reads and writes away from the user's real
    /// `~/Library/Application Support/HAL`. Never set in production.
    nonisolated(unsafe) static var directoryOverride: URL?

    private static let standardDirectory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HAL")

    /// Settings.json, the two word lists and D26's artwork live side by side in here.
    static var directory: URL {
        directoryOverride ?? standardDirectory
    }

    /// Every access in a process happens on its main thread: IMK key handling, panels, and
    /// the settings app are all main-thread callers. That is the same contract
    /// `RimeRuntime.api` rests on; the compiler cannot see it.
    nonisolated(unsafe) static let file = SharedFile("Settings.json", fallback: UserSettings())

    static var url: URL { file.url }

    static func load() -> UserSettings {
        file.load()
    }
}
