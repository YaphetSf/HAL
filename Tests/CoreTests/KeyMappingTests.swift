import XCTest

/// The system key mapping table HAL_input writes (D30).
final class KeyMappingTests: XCTestCase {
    func testNoFunctionKeysLeavesOnlyCapsLock() {
        XCTAssertEqual(KeyMapping.entries(functionKeys: []), [KeyMapping.capsLock])
    }

    func testCapsLockMapsToF18() {
        XCTAssertEqual(KeyMapping.capsLock.source, 0x7_0000_0039)
        XCTAssertEqual(KeyMapping.capsLock.destination, 0x7_0000_006D)
    }

    /// The mapping verified by hand on 2026-12-06: Dictation's consumer usage to keyboard F5.
    func testDictationKeyBecomesF5() {
        XCTAssertEqual(KeyMapping.entries(functionKeys: [.f5]), [
            KeyMapping.capsLock,
            KeyMapping.Entry(source: 0xC_0000_00CF, destination: 0x7_0000_003E)
        ])
    }

    func testCapsLockLeadsAndKeysFollowKeyboardOrder() {
        let entries = KeyMapping.entries(functionKeys: [.f12, .f1, .f5])

        XCTAssertEqual(entries.map(\.source), [
            KeyMapping.capsLock.source,
            TopRowKey.f1.systemUsage,
            TopRowKey.f5.systemUsage,
            TopRowKey.f12.systemUsage
        ])
    }

    func testFunctionUsagesRunF1ThroughF12() {
        XCTAssertEqual(TopRowKey.allCases.map(\.functionUsage),
                       Array(UInt64(0x7_0000_003A)...0x7_0000_0045))
    }

    func testEveryKeyHasItsOwnSystemUsage() {
        XCTAssertEqual(Set(TopRowKey.allCases.map(\.systemUsage)).count, TopRowKey.allCases.count)
    }

    func testHidutilPropertyIsTheJSONHidutilTakes() {
        let property = KeyMapping.hidutilProperty(KeyMapping.entries(functionKeys: [.f5]))

        XCTAssertEqual(property, """
            {"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":30064771129,\
            "HIDKeyboardModifierMappingDst":30064771181},\
            {"HIDKeyboardModifierMappingSrc":51539607759,\
            "HIDKeyboardModifierMappingDst":30064771134}]}
            """)
    }

    func testClearedPropertyEmptiesTheTable() {
        XCTAssertEqual(KeyMapping.clearedProperty, #"{"UserKeyMapping":[]}"#)
    }
}
