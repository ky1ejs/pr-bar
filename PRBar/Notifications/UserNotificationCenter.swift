import AppKit
@preconcurrency import UserNotifications

/// Whether the app may post notifications. Mirrors `UNAuthorizationStatus`.
enum NotificationAuthorization: Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
}

/// The part of `UNUserNotificationCenter` the app uses, so tests can swap in
/// a fake. Nothing here runs until called: creating one touches nothing.
protocol UserNotificationCenter: Sendable {
    /// Starts handling clicks on the app's notifications.
    @MainActor func activate()
    func authorizationStatus() async -> NotificationAuthorization
    /// Shows the system prompt if the user hasn't answered it yet.
    func requestAuthorization() async
    func post(_ notification: PullRequestNotification) async
}

/// The real centre. Used only on a live launch.
final class SystemNotificationCenter: NSObject, UserNotificationCenter, UNUserNotificationCenterDelegate, Sendable {
    private var center: UNUserNotificationCenter { .current() }

    @MainActor func activate() {
        // The centre holds its delegate weakly; the app model keeps this alive.
        center.delegate = self
    }

    func authorizationStatus() async -> NotificationAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized, .provisional: .authorized
        @unknown default: .denied
        }
    }

    func requestAuthorization() async {
        _ = try? await center.requestAuthorization(options: [.alert])
    }

    func post(_ notification: PullRequestNotification) async {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.userInfo = notification.userInfo
        let request = UNNotificationRequest(identifier: notification.id, content: content, trigger: nil)
        try? await center.add(request)
    }

    /// Shows banners while the popover is open too.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    /// A click opens the pull request in the browser.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let url = NotificationClick.url(from: response.notification.request.content.userInfo) {
            Task { @MainActor in NSWorkspace.shared.open(url) }
        }
        completionHandler()
    }
}

/// A centre that touches nothing: always authorized, and posting does
/// nothing. Used while hosting tests, in debug fake-data launches and as the
/// default, so no code path reaches `UNUserNotificationCenter` unless the app
/// wires in `SystemNotificationCenter` on a live launch.
struct InertNotificationCenter: UserNotificationCenter {
    @MainActor func activate() {}
    func authorizationStatus() async -> NotificationAuthorization { .authorized }
    func requestAuthorization() async {}
    func post(_ notification: PullRequestNotification) async {}
}
