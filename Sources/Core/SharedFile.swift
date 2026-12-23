import Foundation

/// One of the JSON files HAL's two processes share in `SettingsStore.directory`.
///
/// Reading is the hot path: every keystroke asks for the settings and both word lists, so a
/// load costs one stat unless the file changed. Writing is atomic, so the other process never
/// sees half a file. Main-thread only, like everything that calls it (D1).
final class SharedFile<Value: Codable> {
    /// An atomic write replaces the file, so the inode moves even within one timestamp tick.
    private struct Stamp: Equatable {
        let path: String
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            self.path = path
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private let name: String
    /// What a missing or unreadable file means.
    private let fallback: Value
    private var cache: (stamp: Stamp, value: Value)?

    init(_ name: String, fallback: Value) {
        self.name = name
        self.fallback = fallback
    }

    var url: URL {
        SettingsStore.directory.appendingPathComponent(name)
    }

    var exists: Bool {
        Stamp(url.path) != nil
    }

    func load() -> Value {
        let url = url
        guard let stamp = Stamp(url.path) else { return fallback }
        if let cache, cache.stamp == stamp { return cache.value }
        let value: Value
        do {
            value = try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
        } catch {
            // A file hand-edited into invalidity must not silently look like a clean default.
            SettingsStore.log.error("\(self.name, privacy: .public) is unreadable, using defaults: \(error.localizedDescription, privacy: .public)")
            value = fallback
        }
        cache = (stamp, value)
        return value
    }

    func save(_ value: Value) {
        do {
            let data = try JSONEncoder().encode(value)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            SettingsStore.log.error("could not save \(self.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// How one process tells the other that a shared file changed (D33). The case names the
/// writer, so each process listens only to the other one.
enum SharedChange: String {
    case controlCenter = "control-center"
    case inputMethod = "input-method"

    private static let name = Notification.Name("com.hal.inputmethod.settingsChanged")

    func announce() {
        // Tests write to a directory of their own, which is none of the live process's business.
        guard SettingsStore.directoryOverride == nil else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Self.name, object: rawValue, deliverImmediately: true)
    }

    /// `handler` runs on the main thread for the rest of the process's life.
    func observe(_ handler: @escaping @Sendable () -> Void) {
        _ = DistributedNotificationCenter.default().addObserver(
            forName: Self.name, object: rawValue, queue: .main) { _ in handler() }
    }
}
