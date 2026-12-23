import Foundation
import Observation

/// The color scheme in use and the ones the user made (D21). The whole control center draws
/// itself with `current`, so a pick shows everywhere at once.
@MainActor @Observable
final class ColorSchemes {
    private(set) var current: CandidateColorScheme
    private(set) var custom: [CustomColorScheme]

    init() {
        let settings = SettingsStore.load()
        current = settings.candidateColorScheme
        custom = settings.customColorSchemes
    }

    /// The user's own scheme in use, or nil while it is a preset.
    var editable: CustomColorScheme? {
        current.preset == nil ? custom.first { $0.id == current.customID } : nil
    }

    func pick(_ scheme: CandidateColorScheme) {
        current = scheme
        save()
    }

    /// A new scheme starts from the colors on screen.
    func add() {
        let entry = CustomColorScheme(colors: .init(accentStart: current.accentStart, accentEnd: current.accentEnd,
                                                    glow: current.glow))
        custom.append(entry)
        pick(.custom(entry))
    }

    func remove(_ entry: CustomColorScheme, undo: UndoManager?) {
        guard let index = custom.firstIndex(where: { $0.id == entry.id }) else { return }
        let removed = custom.remove(at: index)
        pick(.mono)
        undo?.registerUndo(withTarget: self) { schemes in
            MainActor.assumeIsolated {
                schemes.custom.insert(removed, at: min(index, schemes.custom.count))
                schemes.pick(.custom(removed))
            }
        }
        undo?.setActionName("Remove Scheme")
    }

    /// Follows a drag in the palette; `save` keeps where it ended.
    func recolor(_ colors: CandidateColorScheme.CustomColors) {
        guard let index = custom.firstIndex(where: { $0.id == current.customID }) else { return }
        custom[index].colors = colors
        current.custom = colors
    }

    func save() {
        SettingsStore.saveColorSchemes(current, custom: custom)
    }
}
