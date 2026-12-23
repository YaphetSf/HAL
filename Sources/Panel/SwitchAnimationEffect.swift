import AppKit
import SwiftUI

/// The stamp (D26): the chosen artwork on a glass plate, with the mode badge pinned to its
/// top-right corner. Appearance, animation, duration, canvas and caret anchoring all live in
/// this one file.
struct SwitchAnimationEffect: View {
    /// Room for the plate, the badge hanging off its corner, and the glow around both.
    static let canvasSize = CGSize(width: 160, height: 136)
    /// A little longer than the keyframes below.
    static let visibilityDuration: TimeInterval = 1

    let presentation: SwitchAnimationPresentation
    /// nil when the user's own artwork stopped loading; a plain ball stands in for it.
    let artwork: NSImage?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        StampEffect(presentation: presentation, artwork: artwork, reduceMotion: reduceMotion)
            .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
            .accessibilityHidden(true)
    }

    /// Centers the stamp on the caret and drops it just below the input line, mirroring
    /// above when the bottom edge is in the way. Clamped so it never leaves the screen.
    static func origin(for caret: CGRect, in visibleFrame: CGRect) -> CGPoint {
        let below = caret.minY - canvasSize.height
        let y = below >= visibleFrame.minY ? below : caret.maxY
        let proposed = CGPoint(x: caret.minX - canvasSize.width / 2, y: y)
        return CGPoint(
            x: min(max(proposed.x, visibleFrame.minX),
                   max(visibleFrame.minX, visibleFrame.maxX - canvasSize.width)),
            y: min(max(proposed.y, visibleFrame.minY),
                   max(visibleFrame.minY, visibleFrame.maxY - canvasSize.height))
        )
    }
}

private enum Metrics {
    static let plate: CGFloat = 84
    static let artwork: CGFloat = 58
    static let ball: CGFloat = 34
    static let corner: CGFloat = 22
    static let badgeOffset = CGSize(width: 11, height: -9)
}

// MARK: - Stamp

private struct StampEffect: View {
    let presentation: SwitchAnimationPresentation
    let artwork: NSImage?
    let reduceMotion: Bool

    @State private var trigger: UInt = 0

    var body: some View {
        Color.clear
            .frame(width: SwitchAnimationEffect.canvasSize.width,
                   height: SwitchAnimationEffect.canvasSize.height)
            .keyframeAnimator(initialValue: StampMotion.start, trigger: trigger) { content, motion in
                content.overlay {
                    StampFrame(presentation: presentation,
                               artwork: artwork,
                               motion: reduceMotion ? motion.withoutMotion : motion)
                }
            } keyframes: { _ in
                // Every track opens on a fixed pose: by itself the animator goes on from
                // wherever the last run ended. The badge is the only part that tells the
                // modes apart, so it is there from the first frame, and a second press only
                // makes it jump.
                let from = presentation.isReplay ? StampMotion.settled : StampMotion.start
                KeyframeTrack(\.plateScale) {
                    MoveKeyframe(from.plateScale)
                    SpringKeyframe(1.06, duration: 0.18)
                    SpringKeyframe(1, duration: 0.14)
                    LinearKeyframe(1, duration: 0.40)
                    CubicKeyframe(0.96, duration: 0.20)
                }
                KeyframeTrack(\.plateOpacity) {
                    MoveKeyframe(from.plateOpacity)
                    LinearKeyframe(1, duration: 0.10)
                    LinearKeyframe(1, duration: 0.60)
                    CubicKeyframe(0, duration: 0.22)
                }
                KeyframeTrack(\.plateRotation) {
                    MoveKeyframe(from.plateRotation)
                    SpringKeyframe(1.5, duration: 0.20)
                    SpringKeyframe(0, duration: 0.16)
                    LinearKeyframe(0, duration: 0.56)
                }
                KeyframeTrack(\.badgeScale) {
                    MoveKeyframe(0.8)
                    SpringKeyframe(1.12, duration: 0.14)
                    SpringKeyframe(1, duration: 0.12)
                    LinearKeyframe(1, duration: 0.44)
                    CubicKeyframe(0.96, duration: 0.22)
                }
                KeyframeTrack(\.badgeOpacity) {
                    MoveKeyframe(1)
                    LinearKeyframe(1, duration: 0.70)
                    CubicKeyframe(0, duration: 0.22)
                }
                KeyframeTrack(\.glowScale) {
                    MoveKeyframe(from.glowScale)
                    CubicKeyframe(1.2, duration: 0.34)
                    LinearKeyframe(1.2, duration: 0.58)
                }
                KeyframeTrack(\.glowOpacity) {
                    MoveKeyframe(from.glowOpacity)
                    LinearKeyframe(0.85, duration: 0.06)
                    CubicKeyframe(0.34, duration: 0.24)
                    LinearKeyframe(0.34, duration: 0.40)
                    CubicKeyframe(0, duration: 0.22)
                }
            }
            .onChange(of: presentation.id, initial: true) { _, id in
                trigger = id
            }
    }
}

private struct StampMotion {
    var plateScale: CGFloat
    var plateOpacity: CGFloat
    var plateRotation: CGFloat
    var badgeScale: CGFloat
    var badgeOpacity: CGFloat
    var glowScale: CGFloat
    var glowOpacity: CGFloat

    static let start = StampMotion(plateScale: 0.62, plateOpacity: 0, plateRotation: -7,
                                   badgeScale: 0.8, badgeOpacity: 0,
                                   glowScale: 0.72, glowOpacity: 0)
    static let settled = StampMotion(plateScale: 1, plateOpacity: 1, plateRotation: 0,
                                     badgeScale: 1, badgeOpacity: 1,
                                     glowScale: 1.2, glowOpacity: 0.34)

    /// Reduce Motion keeps the fade and drops everything that moves (D24).
    var withoutMotion: StampMotion {
        StampMotion(plateScale: 1, plateOpacity: plateOpacity, plateRotation: 0,
                    badgeScale: 1, badgeOpacity: badgeOpacity,
                    glowScale: 1, glowOpacity: glowOpacity * 0.6)
    }
}

private struct StampFrame: View {
    let presentation: SwitchAnimationPresentation
    let artwork: NSImage?
    let motion: StampMotion

    private var accentStart: Color { presentation.scheme.accentStart.color }
    private var accentEnd: Color { presentation.scheme.accentEnd.color }
    private var glow: Color { presentation.scheme.glow.color }
    private var accent: LinearGradient {
        LinearGradient(colors: [accentStart, accentEnd],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        ZStack {
            // Scaled up to 1.2 it still fades out inside the canvas.
            RadialGradient(colors: [glow.opacity(0.85), glow.opacity(0)],
                           center: .center, startRadius: 2, endRadius: 56)
                .frame(width: 112, height: 112)
                .scaleEffect(motion.glowScale)
                .opacity(motion.glowOpacity)
            plate
                .scaleEffect(motion.plateScale)
                .rotationEffect(.degrees(Double(motion.plateRotation)))
                .opacity(motion.plateOpacity)
                .overlay(alignment: .topTrailing) {
                    ModeBadge(mode: presentation.mode, accent: accent, glow: glow)
                        .scaleEffect(motion.badgeScale)
                        .opacity(motion.badgeOpacity)
                        .offset(x: Metrics.badgeOffset.width, y: Metrics.badgeOffset.height)
                }
        }
        .frame(width: SwitchAnimationEffect.canvasSize.width,
               height: SwitchAnimationEffect.canvasSize.height)
    }

    /// The artwork always lands on the same glass plate: a transparent PNG over a busy
    /// window is unreadable without one, and it keeps HAL's own surfaces recognizable.
    private var plate: some View {
        ArtworkMark(mode: presentation.mode,
                    artwork: artwork,
                    accent: accent,
                    glow: glow,
                    size: artwork == nil ? Metrics.ball : Metrics.artwork)
            .frame(width: Metrics.plate, height: Metrics.plate)
            .background {
                RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                            .fill(.black.opacity(0.3))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                            .strokeBorder(accent.opacity(0.7), lineWidth: 1)
                    }
            }
            .compositingGroup()
            .shadow(color: glow.opacity(0.6), radius: 10)
    }
}

// MARK: - Skin pieces

private struct ArtworkMark: View {
    let mode: SwitchAnimationMode
    let artwork: NSImage?
    let accent: LinearGradient
    let glow: Color
    let size: CGFloat

    var body: some View {
        Group {
            if let artwork {
                // The user's own colors, untouched — the accent still owns everything
                // around it (D26).
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: mode.ballSymbol)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(accent)
                    .shadow(color: glow.opacity(0.9), radius: 5)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct ModeBadge: View {
    let mode: SwitchAnimationMode
    let accent: LinearGradient
    let glow: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Text(mode.label)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .frame(height: 23)
            .background {
                shape
                    .fill(.ultraThinMaterial)
                    .overlay { shape.fill(.black.opacity(0.34)) }
                    .overlay { shape.strokeBorder(accent.opacity(0.85), lineWidth: 1) }
            }
            .compositingGroup()
            .shadow(color: glow.opacity(0.75), radius: 8)
    }
}
