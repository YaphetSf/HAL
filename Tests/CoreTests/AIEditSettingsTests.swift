import XCTest

final class AIEditSettingsTests: XCTestCase {
    private func decode(_ json: String) throws -> AIEditSettings {
        try JSONDecoder().decode(UserSettings.self, from: Data(json.utf8)).aiEdit
    }

    func testAppleIntelligenceIsTheDefaultAndComesFirst() throws {
        XCTAssertEqual(try decode("{}"), AIEditSettings())
        XCTAssertEqual(AIEditSettings().provider, .appleOnDevice)
        XCTAssertNil(AIEditSettings().endpoint)
        XCTAssertEqual(AIEditProvider.allCases, [.appleOnDevice, .openAICompatible])
    }

    func testEverySettingSurvivesTheFile() throws {
        var settings = AIEditSettings()
        settings.provider = .openAICompatible
        settings.endpointURL = "http://192.168.1.10:8901/v1/chat/completions"
        settings.timeout = 30
        settings.rephrasePrompt = "Rewrite this in my house style."
        let data = try JSONEncoder().encode(UserSettings(aiEdit: settings))
        XCTAssertEqual(try JSONDecoder().decode(UserSettings.self, from: data).aiEdit, settings)
    }

    /// A field from another version must not take the server's address down with it.
    func testOneBadFieldLeavesTheOthersAlone() throws {
        let settings = try decode("""
            {"aiEdit":{"provider":"somethingNew","endpointURL":"studio:8901","timeout":"soon"}}
            """)
        XCTAssertEqual(settings.provider, .appleOnDevice)
        XCTAssertEqual(settings.endpointURL, "studio:8901")
        XCTAssertEqual(settings.timeout, AIEditSettings.defaultTimeout)
    }

    func testOnlyAPromptOfTheUsersOwnIsStored() {
        var settings = AIEditSettings()
        let standard = settings.rephrasePrompt
        settings.rephrasePrompt = "Mine"
        XCTAssertEqual(settings.customRephrasePrompt, "Mine")
        for text in [standard, "", " \n"] {
            settings.rephrasePrompt = text
            XCTAssertNil(settings.customRephrasePrompt)
            XCTAssertEqual(settings.rephrasePrompt, standard)
        }
    }

    func testTheRestOfTheAddressIsFilledIn() {
        let full = "http://studio:8901/v1/chat/completions"
        let addresses = ["studio:8901": full, " http://studio:8901/ ": full, "http://studio:8901/v1": full,
                         "http://studio:8901/v1/": full, full: full,
                         "https://api.example.com/openai/chat": "https://api.example.com/openai/chat",
                         "192.168.1.10:8901": "http://192.168.1.10:8901/v1/chat/completions"]
        var settings = AIEditSettings()
        for (typed, endpoint) in addresses {
            settings.endpointURL = typed
            XCTAssertEqual(settings.endpoint?.absoluteString, endpoint, typed)
        }
        for typed in ["", "  ", "ftp://studio/v1", "http://"] {
            settings.endpointURL = typed
            XCTAssertNil(settings.endpoint, typed)
        }
    }
}
