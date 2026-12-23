/// A key press as Core sees it: no AppKit, no librime. `KeyEventMapper` turns it into the
/// X11 keysym and modifier mask librime's C API expects.
struct KeyEvent: Equatable {
    struct Modifiers: OptionSet, Equatable {
        let rawValue: Int
        static let shift = Modifiers(rawValue: 1 << 0)
        static let capsLock = Modifiers(rawValue: 1 << 1)
        static let control = Modifiers(rawValue: 1 << 2)
        static let option = Modifiers(rawValue: 1 << 3)
        static let command = Modifiers(rawValue: 1 << 4)
    }

    /// Virtual key code, i.e. the physical key, independent of layout.
    var keyCode: UInt16
    /// What the key would type, used for everything printable.
    var characters: String?
    var modifiers: Modifiers
}

/// What librime needs to be told about one key press.
struct RimeKey: Equatable {
    var keysym: Int32
    var mask: Int32 = 0

    /// X11 modifier mask bits, as librime reads them.
    enum Mask {
        static let shift: Int32 = 1 << 0
        static let lock: Int32 = 1 << 1
        static let control: Int32 = 1 << 2
        static let alt: Int32 = 1 << 3
        static let command: Int32 = 1 << 26  // librime's kSuperMask
    }

    /// X11 keysyms. A printable ASCII key's keysym is the character's own code point.
    enum Keysym {
        /// X11's NoSymbol: a key neither HAL nor librime has any use for.
        static let none: Int32 = 0
        static let space: Int32 = 0x20
        static let backSpace: Int32 = 0xFF08
        static let tab: Int32 = 0xFF09
        static let ret: Int32 = 0xFF0D
        static let escape: Int32 = 0xFF1B
        static let home: Int32 = 0xFF50
        static let left: Int32 = 0xFF51
        /// librime moves its candidate highlight on Up and Down. HAL's row is horizontal, so
        /// the physical Left and Right keys send these two.
        static let previousCandidate: Int32 = 0xFF52
        static let right: Int32 = 0xFF53
        static let nextCandidate: Int32 = 0xFF54
        static let pageUp: Int32 = 0xFF55
        static let pageDown: Int32 = 0xFF56
        static let end: Int32 = 0xFF57
        static let delete: Int32 = 0xFFFF
        /// Added to the code point of a character beyond ASCII.
        static let unicode: Int32 = 0x0100_0000
    }

    static let unused = RimeKey(keysym: Keysym.none)

    /// The three Command keys HAL keeps while composing (D10).
    static let remove = RimeKey(keysym: Keysym.backSpace, mask: Mask.command | Mask.shift)
    static let pin = RimeKey(keysym: Keysym.ret, mask: Mask.command | Mask.shift)
    static let undo = RimeKey(keysym: 0x7A, mask: Mask.command)

    var isCommand: Bool { mask & Mask.command != 0 }

    /// Whether the key types something librime has no name for: £, °, µ.
    var typesBeyondASCII: Bool { keysym > Keysym.unicode }

    /// The character a printable key types; Shift is already in it.
    var character: Character? {
        guard mask & ~(Mask.shift | Mask.lock) == 0, (0x20...0x7E).contains(keysym) else { return nil }
        return Character(UnicodeScalar(UInt8(keysym)))
    }
}
