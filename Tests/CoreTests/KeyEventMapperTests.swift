import XCTest

private func press(_ keyCode: UInt16, _ characters: String? = nil,
                   _ modifiers: KeyEvent.Modifiers = []) -> KeyEvent {
    KeyEvent(keyCode: keyCode, characters: characters, modifiers: modifiers)
}

final class KeyEventMapperTests: XCTestCase {
    func testPrintableKeysAreTheirOwnKeysym() {
        XCTAssertEqual(KeyEventMapper.map(press(0x00, "a"))?.keysym, 0x61)
        XCTAssertEqual(KeyEventMapper.map(press(0x1D, "0"))?.keysym, 0x30)
        XCTAssertEqual(KeyEventMapper.map(press(0x31, " "))?.keysym, 0x20)
        for punctuation in [",", ".", ";", "'", "-", "="] {
            let scalar = Int32(punctuation.unicodeScalars.first!.value)
            XCTAssertEqual(KeyEventMapper.map(press(0x2B, punctuation))?.keysym, scalar,
                           "\(punctuation) should map to its own code point")
        }
    }

    func testEditingAndNavigationKeys() {
        let expected: [(UInt16, Int32)] = [
            (0x24, 0xFF0D),  // Return
            (0x33, 0xFF08),  // Backspace
            (0x35, 0xFF1B),  // Escape
            (0x7B, 0xFF52),  // Left: previous candidate (X11 "Up")
            (0x7C, 0xFF54),  // Right: next candidate (X11 "Down")
            (0x7D, 0xFF56),  // Down: page
            (0x7E, 0xFF55),  // Up: page
            (0x74, 0xFF55),  // Page Up
            (0x79, 0xFF56),  // Page Down
            (0x30, 0xFF09),  // Tab: next syllable
            (0x73, 0xFF50),  // Home
            (0x77, 0xFF57),  // End
            (0x75, 0xFFFF),  // Forward delete
            (0x4C, 0xFF0D),  // Enter on the keypad
        ]
        for (keyCode, keysym) in expected {
            XCTAssertEqual(KeyEventMapper.map(press(keyCode))?.keysym, keysym,
                           "key code \(keyCode) should map to \(String(keysym, radix: 16))")
        }
    }

    func testCommandCombinationsAreNeverOurs() {
        // D10: the exceptions are the three below, and InputSession hands them back unless
        // it is composing.
        XCTAssertNil(KeyEventMapper.map(press(0x08, "c", [.command])))
        XCTAssertNil(KeyEventMapper.map(press(0x24, nil, [.command])))
        XCTAssertNil(KeyEventMapper.map(press(0x7B, nil, [.command, .shift])))
        XCTAssertNil(KeyEventMapper.map(press(0x33, nil, [.command])))
        XCTAssertNil(KeyEventMapper.map(press(0x33, nil, [.command, .shift, .option])))
        XCTAssertNil(KeyEventMapper.map(press(0x06, "z", [.command, .shift])))
    }

    func testWordKeys() {
        XCTAssertEqual(KeyEventMapper.map(press(0x33, nil, [.command, .shift])), .remove)
        XCTAssertEqual(KeyEventMapper.map(press(0x24, nil, [.command, .shift])), .pin)
        XCTAssertEqual(KeyEventMapper.map(press(0x06, "z", [.command])), .undo)
    }

    func testFunctionKeysAreTheHostApps() {
        XCTAssertNil(KeyEventMapper.map(press(0x60, "\u{F708}")), "F5")
    }

    /// librime would act on ⌃` and ⌃⇧3, which belong to whatever app is in front.
    func testControlChordsNeverReachLibrime() {
        XCTAssertEqual(KeyEventMapper.map(press(0x00, "\u{01}", [.control])), .unused)
        XCTAssertEqual(KeyEventMapper.map(press(0x32, "`", [.control])), .unused)
        XCTAssertEqual(KeyEventMapper.map(press(0x7B, nil, [.control])), .unused)
    }

    func testOptionMovesAndDeletesBySyllable() {
        XCTAssertEqual(KeyEventMapper.map(press(0x7B, nil, [.option])), RimeKey(keysym: 0xFF51, mask: 1 << 3))
        XCTAssertEqual(KeyEventMapper.map(press(0x7C, nil, [.option])), RimeKey(keysym: 0xFF53, mask: 1 << 3))
        XCTAssertEqual(KeyEventMapper.map(press(0x33, nil, [.option])), RimeKey(keysym: 0xFF08, mask: 1 << 2))
    }

    /// ⌥3 is how a British keyboard types #.
    func testWhatOptionTypesIsOrdinaryText() {
        XCTAssertEqual(KeyEventMapper.map(press(0x14, "#", [.option])), RimeKey(keysym: 0x23))
    }

    func testCharactersBeyondASCII() {
        XCTAssertEqual(KeyEventMapper.map(press(0x14, "£", [.shift]))?.typesBeyondASCII, true)
        XCTAssertEqual(KeyEventMapper.map(press(0x2E, "µ", [.option]))?.typesBeyondASCII, true)
        XCTAssertEqual(KeyEventMapper.map(press(0x00, "a"))?.typesBeyondASCII, false)
        XCTAssertEqual(KeyEventMapper.map(press(0x24))?.typesBeyondASCII, false)
        XCTAssertEqual(KeyEventMapper.map(press(0x0E, "", [.option])), .unused, "a dead key types nothing yet")
    }

    func testModifierMask() {
        XCTAssertEqual(KeyEventMapper.map(press(0x00, "A", [.shift]))?.mask, 1 << 0)
        XCTAssertEqual(KeyEventMapper.map(press(0x00, "A", [.capsLock]))?.mask, 1 << 1)
        XCTAssertEqual(KeyEventMapper.map(press(0x7B, nil, [.capsLock]))?.mask, 0, "arrows work either way")
    }

    func testModifierKeysThemselvesMeanNothing() {
        // HAL only asks IMK for keyDown, so a bare modifier press never arrives. Caps Lock in
        // particular reaches it as F18 (D11).
        XCTAssertEqual(KeyEventMapper.map(press(0x39)), .unused)
        XCTAssertEqual(KeyEventMapper.map(press(0x38)), .unused)
    }
}
