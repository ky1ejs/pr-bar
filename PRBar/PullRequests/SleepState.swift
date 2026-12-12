import AppKit

/// Whether the Mac is asleep, from macOS's sleep and wake notifications,
/// and a log line for each, so an exported log shows when it slept.
///
/// macOS can wake a sleeping Mac for a few minutes of maintenance, often
/// with no network, and posts no wake notification for it. The refresh
/// timer still fires then. `PullRequestStore` skips those refreshes: they
/// can't load anything, and a token renewal whose answer is lost spends the
/// refresh token and signs the user out.
@MainActor
final class SleepState {
    private(set) var isAsleep = false
    private var observers: [any NSObjectProtocol] = []

    /// Starts watching. Calling it again does nothing. Tests pass their own
    /// center; the app uses the workspace's, which posts these notifications
    /// on the main thread. The handlers run on the posting thread.
    func start(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard observers.isEmpty else { return }
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed(asleep: true) }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed(asleep: false) }
            },
        ]
    }

    private func changed(asleep: Bool) {
        isAsleep = asleep
        if asleep {
            Log.app.notice("The Mac is going to sleep")
        } else {
            Log.app.notice("The Mac woke from sleep")
        }
    }
}
