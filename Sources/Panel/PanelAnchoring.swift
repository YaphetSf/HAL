import AppKit

/// The one anchoring rule for every caret-hung panel (candidate window, AI Editing): below
/// the caret, above it when the bottom of the screen is in the way, and never off the side.
enum PanelAnchoring {
    enum Side { case below, above }

    /// Between the line of text and a panel's visible edge.
    private static let gap: CGFloat = 5

    /// The screen the caret is on, or nil when the client did not really say where it is:
    /// some answer with an empty rectangle, others with one far off the desktop.
    static func screen(for caret: NSRect) -> NSScreen? {
        guard caret.height > 0 else { return nil }
        let point = NSPoint(x: caret.minX, y: caret.midY)
        return NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    }

    /// `caret` if it can be used, else the mouse, which is usually where the user clicked
    /// before typing.
    static func anchor(_ caret: NSRect) -> NSRect {
        guard screen(for: caret) == nil else { return caret }
        let mouse = NSEvent.mouseLocation
        return NSRect(x: mouse.x, y: mouse.y - 10, width: 1, height: 20)
    }

    /// - Parameter height: of what is visible, so without a panel's transparent margin.
    static func side(for height: CGFloat, caret: NSRect) -> Side {
        caret.minY - gap - height >= visibleFrame(for: caret).minY ? .below : .above
    }

    /// - Parameter margin: the transparent border a panel keeps for its shadow. It does not
    ///   count as part of the panel, neither against the text nor at the edge of the screen.
    static func frame(for size: NSSize, margin: CGFloat, caret: NSRect, side: Side) -> NSRect {
        let visible = visibleFrame(for: caret).insetBy(dx: -margin, dy: -margin)
        let y = side == .below ? caret.minY - gap + margin - size.height : caret.maxY + gap - margin
        return NSRect(x: min(max(caret.minX - margin, visible.minX), max(visible.minX, visible.maxX - size.width)),
                      y: min(max(y, visible.minY), max(visible.minY, visible.maxY - size.height)),
                      width: size.width, height: size.height)
    }

    private static func visibleFrame(for caret: NSRect) -> NSRect {
        (screen(for: caret) ?? NSScreen.main)?.visibleFrame ?? .zero
    }
}
