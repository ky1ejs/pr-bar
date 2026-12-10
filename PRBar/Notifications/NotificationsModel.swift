import Foundation
import Observation

/// Posts notifications for new review requests and failed checks, and holds
/// the "Notifications" setting.
///
/// Every finished load moves the tracker's baselines on, even with the
/// setting off, so turning it on later doesn't post changes from before.
@MainActor
@Observable
final class NotificationsModel: PullRequestLoadObserving {
    static let enabledKey = "notificationsEnabled"

    /// The setting. On unless the user turned it off.
    private(set) var isEnabled: Bool
    /// Whether the system lets the app post; nil until first read. Read when
    /// settings opens and before posting, never at launch.
    private(set) var authorization: NotificationAuthorization?

    @ObservationIgnored private let center: any UserNotificationCenter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private(set) var tracker = NotificationTracker()
    /// The last queued authorization read or delivery. Each waits for the
    /// one before it, so tests can wait for all of them by awaiting this.
    @ObservationIgnored private(set) var pendingWork: Task<Void, Never>?

    /// Reads the setting from `defaults`, and nothing from the centre.
    init(center: any UserNotificationCenter, defaults: UserDefaults) {
        self.center = center
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// The user denied notifications in the system prompt or System Settings.
    var isDenied: Bool { authorization == .denied }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
    }

    /// Starts handling notification clicks. Called once at launch.
    func activate() {
        center.activate()
    }

    /// Reads the authorization status again, for settings.
    func refreshAuthorization() {
        enqueue { [center] in
            self.authorization = await center.authorizationStatus()
        }
    }

    // MARK: - PullRequestLoadObserving

    func pullRequestsLoaded(_ results: [PullRequestSection.ID: SearchResults]) {
        let notifications = tracker.update(
            reviewRequested: results[PullRequestSection.reviewRequested.id],
            authored: results[PullRequestSection.authored.id]
        )
        guard isEnabled, !notifications.isEmpty else { return }
        enqueue { await self.deliver(notifications) }
    }

    func resetBaseline() {
        tracker = NotificationTracker()
    }

    // MARK: - Posting

    /// Asks for authorization the first time there is something to post.
    private func deliver(_ notifications: [PullRequestNotification]) async {
        guard isEnabled else { return }
        var status = await center.authorizationStatus()
        if status == .notDetermined {
            await center.requestAuthorization()
            status = await center.authorizationStatus()
        }
        authorization = status
        guard status == .authorized else { return }
        for notification in notifications {
            await center.post(notification)
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = pendingWork
        pendingWork = Task {
            await previous?.value
            await work()
        }
    }
}
