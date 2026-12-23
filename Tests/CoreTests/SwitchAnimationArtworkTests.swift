import AppKit
import XCTest

/// D26: importing, replacing and losing the user's artwork. Every failure here has to end
/// as "draw a ball instead", never as an error the input method must handle.
final class SwitchAnimationArtworkTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HALArtworkTests-\(UUID().uuidString)")
        SettingsStore.directoryOverride = directory
    }

    override func tearDown() {
        SettingsStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func write(_ contents: String, as name: String) throws -> URL {
        let url = directory.appendingPathComponent("source-\(name)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func svg(_ fill: String = "#3b7") -> String {
        """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">\
        <circle cx="50" cy="50" r="40" fill="\(fill)"/></svg>
        """
    }

    private var installedFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: SwitchAnimationArtwork.directory.path)) ?? [])
            .sorted()
    }

    private func pixels(_ name: String) throws -> CGSize {
        let url = try XCTUnwrap(SwitchAnimationArtwork.url(named: name))
        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
        return CGSize(width: image.pixelsWide, height: image.pixelsHigh)
    }

    func testADrawingIsStoredAsASmallPicture() throws {
        let source = try write(svg(), as: "cat.svg")
        let name = try SwitchAnimationArtwork.install(from: source)

        XCTAssertEqual(name, "custom1.png")
        XCTAssertEqual(installedFiles, ["custom1.png"])
        XCTAssertEqual(try pixels(name), CGSize(width: 256, height: 256))
        let corner = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: XCTUnwrap(SwitchAnimationArtwork.url(named: name)))))
        XCTAssertEqual(corner.colorAt(x: 0, y: 0)?.alphaComponent, 0, "transparent stays transparent")

        // The copy is the point: deleting the original must not disturb the artwork.
        try FileManager.default.removeItem(at: source)
        XCTAssertNotNil(SwitchAnimationArtwork.image(for: .custom(name)))
    }

    func testAPhotoIsScaledDownInItsOwnProportions() throws {
        let photo = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3000, pixelsHigh: 1500,
                                                   bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                                   bytesPerRow: 0, bitsPerPixel: 0))
        let source = directory.appendingPathComponent("photo.jpg")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(photo.representation(using: .jpeg, properties: [:])).write(to: source)
        XCTAssertEqual(try pixels(SwitchAnimationArtwork.install(from: source)), CGSize(width: 256, height: 128))
    }

    func testEveryImportIsKeptAndNumbered() throws {
        let first = try SwitchAnimationArtwork.install(from: write(svg(), as: "first.svg"))
        let second = try SwitchAnimationArtwork.install(from: write(svg("#c33"), as: "second.SVG"))

        XCTAssertEqual(first, "custom1.png")
        XCTAssertEqual(second, "custom2.png")
        XCTAssertEqual(SwitchAnimationArtwork.installedNames, ["custom1.png", "custom2.png"])
    }

    func testRemovingOneFreesItsNumberForTheNextImport() throws {
        _ = try SwitchAnimationArtwork.install(from: write(svg(), as: "first.svg"))
        let second = try SwitchAnimationArtwork.install(from: write(svg(), as: "second.svg"))
        SwitchAnimationArtwork.remove(named: second)

        XCTAssertEqual(SwitchAnimationArtwork.installedNames, ["custom1.png"])
        XCTAssertEqual(try SwitchAnimationArtwork.install(from: write(svg(), as: "third.png")),
                       "custom2.png")
    }

    func testAFileMacOSCannotReadIsRefused() throws {
        let source = try write("this is not an image", as: "notes.txt")
        XCTAssertThrowsError(try SwitchAnimationArtwork.install(from: source)) { error in
            XCTAssertEqual(error as? SwitchAnimationArtwork.ImportError, .unreadable)
        }
        XCTAssertTrue(installedFiles.isEmpty)
    }

    func testAnOversizedFileIsRefusedWithoutBeingInstalled() throws {
        let source = directory.appendingPathComponent("huge.svg")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let file = try FileHandle(forWritingTo: source)
        try file.truncate(atOffset: UInt64(SwitchAnimationArtwork.maximumByteCount + 1))
        XCTAssertThrowsError(try SwitchAnimationArtwork.install(from: source)) { error in
            XCTAssertEqual(error as? SwitchAnimationArtwork.ImportError, .tooLarge)
        }
        XCTAssertTrue(installedFiles.isEmpty)
    }

    func testMissingOrEscapingNamesFallBackToTheBuiltInBall() throws {
        XCTAssertNil(SwitchAnimationArtwork.image(for: .custom("gone.svg")))
        XCTAssertNil(SwitchAnimationArtwork.url(named: "../../Settings.json"),
                     "a hand-edited Settings.json must not point at an arbitrary path")

        let name = try SwitchAnimationArtwork.install(from: write(svg(), as: "cat.svg"))
        XCTAssertNotNil(SwitchAnimationArtwork.image(for: .custom(name)))
        try FileManager.default.removeItem(at: XCTUnwrap(SwitchAnimationArtwork.url(named: name)))
        XCTAssertNil(SwitchAnimationArtwork.image(for: .custom(name)), "a deleted file is not an error")
    }

    func testRemovingGoesBackToNothingInstalled() throws {
        let name = try SwitchAnimationArtwork.install(from: write(svg(), as: "cat.svg"))
        SwitchAnimationArtwork.remove(named: name)
        XCTAssertTrue(installedFiles.isEmpty)
        XCTAssertNil(SwitchAnimationArtwork.image(for: .custom(name)))
    }

    func testTheChoiceRoundTripsThroughSettingsJson() throws {
        XCTAssertEqual(SettingsStore.load().switchAnimation, .miku, "the bundled artwork is the default")
        SettingsStore.saveSwitchAnimation(.custom("switch-animation.svg"))
        XCTAssertEqual(SettingsStore.load().switchAnimation, .custom("switch-animation.svg"))
        SettingsStore.saveSwitchAnimation(.serve)
        XCTAssertEqual(SettingsStore.load().switchAnimation, .serve)
        XCTAssertNil(SwitchAnimationArtwork.image(for: .serve), "the serve brings its own ball")
    }

    func testAnUnreadableChoiceFallsBackToTheDefault() throws {
        let json = #"{"switchAnimation":"file:"}"#.data(using: .utf8)!
        XCTAssertEqual(try JSONDecoder().decode(UserSettings.self, from: json).switchAnimation,
                       .custom(""), "an empty name is still a custom choice; url(named:) rejects it")
        XCTAssertNil(SwitchAnimationArtwork.url(named: ""))
        let legacy = #"{"switchAnimation":"switch-animation.svg"}"#.data(using: .utf8)!
        XCTAssertEqual(try JSONDecoder().decode(UserSettings.self, from: legacy).switchAnimation,
                       .miku, "anything unrecognized is the default, never a crash")
    }

    func testImportsSurvivePickingAnotherChoice() throws {
        let name = try SwitchAnimationArtwork.install(from: write(svg(), as: "cat.svg"))
        SettingsStore.saveSwitchAnimation(.serve)
        XCTAssertEqual(SwitchAnimationArtwork.installedNames, [name],
                       "picking another choice must not throw the user's import away")
    }
}
