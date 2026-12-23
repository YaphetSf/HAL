import AppKit
import Carbon
import InputMethodKit
import OSLog

private let log = Logger(subsystem: "com.hal.inputmethod", category: "imk")

private func fail(_ message: String) -> Never {
    log.fault("\(message, privacy: .public)")
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(EXIT_FAILURE)
}

// The IMKServer's name must match InputMethodConnectionName in Info.plist exactly (D15).
guard let connectionName = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String,
      let bundleID = Bundle.main.bundleIdentifier,
      let resources = Bundle.main.resourceURL
else { fail("Info.plist is missing InputMethodConnectionName or a bundle identifier") }

// For whatever installs, updates or removes HAL:
//   --register        makes a fresh install appear in System Settings without logging out
//   --disable         takes HAL off the list of input sources; only HAL itself may do that
//   --quit [id ...]   ends the running input method, or the apps with these bundle IDs, and
//                     returns once they are gone
switch CommandLine.arguments.dropFirst().first {
case "--register":
    let status = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
    guard status == noErr else { fail("TISRegisterInputSource failed: \(status)") }
    exit(EXIT_SUCCESS)
case "--disable":
    let status = ActiveInputSource.disable()
    guard status == noErr else { fail("TISDisableInputSource failed: \(status)") }
    exit(EXIT_SUCCESS)
case "--quit":
    let named = CommandLine.arguments.dropFirst(2)
    for id in named.isEmpty ? [bundleID] : Array(named) {
        for pid in Instance.quit(bundleID: id) { print("stopped \(id) (PID \(pid))") }
    }
    exit(EXIT_SUCCESS)
default:
    break
}

// Before anything opens librime's database, and before clients can connect. Giving up is not
// a failure: macOS counts those as crashes, and bans an input method after eleven of them.
guard Instance.claim() else {
    log.error("another HAL_input would not quit")
    exit(EXIT_SUCCESS)
}

// The IMKServer must exist before the run loop starts and stay alive for the whole process.
let server = IMKServer(name: connectionName, bundleIdentifier: bundleID)
guard server != nil else { fail("IMKServer could not be created: \(connectionName)") }

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate

// SIGTERM ends HAL when it is updated or removed. Left alone it would skip the clean-up and
// count as a crash.
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler { MainActor.assumeIsolated { NSApplication.shared.terminate(nil) } }
termination.resume()

AddedWords.adoptWeights()
// Deploys synchronously on first run (D7), so the first keystroke never races it.
RimeRuntime.start(sharedDataDir: resources.appendingPathComponent("RimeData"),
                  userDataDir: URL.rimeUserDirectory)

log.info("HAL started connection=\(connectionName, privacy: .public) bundle=\(bundleID, privacy: .public)")

NSApplication.shared.run()
