import AppKit

/// Logs when the Mac goes to sleep and wakes, so an exported log shows
/// whether a load that got no response ran while the Mac slept. A load can
/// run during a short maintenance wake, when the network may be off, and
/// macOS posts no wake notification for one.
@MainActor
final class SleepLog {
    private var observers: [any NSObjectProtocol] = []

    /// Starts logging. Calling it again does nothing.
    func start(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard observers.isEmpty else { return }
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                Log.app.notice("The Mac is going to sleep")
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                Log.app.notice("The Mac woke from sleep")
            },
        ]
    }
}
