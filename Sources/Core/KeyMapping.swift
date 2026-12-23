import Foundation

/// The twelve keys of an Apple keyboard's top row (D30). Without fn each one sends a system
/// usage (brightness, Dictation, media); HAL can remap that usage to the key's own plain
/// F-key, so F5 arrives as F5 whether fn is held or not.
enum TopRowKey: Int, CaseIterable, Comparable, Identifiable {
    case f1 = 1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

    var id: Self { self }

    var name: String { "F\(rawValue)" }

    /// What the key sends without fn, in hidutil's `page << 32 | usage` form. Copied from
    /// the built-in keyboard's `FnFunctionUsageMap` (MacBook Pro Mac16,8, 2026-12-06); Apple
    /// keyboards since 2021 share this row.
    var systemUsage: UInt64 {
        switch self {
        case .f1: 0xFF_0000_0005    // Apple top case: brightness down
        case .f2: 0xFF_0000_0004    // Apple top case: brightness up
        case .f3: 0xFF01_0000_0010  // Apple vendor: Mission Control
        case .f4: 0xC_0000_0221     // consumer: AC Search (Spotlight)
        case .f5: 0xC_0000_00CF     // consumer: Voice Command (Dictation)
        case .f6: 0x1_0000_009B     // generic desktop: Do Not Disturb
        case .f7: 0xC_0000_00B4     // consumer: Rewind
        case .f8: 0xC_0000_00CD     // consumer: Play/Pause
        case .f9: 0xC_0000_00B3     // consumer: Fast Forward
        case .f10: 0xC_0000_00E2    // consumer: Mute
        case .f11: 0xC_0000_00EA    // consumer: Volume Down
        case .f12: 0xC_0000_00E9    // consumer: Volume Up
        }
    }

    /// The keyboard-page F-key: F1 is 0x3A and the rest follow in order.
    var functionUsage: UInt64 {
        0x7_0000_003A + UInt64(rawValue - 1)
    }

    static func < (lhs: TopRowKey, rhs: TopRowKey) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// The system key mapping HAL owns (D30). hidutil's `UserKeyMapping` is one global table
/// and every `--set` replaces it whole, so a second writer would wipe HAL's entries or be
/// wiped by them. HAL_input is the only process that writes it (`KeyMappingWriter`); this
/// type only computes what the table should be.
enum KeyMapping {
    struct Entry: Equatable {
        let source: UInt64
        let destination: UInt64
    }

    /// The control center posts this after saving `functionKeys`. HAL_input never sees a
    /// keystroke for a remapped key, so it cannot wait for its next Settings.json read.
    static let changedNotification = Notification.Name("com.hal.inputmethod.keyMappingChanged")

    /// Keyboard Caps Lock → keyboard F18 (D11). F18 is a key no Apple keyboard has, so it
    /// arrives as an ordinary key-down that the input controller reads like any other.
    static let capsLock = Entry(source: 0x7_0000_0039, destination: 0x7_0000_006D)

    /// Caps Lock first, then the chosen top-row keys in keyboard order.
    static func entries(functionKeys: Set<TopRowKey>) -> [Entry] {
        [capsLock] + functionKeys.sorted().map {
            Entry(source: $0.systemUsage, destination: $0.functionUsage)
        }
    }

    /// The argument `hidutil property --set` takes for `entries`.
    static func hidutilProperty(_ entries: [Entry]) -> String {
        let items = entries.map {
            "{\"HIDKeyboardModifierMappingSrc\":\($0.source),"
                + "\"HIDKeyboardModifierMappingDst\":\($0.destination)}"
        }
        return "{\"UserKeyMapping\":[\(items.joined(separator: ","))]}"
    }

    /// Hands every key back. HAL is the table's only owner, so empty is the clean state.
    static let clearedProperty = hidutilProperty([])
}
