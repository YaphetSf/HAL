/// Translates key presses into librime's X11 vocabulary (D9).
///
/// nil is a key that is the host app's whatever HAL is doing: Command chords and F-keys.
/// Everything else HAL has no use for becomes `RimeKey.unused`, because while composing even
/// that must not reach the host app behind the marked text.
enum KeyEventMapper {
    private typealias Keysym = RimeKey.Keysym
    private typealias Mask = RimeKey.Mask

    /// macOS virtual key codes. Named here rather than imported so Core stays free of Carbon.
    private enum VirtualKey {
        static let ret: UInt16 = 0x24
        static let tab: UInt16 = 0x30
        static let delete: UInt16 = 0x33
        static let escape: UInt16 = 0x35
        static let keypadEnter: UInt16 = 0x4C
        static let home: UInt16 = 0x73
        static let pageUp: UInt16 = 0x74
        static let forwardDelete: UInt16 = 0x75
        static let end: UInt16 = 0x77
        static let pageDown: UInt16 = 0x79
        static let left: UInt16 = 0x7B
        static let right: UInt16 = 0x7C
        static let down: UInt16 = 0x7D
        static let up: UInt16 = 0x7E
    }

    /// AppKit types F1–F35 as private-use characters.
    private static let functionKeys: ClosedRange<UInt32> = 0xF704...0xF726

    static func map(_ event: KeyEvent) -> RimeKey? {
        // D10: InputSession hands these three back too, unless it is composing.
        if event.modifiers.contains(.command) {
            switch (event.keyCode, event.modifiers) {
            case (VirtualKey.delete, [.command, .shift]): return .remove
            case (VirtualKey.ret, [.command, .shift]): return .pin
            default: return event.modifiers == .command && event.characters == "z" ? .undo : nil
            }
        }
        let scalar = event.characters?.unicodeScalars.first?.value ?? 0
        guard !functionKeys.contains(scalar) else { return nil }
        // librime would answer Control chords the host app is waiting for: ⌃` opens its
        // schema menu, ⌃⇧3 and ⌃⇧4 flip punctuation and traditional characters.
        guard !event.modifiers.contains(.control) else { return .unused }

        if event.modifiers.contains(.option) {
            switch event.keyCode {
            // Syllable by syllable, the way rime-ice binds these.
            case VirtualKey.left: return RimeKey(keysym: Keysym.left, mask: Mask.alt)
            case VirtualKey.right: return RimeKey(keysym: Keysym.right, mask: Mask.alt)
            case VirtualKey.delete: return RimeKey(keysym: Keysym.backSpace, mask: Mask.control)
            // On many layouts Option is how ASCII is typed: ⌥3 is # on a British keyboard.
            default: return text(scalar)
            }
        }

        let shift = event.modifiers.contains(.shift) ? Mask.shift : 0
        if let keysym = keysym(for: event.keyCode) { return RimeKey(keysym: keysym, mask: shift) }
        return text(scalar, mask: shift | (event.modifiers.contains(.capsLock) ? Mask.lock : 0))
    }

    private static func text(_ scalar: UInt32, mask: Int32 = 0) -> RimeKey {
        switch scalar {
        case 0x20...0x7E: RimeKey(keysym: Int32(scalar), mask: mask)
        case 0xA1..<0xE000, 0xF900...0x10FFFF: RimeKey(keysym: Keysym.unicode + Int32(scalar))
        default: .unused
        }
    }

    private static func keysym(for keyCode: UInt16) -> Int32? {
        switch keyCode {
        case VirtualKey.ret, VirtualKey.keypadEnter: Keysym.ret
        case VirtualKey.delete: Keysym.backSpace
        case VirtualKey.forwardDelete: Keysym.delete
        case VirtualKey.escape: Keysym.escape
        case VirtualKey.tab: Keysym.tab
        case VirtualKey.home: Keysym.home
        case VirtualKey.end: Keysym.end
        // Left/Right move the highlight along the horizontal row, Up/Down turn its pages.
        case VirtualKey.left: Keysym.previousCandidate
        case VirtualKey.right: Keysym.nextCandidate
        case VirtualKey.up, VirtualKey.pageUp: Keysym.pageUp
        case VirtualKey.down, VirtualKey.pageDown: Keysym.pageDown
        default: nil
        }
    }
}
