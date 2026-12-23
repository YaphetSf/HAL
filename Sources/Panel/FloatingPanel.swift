import AppKit
import SwiftUI

/// The window every HAL panel lives in: borderless, above everything, on every Space, and
/// never the key window. Taking key focus would pull it away from the app being typed into,
/// and the composition would die on the spot.
///
/// Its content draws its own shadow inside a transparent margin. The window server's shadow
/// would have to be worked out again for every change of content.
final class FloatingPanel<Content: View>: NSPanel {
    private let hosting: FirstClickHostingView<Content>

    init(rootView: Content) {
        hosting = FirstClickHostingView(rootView: rootView)
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        // No `.stationary`: it pins a panel to the space it first appeared on, so apps living
        // on other spaces (one window per space) never saw it.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = hosting
    }

    var rootView: Content {
        get { hosting.rootView }
        set { hosting.rootView = newValue }
    }

    /// The size the current content wants.
    func fittingSize() -> NSSize {
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }
}

/// A panel that is never key would otherwise spend the first click making itself key.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
