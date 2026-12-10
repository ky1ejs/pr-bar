import Foundation

/// One user notification about a pull request: what it says and which page
/// clicking it opens.
struct PullRequestNotification: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        /// The pull request newly appeared in "Review requested".
        case reviewRequested
        /// An authored pull request's CI status changed to failure.
        case checksFailed
    }

    static let urlKey = "url"

    let kind: Kind
    let pullRequestID: PullRequest.ID
    let title: String
    let body: String
    let url: URL

    init(_ kind: Kind, _ pullRequest: PullRequest) {
        self.kind = kind
        pullRequestID = pullRequest.id
        switch kind {
        case .reviewRequested: title = "Review requested"
        case .checksFailed: title = "Checks failed"
        }
        body = "\(pullRequest.repository)#\(pullRequest.number): \(pullRequest.title)"
        url = pullRequest.url
    }

    /// The system notification's identifier.
    var id: String { "\(kind.rawValue)-\(pullRequestID)" }

    /// Carried by the system notification, so a click can find the URL.
    var userInfo: [AnyHashable: Any] { [Self.urlKey: url.absoluteString] }
}

/// What clicking a notification does: opens the pull request it is about.
enum NotificationClick {
    /// The web URL in a notification's `userInfo`, or nil if there is none.
    static func url(from userInfo: [AnyHashable: Any]) -> URL? {
        guard let string = userInfo[PullRequestNotification.urlKey] as? String,
              let url = URL(string: string),
              url.scheme == "https" || url.scheme == "http"
        else { return nil }
        return url
    }

    /// Opens the notification's URL with `open`, if it has one.
    static func handle(userInfo: [AnyHashable: Any], open: (URL) -> Void) {
        if let url = url(from: userInfo) { open(url) }
    }
}
