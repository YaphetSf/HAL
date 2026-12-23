import AppKit
import SwiftUI

/// The drop-down under HAL's menu bar item, drawn by HAL instead of an NSMenu (D31).
///
/// It never has key focus, which would pull it away from the app being typed into. It closes
/// on what closes a menu: a click anywhere else or on the item again, a key, another app or
/// Space coming forward.
@MainActor
final class ModeStatusPanel {
    static let shared = ModeStatusPanel()
    /// Apart from `shared`, so that typing does not build the panel in order to ask.
    private static var isOpen = false

    /// Gap between the menu bar and the card.
    private static let gap: CGFloat = 4

    /// Empty while closed: a hidden card would go on animating every change of mode, and off
    /// screen that takes half a second of CPU each time.
    private let panel = FloatingPanel<ModeStatusPanelView?>(rootView: nil)
    private weak var button: NSStatusBarButton?
    private var outsideClickMonitor: Any?

    private init() {
        let close: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { _ = ModeStatusPanel.closeIfOpen() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: close)
        workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: close)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main, using: close)
    }

    /// True if there was a card to close.
    static func closeIfOpen() -> Bool {
        guard isOpen else { return false }
        shared.close()
        return true
    }

    func toggle(below button: NSStatusBarButton) {
        Self.isOpen ? close() : open(below: button)
    }

    private func close() {
        Self.isOpen = false
        panel.orderOut(nil)
        panel.rootView = nil
        button?.highlight(false)
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }

    private func open(below button: NSStatusBarButton) {
        self.button = button
        Self.isOpen = true
        PeripheralBatteryMonitor.shared.refresh()
        panel.rootView = ModeStatusPanelView(
            // Read on every open: the control center writes Settings.json directly.
            scheme: SettingsStore.load().candidateColorScheme,
            openControlCenter: { [weak self] in
                self?.close()
                Self.openControlCenter()
            },
            resized: { [weak self] in self?.place(size: $0) })
        place(size: panel.fittingSize())
        panel.orderFrontRegardless()
        button.highlight(true)
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in
            MainActor.assumeIsolated { ModeStatusPanel.shared.closeUnlessOnItem() }
        }
    }

    /// The item's stretch of the menu bar, top to bottom. The button is shorter than the bar,
    /// but clicks above and below it are the item's too.
    private var itemColumn: (rect: NSRect, screen: NSScreen)? {
        guard let button, let window = button.window, let screen = window.screen ?? NSScreen.main else { return nil }
        let item = window.convertToScreen(button.convert(button.bounds, to: nil))
        let bottom = min(item.minY, screen.visibleFrame.maxY)
        return (NSRect(x: item.minX, y: bottom, width: item.width, height: screen.frame.maxY - bottom), screen)
    }

    /// A click on the menu bar item reaches the global monitor as well as the item's action.
    /// It belongs to `toggle`; closing here too made the action reopen the card at once.
    private func closeUnlessOnItem() {
        if let column = itemColumn?.rect, NSMouseInRect(NSEvent.mouseLocation, column, false) { return }
        close()
    }

    /// Hangs the card from the menu bar under the item, kept on the item's screen. The view
    /// pads the card for its shadow, so the window starts that far outside the card's edge.
    private func place(size: CGSize) {
        guard let (item, screen) = itemColumn else { return }
        let inset = ModeStatusPanelView.shadowPadding
        let visible = screen.visibleFrame
        let x = min(max(item.minX - inset, visible.minX - inset + 6), visible.maxX + inset - 6 - size.width)
        let top = item.minY - Self.gap + inset
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height),
                       display: true)
    }

    /// The control center (D21) is a separate app; looked up by bundle id rather than a
    /// hardcoded path, since where the user keeps it isn't HAL's business.
    private static func openControlCenter() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.hal.inputmethod.HALSettings")
        else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
