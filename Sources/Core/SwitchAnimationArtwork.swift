import AppKit
import ImageIO
import UniformTypeIdentifiers

/// What a mode switch plays (D26) — one choice, not a skin switch plus an artwork switch.
/// `miku` is the artwork HAL ships with and starts on, `custom` is the user's own import,
/// and `serve` is the original tennis animation, which brings its own ball.
enum SwitchAnimationChoice: Equatable, Codable {
    case miku
    case serve
    case custom(String)

    /// Stored in Settings.json as `miku` / `serve` / `file:<name>`, so the settings file
    /// stays readable and hand-editable (D21). Anything unrecognized is the default.
    private static let filePrefix = "file:"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "serve":
            self = .serve
        case let raw where raw.hasPrefix(Self.filePrefix):
            self = .custom(String(raw.dropFirst(Self.filePrefix.count)))
        default:
            self = .miku
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .miku: try container.encode("miku")
        case .serve: try container.encode("serve")
        case .custom(let name): try container.encode(Self.filePrefix + name)
        }
    }
}

/// The user's own switch-animation artwork (D26). The control center imports it, the input
/// method reads it, and both go through this one type so the file layout and — more
/// importantly — the fallback story exist in exactly one place.
enum SwitchAnimationArtwork {
    /// The stamp draws the artwork at 58 pt, so an import is stored no larger than this.
    static let maximumPixelSize = 256
    /// Not a picture anyone means to use here, and not worth reading to find out.
    static let maximumByteCount = 64 * 1024 * 1024
    /// Imports are kept: each one lands as custom1, custom2, … and the user picks between
    /// them (D26). The number is what the control center shows as its name.
    static let customPrefix = "custom"

    static var directory: URL {
        SettingsStore.directory.appendingPathComponent("Artwork")
    }

    /// Settings.json holds a bare file name, never a path: a hand-edited settings file must
    /// not be able to point the input method at an arbitrary place on disk.
    static func url(named name: String) -> URL? {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { return nil }
        return directory.appendingPathComponent(name)
    }

    /// Every artwork the user has imported, oldest number first. They stay until removed:
    /// switching to Miku or the serve is not a reason to throw someone's picture away.
    static var installedNames: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .compactMap { name in index(of: name).map { (name, $0) } }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// `custom3.svg` -> 3. nil for anything that is not one of ours.
    static func index(of name: String) -> Int? {
        let stem = (name as NSString).deletingPathExtension
        guard stem.hasPrefix(customPrefix) else { return nil }
        return Int(stem.dropFirst(customPrefix.count))
    }

    enum ImportError: Error, Equatable {
        case tooLarge
        case unreadable
    }

    /// Stores a small copy in the artwork directory and returns the name to put in
    /// Settings.json. The original usually lives in Downloads, where it gets moved or
    /// deleted, and is often a photo the input method has no business holding in memory.
    @discardableResult
    static func install(from source: URL) throws -> String {
        // Size first, from the file system: dropping a 2 GB file should not read it.
        let declaredSize = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard declaredSize <= maximumByteCount else { throw ImportError.tooLarge }
        guard let png = thumbnail(of: try Data(contentsOf: source))?.representation(using: .png, properties: [:])
        else { throw ImportError.unreadable }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let taken = Set(installedNames.compactMap(index(of:)))
        let number = (1...).first { !taken.contains($0) } ?? taken.count + 1
        let name = "\(customPrefix)\(number).png"
        try png.write(to: directory.appendingPathComponent(name), options: .atomic)
        return name
    }

    /// Bitmaps go through ImageIO, which turns a photo the right way up and never holds all
    /// of it. What it cannot read is a drawing, SVG or PDF, and has no pixel size of its own.
    private static func thumbnail(of data: Data) -> NSBitmapImageRep? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetType(source) as String? != UTType.pdf.identifier,
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
           ] as CFDictionary) {
            return NSBitmapImageRep(cgImage: image)
        }
        guard let drawing = NSImage(data: data), drawing.size.width > 0, drawing.size.height > 0
        else { return nil }
        let scale = CGFloat(maximumPixelSize) / max(drawing.size.width, drawing.size.height)
        return drawing.bitmap(width: max(1, Int((drawing.size.width * scale).rounded())),
                              height: max(1, Int((drawing.size.height * scale).rounded())))
    }

    /// Removing one is the user's call; nothing else deletes an import.
    static func remove(named name: String) {
        guard let url = url(named: name) else { return }
        try? FileManager.default.removeItem(at: url)
        cache[url] = nil
    }

    /// nil means "draw a ball instead": every way a file can fail — missing, moved, or no
    /// longer decodable — lands here, and none of them is an error the input method has to
    /// handle.
    static func image(for choice: SwitchAnimationChoice) -> NSImage? {
        switch choice {
        case .serve:
            return nil
        case .miku:
            return BrandMark.image
        case .custom(let name):
            return url(named: name).flatMap(load)
        }
    }

    private static func load(_ url: URL) -> NSImage? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let cached = cache[url], cached.modified == modified { return cached.image }
        guard let modified, let image = NSImage(contentsOf: url) else {
            cache[url] = nil
            return nil
        }
        cache[url] = (modified, image)
        return image
    }

    /// Touched from the main thread only: the panel draws there and so does the control
    /// center. Same rationale as SettingsStore.directoryOverride.
    nonisolated(unsafe) private static var cache: [URL: (modified: Date, image: NSImage)] = [:]
}
