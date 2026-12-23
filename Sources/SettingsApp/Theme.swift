import SwiftUI

// The control center's room (D21): a dark canvas lit by slowly drifting light in the colors of
// the user's scheme, and two glass panes, one for the sidebar and one for the page. What lies
// on the panes is in Controls.swift.

/// The canvas. The light stands still while the window is in the background.
struct AmbientBackground: View {
    let scheme: CandidateColorScheme

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    /// The drift's clock leaves out the time it stood still, so it goes on from where it was.
    @State private var stoppedAt: Date? = .now
    @State private var missed: TimeInterval = 0

    var body: some View {
        let isStill = reduceMotion || !appearsActive
        TimelineView(.animation(minimumInterval: 1 / 30, paused: isStill)) { timeline in
            let time = (stoppedAt ?? timeline.date).timeIntervalSinceReferenceDate - missed
            ZStack {
                LinearGradient(colors: [Color(red: 0.105, green: 0.114, blue: 0.140),
                                        Color(red: 0.042, green: 0.047, blue: 0.065)],
                               startPoint: .top, endPoint: .bottom)
                Light(color: scheme.accentStart.color, size: 620, at: UnitPoint(x: 0.04, y: 0.04),
                      drift: CGSize(width: 48, height: 26), period: 54, time: time)
                Light(color: scheme.accentEnd.color, size: 520, at: UnitPoint(x: 0.86, y: 0.1),
                      drift: CGSize(width: -54, height: 34), period: 66, time: time)
                Light(color: scheme.glow.color, size: 640, at: UnitPoint(x: 0.46, y: 0.96),
                      drift: CGSize(width: 58, height: -40), period: 78, time: time)
                Light(color: Color(red: 0.82, green: 0.88, blue: 1), size: 560, at: UnitPoint(x: 0.7, y: 0.42),
                      drift: CGSize(width: -34, height: 44), period: 90, time: time)
            }
        }
        .onChange(of: isStill, initial: true) { _, isStill in
            if isStill {
                stoppedAt = stoppedAt ?? .now
            } else if let since = stoppedAt {
                missed += Date.now.timeIntervalSince(since)
                stoppedAt = nil
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// One soft light swinging around its anchor. A gradient and not a blurred disc: the panes
/// blur what is behind them again for every frame as it is.
private struct Light: View {
    let color: Color
    let size: CGFloat
    let at: UnitPoint
    let drift: CGSize
    let period: TimeInterval
    let time: TimeInterval

    private static let falloff: [(CGFloat, Double)] = [
        (0, 0.26), (0.42, 0.25), (0.6, 0.19), (0.76, 0.09), (0.9, 0.02), (1, 0)
    ]

    var body: some View {
        let swing = sin(time / period * 2 * .pi) / 2
        GeometryReader { canvas in
            RadialGradient(stops: Self.falloff.map { .init(color: color.opacity($0.1), location: $0.0) },
                           center: .center, startRadius: 0, endRadius: size / 2 + 90)
                .frame(width: size + 180, height: size + 180)
                .position(x: canvas.size.width * at.x + drift.width * swing,
                          y: canvas.size.height * at.y + drift.height * swing)
        }
    }
}

extension View {
    /// One of the two panes, lit from the top left.
    func glassPane(corner: CGFloat = 16) -> some View {
        modifier(GlassPane(corner: corner))
    }
}

private struct GlassPane: ViewModifier {
    let corner: CGFloat

    /// A thin material takes on whatever color the desktop has behind the window; this keeps
    /// the glass on the canvas's own.
    private static let veil = Color(red: 0.075, green: 0.082, blue: 0.105).opacity(0.18)
    private static let sheen = LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.02), .clear],
                                              startPoint: .top, endPoint: .bottom)
    private static let rim = LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.18), .white.opacity(0.05)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing)

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        content
            .clipShape(shape)
            .background {
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(Self.veil))
                    .overlay(shape.fill(Self.sheen))
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
            }
            .overlay(shape.strokeBorder(Self.rim, lineWidth: 1).allowsHitTesting(false))
    }
}

/// HAL's brand mark, the bundled logo through `BrandMark`.
struct HALMark: View {
    var body: some View {
        if let mark = BrandMark.image {
            Image(nsImage: mark)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .accessibilityHidden(true)
        }
    }
}
