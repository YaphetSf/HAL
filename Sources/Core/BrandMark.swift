import AppKit

/// The one brand mark: the bundled `logo.svg`. Every logo surface draws it — the sidebar,
/// About, the install hero, the menu bar item, the switch-animation stamp, and (via
/// scripts/generate-app-icon.swift) the App Icon and the input-method menu icon. Swapping
/// the logo is replacing that single file and rerunning the script.
enum BrandMark {
    /// The mark in full colour, for HAL's own surfaces.
    static let image = Bundle.main.url(forResource: "logo", withExtension: "svg")
        .flatMap(NSImage.init(contentsOf:))

    /// The mark for the menu bar, rasterised at 3× — the SVG-backed image carries no bitmap
    /// layer, and the status item's drawing path renders nothing without one. Deliberately
    /// not a template: templates keep only the alpha channel, and the artwork is uniformly
    /// opaque, so a template collapses to a flat silhouette — the face lives in the colours.
    static let menuBarImage: NSImage? = {
        guard let bitmap = BrandMark.image?.bitmap(width: 48, height: 48) else { return nil }
        bitmap.size = NSSize(width: 16, height: 16)
        let image = NSImage()
        image.addRepresentation(bitmap)
        return image
    }()
}

extension NSImage {
    /// The image drawn into this many pixels, whatever the display.
    func bitmap(width: Int, height: Int) -> NSBitmapImageRep? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        return bitmap
    }
}
