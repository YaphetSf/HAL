import AppKit
import OSLog

private let log = Logger(subsystem: "com.hal.inputmethod", category: "app")

/// One HAL_input at a time.
///
/// librime keeps what it learned in a database that only one process may have open. A second
/// one takes it for damaged and "repairs" it, and whatever the first learns from then on is
/// lost. It happened on 2026-08-30.
enum Instance {
    /// Quitting saves what was learned and hands the keys back, which takes a moment.
    private static let patience: TimeInterval = 5

    /// Open for the life of the process. The lock goes with the first descriptor of the file
    /// that this process closes, so it is only ever read and written through this one.
    nonisolated(unsafe) private static var file: Int32 = -1

    /// Takes the lock. The newest instance wins: whoever holds it is made to quit first.
    /// - Returns: false if the lock is still taken after that.
    static func claim() -> Bool {
        let url = SettingsStore.url.deletingLastPathComponent().appendingPathComponent("HAL_input.lock")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        file = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard file >= 0 else {
            // No reason to leave the user without an input method.
            log.error("cannot open \(url.path, privacy: .public): \(String(cString: strerror(errno)), privacy: .public)")
            return true
        }
        if let holder = lock() {
            log.notice("another HAL_input is running, pid=\(holder); asking it to quit")
            stop(holder)
            guard lock() == nil else { return false }
        }
        var last = [UInt8](repeating: 0, count: 100)
        let length = pread(file, &last, last.count, 0)
        if length > 0 {
            log.error("the last run ended without cleaning up: \(String(decoding: last.prefix(length), as: UTF8.self), privacy: .public)")
        }
        ftruncate(file, 0)
        let run = Array("pid \(getpid()), started \(Date.now.ISO8601Format())".utf8)
        pwrite(file, run, run.count, 0)
        return true
    }

    /// The last thing a clean exit does.
    static func leave() {
        ftruncate(file, 0)
    }

    /// Makes every running app with this bundle ID quit, and says which there were.
    static func quit(bundleID: String) -> [pid_t] {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .map(\.processIdentifier).filter { $0 > 0 && $0 != getpid() }
        running.forEach(stop)
        return running
    }

    /// SIGKILL is for one that hangs. macOS does not count it as a crash.
    private static func stop(_ pid: pid_t) {
        guard kill(pid, SIGTERM) == 0, !hasExited(pid, within: patience) else { return }
        kill(pid, SIGKILL)
        _ = hasExited(pid, within: 1)
    }

    private static func hasExited(_ pid: pid_t, within limit: TimeInterval) -> Bool {
        let deadline = Date.now.addingTimeInterval(limit)
        while kill(pid, 0) == 0 {
            guard Date.now < deadline else { return false }
            usleep(20_000)
        }
        return true
    }

    /// nil once the lock is ours, otherwise who holds it. A record lock, because the kernel
    /// names its holder and drops it with the process, however that ends.
    private static func lock() -> pid_t? {
        while true {
            var request = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
            if fcntl(file, F_SETLK, &request) == 0 { return nil }
            guard errno == EACCES || errno == EAGAIN, fcntl(file, F_GETLK, &request) == 0 else {
                log.error("cannot lock the data directory: \(String(cString: strerror(errno)), privacy: .public)")
                return nil
            }
            if request.l_type != Int16(F_UNLCK) { return request.l_pid }
            // Let go of in between.
        }
    }
}
