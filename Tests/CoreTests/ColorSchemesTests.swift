import XCTest

/// The schemes the Appearance page keeps beside the presets (D21).
@MainActor
final class ColorSchemesTests: XCTestCase {
    private var directory: URL!
    private let undo = UndoManager()

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hal-schemes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        SettingsStore.directoryOverride = directory
    }

    override func tearDown() async throws {
        SettingsStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func testANewSchemeStartsFromTheColorsInUse() throws {
        let schemes = ColorSchemes()
        schemes.pick(.preset(.forest))
        XCTAssertNil(schemes.editable)
        schemes.add()
        let new = try XCTUnwrap(schemes.editable)
        XCTAssertEqual(new.colors.accentStart, CandidateColorScheme.preset(.forest).accentStart)
        XCTAssertEqual(SettingsStore.load().candidateColorScheme, .custom(new))
        XCTAssertEqual(SettingsStore.load().customColorSchemes, [new])
    }

    func testADragIsSavedOnceItEnds() {
        let schemes = ColorSchemes()
        schemes.add()
        var colors = schemes.current.custom
        colors.glow = RGB(red: 1, green: 0, blue: 0)
        schemes.recolor(colors)
        XCTAssertEqual(schemes.current.glow, colors.glow)
        XCTAssertEqual(schemes.custom.first?.colors, colors)
        XCTAssertNotEqual(SettingsStore.load().customColorSchemes.first?.colors, colors)
        schemes.save()
        XCTAssertEqual(SettingsStore.load().customColorSchemes.first?.colors, colors)
        XCTAssertEqual(SettingsStore.load().candidateColorScheme, schemes.current)
    }

    func testARemovedSchemeComesBackInItsPlace() throws {
        let schemes = ColorSchemes()
        schemes.add()
        schemes.add()
        let first = try XCTUnwrap(schemes.custom.first)
        schemes.pick(.custom(first))
        schemes.remove(first, undo: undo)
        XCTAssertEqual(schemes.current, .mono)
        XCTAssertEqual(SettingsStore.load().customColorSchemes.count, 1)
        undo.undo()
        XCTAssertEqual(schemes.custom.first, first)
        XCTAssertEqual(SettingsStore.load().candidateColorScheme, .custom(first))
    }
}
