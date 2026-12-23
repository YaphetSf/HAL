import Foundation

/// Which protocol performs the selection edit. A user-owned server can run on
/// this Mac, another machine on the LAN, or a remote host; those are deployment
/// details of the same OpenAI-compatible provider.
enum AIEditProvider: String, Codable, CaseIterable, Identifiable {
    case appleOnDevice
    case openAICompatible

    var id: Self { self }

    var label: String {
        switch self {
        case .appleOnDevice: "Apple Intelligence"
        case .openAICompatible: "OpenAI-compatible server"
        }
    }
}

/// User configuration for the selection edit (D28). Lives in the shared
/// Settings.json so the input method picks it up on the next selection without XPC.
struct AIEditSettings: Codable, Equatable {
    static let defaultTimeout: TimeInterval = 15
    static let timeoutChoices: [TimeInterval] = [10, 15, 30, 60]

    var provider: AIEditProvider = .appleOnDevice
    /// As the user typed it; `endpoint` is what gets called.
    var endpointURL = ""
    /// How long the model may go without writing anything.
    var timeout = AIEditSettings.defaultTimeout
    /// The user's own system prompt for Rephrase, or nil for HAL's, which an update may
    /// then improve.
    private(set) var customRephrasePrompt: String?

    var rephrasePrompt: String {
        get { customRephrasePrompt ?? AIEditAction.rephrase.prompt.instructions }
        set {
            let isBlank = newValue.allSatisfy(\.isWhitespace)
            customRephrasePrompt = isBlank || newValue == AIEditAction.rephrase.prompt.instructions ? nil : newValue
        }
    }

    /// The chat-completions address, with the parts every such server shares filled in: from
    /// `studio:8901` on, whatever the user left out.
    var endpoint: URL? {
        let typed = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty,
              var parts = URLComponents(string: typed.contains("://") ? typed : "http://" + typed),
              ["http", "https"].contains(parts.scheme?.lowercased()), parts.host?.isEmpty == false
        else { return nil }
        switch parts.path {
        case "", "/": parts.path = "/v1/chat/completions"
        case "/v1", "/v1/": parts.path = "/v1/chat/completions"
        default: break
        }
        return parts.url
    }
}

extension AIEditSettings {
    /// Field by field: one that is missing or unreadable must not take the server's address
    /// down with it.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        provider = (try? values.decodeIfPresent(AIEditProvider.self, forKey: .provider)) ?? .appleOnDevice
        endpointURL = (try? values.decodeIfPresent(String.self, forKey: .endpointURL)) ?? ""
        timeout = (try? values.decodeIfPresent(TimeInterval.self, forKey: .timeout)) ?? Self.defaultTimeout
        customRephrasePrompt = try? values.decodeIfPresent(String.self, forKey: .customRephrasePrompt)
    }
}
