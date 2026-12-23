import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        KeyMappingWriter.start()
        ModeStatusItem.shared.install()
        AIEditPanel.shared.install()
        ActiveInputSource.start()
        PeripheralBatteryMonitor.shared.start()
    }

    /// librime writes the user dictionary on the way out, so finalize rather than just exit.
    func applicationWillTerminate(_ notification: Notification) {
        KeyMappingWriter.clear()
        RimeRuntime.stop()
    }
}
