import AppKit
import OSLog

private let keyLog = Logger(subsystem: "com.hal.inputmethod", category: "input-source")

/// The only writer of the system key mapping (D30): Caps Lock → F18 for the mode switch
/// (D11) plus the top-row keys the user turned into plain F-keys. This file compiles into
/// the input method alone, which is what keeps HAL_input the table's single owner.
///
/// F18 rather than watching Caps Lock itself: macOS only commits a Caps Lock press held
/// past a threshold. A shorter press flips the HID lock bit while the key is down, drops it
/// again on release, and never emits an event at all, which silently swallowed 8 of 50
/// presses back when HAL watched for the key itself.
enum KeyMappingWriter {
    /// Writes the table now and rewrites it whenever the control center saves a change.
    static func start() {
        apply()
        _ = DistributedNotificationCenter.default().addObserver(
            forName: KeyMapping.changedNotification,
            object: nil,
            queue: .main
        ) { _ in
            apply()
        }
    }

    /// Hands every key back on the way out. A hard kill skips this, which is why apply()
    /// writes the whole table rather than assuming it is still clean; the mapping also
    /// lives only for the login session, so a reboot hands the keys back regardless.
    static func clear() {
        write(KeyMapping.clearedProperty, describing: "cleared")
    }

    private static func apply() {
        let functionKeys = SettingsStore.load().functionKeys
        let entries = KeyMapping.entries(functionKeys: functionKeys)
        let names = functionKeys.sorted().map(\.name).joined(separator: " ")
        write(KeyMapping.hidutilProperty(entries),
              describing: functionKeys.isEmpty ? "Caps Lock" : "Caps Lock, \(names)")
    }

    private static func write(_ property: String, describing description: String) {
        let hidutil = Process()
        hidutil.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        hidutil.arguments = ["property", "--set", property]
        hidutil.standardOutput = FileHandle.nullDevice
        hidutil.standardError = FileHandle.nullDevice

        do {
            try hidutil.run()
            hidutil.waitUntilExit()
        } catch {
            keyLog.error("could not run hidutil: \(error.localizedDescription, privacy: .public)")
            return
        }

        guard hidutil.terminationStatus == 0 else {
            keyLog.error("hidutil refused the key mapping (status \(hidutil.terminationStatus))")
            return
        }
        keyLog.info("key mapping: \(description, privacy: .public)")
    }
}
