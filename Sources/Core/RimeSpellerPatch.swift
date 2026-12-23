import Foundation

/// Writes HAL's marked patch block into `rime_ice.custom.yaml`: the user's fuzzy rules (D21)
/// as `speller/algebra/+`, ASCII pass phrases (D23), the removed words (D29), and the two menu
/// settings HAL's own candidate list rests on (D32). Rules are stored in user direction
/// (input → match) and inverted here into rime's `derive/^match$/input/`. Everything outside
/// the markers is the user's to edit (D12) and is preserved verbatim.
enum RimeSpellerPatch {
    private static let beginMarker = "# HAL speller rules begin"
    private static let endMarker = "# HAL speller rules end"

    /// Blocks written before 2026-08-26, when the page was a single din-ding toggle.
    private static let legacyMarkers = [("# HAL fuzzy din-ding begin", "# HAL fuzzy din-ding end")]

    static func schemaPatchURL(in userDirectory: URL) -> URL {
        userDirectory.appendingPathComponent("rime_ice.custom.yaml")
    }

    /// Returns whether the file changed, which is what makes a redeploy worth its time (D33).
    @discardableResult
    static func write(settings: UserSettings, removedWords: [String],
                      in userDirectory: URL) -> Bool {
        let url = schemaPatchURL(in: userDirectory)
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var foreign = existing
        for (begin, end) in [(beginMarker, endMarker)] + legacyMarkers {
            let pattern = "(?s)\\n?\\Q\(begin)\\E.*?\\Q\(end)\\E\\n?"
            foreign = foreign.replacingOccurrences(of: pattern, with: "",
                                                   options: .regularExpression)
        }
        foreign = foreign.trimmingCharacters(in: .whitespacesAndNewlines)
        let block = ([beginMarker, "patch:"] + entries(settings: settings, removedWords: removedWords)
                     + [endMarker]).joined(separator: "\n")
        let content = foreign.isEmpty ? block : foreign + "\n\n" + block
        guard content != existing else { return false }

        let previous = modificationDate(of: url)
        do {
            try FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            SettingsStore.log.error("could not write rime_ice.custom.yaml: \(error.localizedDescription, privacy: .public)")
            return false
        }
        // librime compares modification times in whole seconds and would miss the second of
        // two changes made within one.
        if let previous, let written = modificationDate(of: url),
           Int(written.timeIntervalSince1970) <= Int(previous.timeIntervalSince1970) {
            try? FileManager.default.setAttributes(
                [.modificationDate: previous.addingTimeInterval(1)], ofItemAtPath: url.path)
        }
        return true
    }

    private static func entries(settings: UserSettings, removedWords: [String]) -> [String] {
        // The list, its pages and the digits belong to HAL (D32). With one candidate on
        // librime's page and its select keys moved up by one, no digit ever picks there, and
        // the recognizer in front of it still takes the digits of R12 or v1.
        var lines = ["  \"menu/page_size\": 1",
                     "  \"menu/alternative_select_keys\": \"\\t1234567890\""]
        let active = settings.spellerRules.filter {
            $0.isEnabled && SpellerRule.isValid(input: $0.input, match: $0.match)
        }
        if !active.isEmpty {
            lines.append("  \"speller/algebra/+\":")
            lines += active.map { "    - \(quoted("derive/\($0.anchoredMatch)/\($0.input)/"))" }
        }
        if let pattern = recognizerPattern(forAsciiPhrases: settings.asciiPhrases) {
            lines.append("  \"recognizer/patterns/hal_ascii_pass\": \(quoted(pattern))")
        }
        // A one-character word can be the only entry under its code (rime-ice's A–Z, 给),
        // and librime 1.17 crashes once dictionary_exclude empties that group (D29).
        let excluded = removedWords.filter { $0.count > 1 }
        if !excluded.isEmpty {
            lines.append("  \"translator/dictionary_exclude\":")
            lines += excluded.map { "    - \(quoted($0))" }
        }
        return lines
    }

    /// A candidate can start with `[`, `'` or `@`, and one unparsable line would cost the
    /// whole patch.
    private static func quoted(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func modificationDate(of url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    /// A phrase passes through the punctuation layer only while the recognizer sees the
    /// input as a match, so the regex has to full-match every intermediate state of
    /// typing the phrase: "e.g." becomes `^e(\.)?(g(\.)?)?$` (D23).
    static func recognizerPattern(forAsciiPhrases phrases: [String]) -> String? {
        let automata = phrases.compactMap { automaton(for: $0) }
        guard !automata.isEmpty else { return nil }
        return "^(" + automata.joined(separator: "|") + ")$"
    }

    /// `abc` -> `a(b(c)?)?`. Every prefix of the phrase full-matches; unrelated input does not.
    private static func automaton(for phrase: String) -> String? {
        let scalars = Array(phrase.unicodeScalars)
        guard isValidAsciiPhrase(phrase), scalars.count > 1 else { return nil }
        var body = escape(scalars[0])
        for scalar in scalars[1...] {
            body += "(" + escape(scalar)
        }
        body += String(repeating: ")?", count: scalars.count - 1)
        return body
    }

    static func isValidAsciiPhrase(_ phrase: String) -> Bool {
        let scalars = Array(phrase.unicodeScalars)
        guard let first = scalars.first, first.properties.isAlphabetic,
              scalars.allSatisfy({ $0.isASCII && !$0.properties.isWhitespace && $0 != "/" })
        else { return false }
        return true
    }

    private static func escape(_ scalar: Unicode.Scalar) -> String {
        scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) ? String(scalar) : "\\\(scalar)"
    }
}
