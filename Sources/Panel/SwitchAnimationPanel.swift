import AppKit
import SwiftUI

/// Window mechanics of the caret switch animation: transparent to the mouse, shared by every
/// IMK controller, and able to follow the active client across Spaces.
///
/// Everything visual, down to canvas size, caret anchoring and lifetime, belongs to the skin
/// behind `SwitchAnimationScene`.
@MainActor
final class SwitchAnimationPanel: NSObject {
    static let shared = SwitchAnimationPanel()

    private let panel: FloatingPanel<SwitchAnimationScene>
    private var generation: UInt = 0
    /// Fading out early because the user has started typing.
    private var isDismissing = false

    private override init() {
        panel = FloatingPanel(rootView: SwitchAnimationScene(
            presentation: SwitchAnimationPresentation(id: 0, mode: .chinese, scheme: .aurora),
            artwork: nil,
            placement: SwitchAnimationScene.placement(for: .zero, in: .zero, style: .stamp),
            style: .stamp))
        panel.ignoresMouseEvents = true
        super.init()
    }

    /// Reads the artwork and builds the window, so the first switch does not have to.
    func warmUp() {
        _ = SwitchAnimationArtwork.image(for: SettingsStore.load().switchAnimation)
        _ = panel.fittingSize()
    }

    /// Without a caret to play at there is no animation; the menu bar shows the mode anyway.
    func show(_ mode: SwitchAnimationMode, caret: NSRect) {
        guard let screen = PanelAnchoring.screen(for: caret) else { return hide() }
        let settings = SettingsStore.load()
        let style = SwitchAnimationStyle(settings.switchAnimation)
        let placement = SwitchAnimationScene.placement(for: caret, in: screen.visibleFrame, style: style)

        generation &+= 1
        panel.rootView = SwitchAnimationScene(
            presentation: SwitchAnimationPresentation(id: generation, mode: mode,
                                                      scheme: settings.candidateColorScheme,
                                                      isReplay: panel.isVisible && !isDismissing),
            artwork: SwitchAnimationArtwork.image(for: settings.switchAnimation),
            placement: placement, style: style)
        isDismissing = false
        panel.alphaValue = 1
        panel.setFrame(NSRect(origin: placement.origin, size: SwitchAnimationScene.canvasSize(for: style)),
                       display: true)
        panel.orderFrontRegardless()

        cancelHide()
        perform(#selector(hide), with: nil, afterDelay: SwitchAnimationScene.visibilityDuration(for: style))
    }

    /// The next key ends it: the candidate window opens in the same place.
    func dismiss() {
        guard panel.isVisible, !isDismissing else { return }
        isDismissing = true
        let dismissed = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == dismissed else { return }
                self.hide()
            }
        }
    }

    @objc func hide() {
        cancelHide()
        isDismissing = false
        panel.orderOut(nil)
    }

    private func cancelHide() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hide), object: nil)
    }
}
