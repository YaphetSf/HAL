import AppKit
import SwiftUI

/// The semantic result of a mode switch. Deliberately knows nothing about the skins (D24),
/// so a future visual direction does not leak back into InputController.
enum SwitchAnimationMode: Equatable, Sendable {
    case chinese
    case english
    case englishAssist

    var label: String {
        switch self {
        case .chinese: "中"
        case .english: "EN"
        case .englishAssist: "EN+"
        }
    }

    var ballSymbol: String {
        self == .chinese ? "tennisball.fill" : "tennisball"
    }
}

/// The small, stable payload that crosses from panel infrastructure into a skin. `id` makes
/// repeated switches to the same mode replay the one-shot animation.
struct SwitchAnimationPresentation: Equatable, Sendable {
    let id: UInt
    let mode: SwitchAnimationMode
    let scheme: CandidateColorScheme
    /// The previous one is still on screen, so this is a change and not an entrance.
    var isReplay = false
}

/// Which skin plays on a mode switch (D26). The stamp is the default and the one that
/// carries the user's artwork; the serve is the original tennis animation.
enum SwitchAnimationStyle: Equatable, Sendable {
    case stamp
    case serve

    init(_ choice: SwitchAnimationChoice) {
        self = choice == .serve ? .serve : .stamp
    }
}

/// The single seam the panel talks to. Canvas size, lifetime and caret anchoring belong to
/// whichever skin is playing, so they stay inside its own file (D24).
struct SwitchAnimationScene: View {
    let presentation: SwitchAnimationPresentation
    let artwork: NSImage?
    let placement: SwitchAnimationPlacement
    let style: SwitchAnimationStyle

    var body: some View {
        Group {
            switch style {
            case .stamp:
                SwitchAnimationEffect(presentation: presentation, artwork: artwork)
            case .serve:
                SwitchAnimationServeEffect(presentation: presentation,
                                           horizontalDirection: placement.horizontalDirection,
                                           verticalDirection: placement.verticalDirection)
            }
        }
        // Both skins are drawn as dark glass with white lettering.
        .environment(\.colorScheme, .dark)
    }

    static func canvasSize(for style: SwitchAnimationStyle) -> CGSize {
        switch style {
        case .stamp: SwitchAnimationEffect.canvasSize
        case .serve: SwitchAnimationServeEffect.canvasSize
        }
    }

    static func visibilityDuration(for style: SwitchAnimationStyle) -> TimeInterval {
        switch style {
        case .stamp: SwitchAnimationEffect.visibilityDuration
        case .serve: SwitchAnimationServeEffect.visibilityDuration
        }
    }

    static func placement(for caret: CGRect, in visibleFrame: CGRect,
                          style: SwitchAnimationStyle) -> SwitchAnimationPlacement {
        switch style {
        case .stamp:
            SwitchAnimationPlacement(origin: SwitchAnimationEffect.origin(for: caret, in: visibleFrame),
                                     horizontalDirection: .right, verticalDirection: .below)
        case .serve:
            SwitchAnimationServeEffect.placement(for: caret, in: visibleFrame)
        }
    }
}
