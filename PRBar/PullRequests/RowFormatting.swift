import Foundation

/// How a CI status or review state is shown: an SF Symbol, a short label and a tint.
struct StatusBadge: Equatable {
    enum Tint: Equatable { case green, red, orange, secondary }

    let symbol: String
    let label: String
    let tint: Tint
}

/// The text and icons of one row, worked out from a pull request.
struct PullRequestRowModel: Equatable, Identifiable {
    let id: String
    let title: String
    /// `owner/repo#number`.
    let reference: String
    let ci: StatusBadge
    /// Nil when no review decision applies.
    let review: StatusBadge?
    let isDraft: Bool
    /// Compact time since the pull request was opened, such as `3d`.
    let age: String
    /// Opened in the default browser when the row is clicked.
    let url: URL

    init(_ pullRequest: PullRequest, now: Date) {
        id = pullRequest.id
        title = pullRequest.title
        reference = "\(pullRequest.repository)#\(pullRequest.number)"
        ci = Self.badge(for: pullRequest.ciStatus)
        review = Self.badge(for: pullRequest.reviewState)
        isDraft = pullRequest.isDraft
        age = Self.age(from: pullRequest.createdAt, to: now)
        url = pullRequest.url
    }

    static func badge(for status: CIStatus) -> StatusBadge {
        switch status {
        case .success: StatusBadge(symbol: "checkmark.circle.fill", label: "Checks passed", tint: .green)
        case .failure: StatusBadge(symbol: "xmark.circle.fill", label: "Checks failed", tint: .red)
        case .pending: StatusBadge(symbol: "clock.fill", label: "Checks running", tint: .orange)
        case .none: StatusBadge(symbol: "circle.dashed", label: "No checks", tint: .secondary)
        }
    }

    static func badge(for state: ReviewState) -> StatusBadge? {
        switch state {
        case .approved: StatusBadge(symbol: "checkmark", label: "Approved", tint: .green)
        case .changesRequested: StatusBadge(symbol: "exclamationmark.bubble", label: "Changes requested", tint: .red)
        case .reviewRequired: StatusBadge(symbol: "eye", label: "Review required", tint: .secondary)
        case .none: nil
        }
    }

    /// `now` under a minute, then minutes, hours, days, weeks (from 2 weeks),
    /// months (from 60 days) and years (from 365 days). A date in the future
    /// counts as now.
    static func age(from date: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        let minute = 60, hour = 60 * minute, day = 24 * hour
        switch seconds {
        case ..<minute: return "now"
        case ..<hour: return "\(seconds / minute)m"
        case ..<day: return "\(seconds / hour)h"
        case ..<(14 * day): return "\(seconds / day)d"
        case ..<(60 * day): return "\(seconds / (7 * day))w"
        case ..<(365 * day): return "\(seconds / (30 * day))mo"
        default: return "\(seconds / (365 * day))y"
        }
    }
}

/// The plain messages the popover shows.
enum PopoverMessages {
    static let noToken = "Sign in with GitHub in Settings to see your pull requests."
    static let tokenUnreadable = "Couldn't read the GitHub token from the Keychain."
    /// The banner when GitHub rejected a token from "Sign in with GitHub"
    /// and it couldn't be renewed.
    static let signInExpired = "GitHub no longer accepts PR Bar's sign-in. Sign in again to keep your pull requests up to date."
    /// The banner when GitHub rejected a pasted token.
    static let pastedTokenRejected = "GitHub rejected your personal access token. It may have expired or been revoked; replace it in Settings."

    static func empty(_ section: PullRequestSection) -> String {
        section == .reviewRequested
            ? "No pull requests are waiting on your review."
            : "You have no open pull requests."
    }

    static func error(_ error: LoadError) -> String {
        switch error {
        case .unauthorized:
            return "GitHub rejected the token. It may have expired or been revoked; update it in Settings."
        case .rateLimited(let resetAt):
            if let resetAt {
                return "GitHub's rate limit was reached. Try again after \(resetAt.formatted(date: .omitted, time: .shortened))."
            }
            return "GitHub's rate limit was reached. Try again in a few minutes."
        case .offline:
            return "Can't reach GitHub. Check your internet connection."
        case .other(let detail):
            return "Couldn't load pull requests. \(detail)"
        }
    }

    /// Shown under the last loaded list when a refresh fails.
    static func refreshFailed(_ error: LoadError) -> String {
        "Couldn't refresh, showing the last loaded list. \(self.error(error))"
    }

    /// Why some results are hidden when GitHub returned partial results.
    static func partial(_ errors: [PartialError]) -> String {
        let mentionsSAML = errors.contains { $0.message.localizedCaseInsensitiveContains("SAML") }
        if mentionsSAML {
            return "Some pull requests are hidden: an organization requires SAML single sign-on, and the token isn't authorized for it. Authorize the token for that organization on GitHub."
        }
        let reasons = Set(errors.map(\.message)).sorted().joined(separator: " ")
        return "Some pull requests are hidden because GitHub couldn't return them. \(reasons)"
    }
}
