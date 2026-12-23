import CoreGraphics
import Foundation

/// Brings librime in line with the settings and the word lists while the input method runs
/// (D33). Both steps hold up the main thread, a rebuild for about 0.15 s, so they wait until
/// nobody is composing and the keyboard has been quiet for a moment.
enum EngineRefresh {
    /// A change in the control center should be there by the time its user is back in a text.
    private static let afterSettings: TimeInterval = 0.7
    /// ⌘⇧⌫ and ⌘⇧↩ come in the middle of writing.
    private static let afterWordKey: TimeInterval = 3

    nonisolated(unsafe) private static var timer: Timer?

    static func start() {
        SharedChange.controlCenter.observe { schedule(after: afterSettings) }
        // Words added while the input method was not running.
        schedule(after: afterWordKey)
    }

    static func wordsDidChange() {
        SharedChange.inputMethod.announce()
        schedule(after: afterWordKey)
    }

    private static func schedule(after quiet: TimeInterval) {
        timer?.invalidate()
        let next = Timer(timeInterval: quiet, repeats: false) { _ in run(afterQuiet: quiet) }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private static func run(afterQuiet quiet: TimeInterval) {
        let sinceLastKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState,
                                                                   eventType: .keyDown)
        guard !InputController.isComposing, sinceLastKey >= quiet else {
            return schedule(after: quiet)
        }
        RimeRuntime.redeployIfNeeded()
        RimeEngine.shared.alignWords()
        RimeEngine.shared.warmUp()
    }
}
