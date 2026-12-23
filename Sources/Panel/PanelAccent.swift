import SwiftUI

/// The accent colors as both apps draw them.
extension RGB {
    var color: Color { Color(red: red, green: green, blue: blue) }

    /// Mixes toward white.
    func lightened(_ amount: Double) -> Color {
        Color(red: red + (1 - red) * amount,
              green: green + (1 - green) * amount,
              blue: blue + (1 - blue) * amount)
    }

    fileprivate var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

extension CandidateColorScheme {
    /// What the current choice sits on, wherever there is one: a candidate, a mode, a page.
    var accent: LinearGradient {
        LinearGradient(colors: [accentStart.color, accentEnd.color],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Text on `accent`: white, unless the accent is too light for it.
    var onAccent: Color {
        (accentStart.luminance + accentEnd.luminance) / 2 > 0.36 ? .black.opacity(0.85) : .white
    }

    /// The accent as polished metal, for edges and ornaments: a two-stop ramp reads as grey
    /// once Mono is picked, and the bright band a third of the way across turns the same
    /// colors into brushed silver.
    var accentGradient: LinearGradient {
        LinearGradient(stops: [
            .init(color: accentStart.color, location: 0.0),
            .init(color: accentEnd.lightened(0.62), location: 0.34),
            .init(color: accentStart.lightened(0.08), location: 0.63),
            .init(color: accentEnd.color, location: 1.0)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
