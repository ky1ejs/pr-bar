import Foundation

/// An open pull request, as shown in one row of the popover.
struct PullRequest: Identifiable, Equatable, Hashable, Sendable {
    /// GitHub's global node ID.
    let id: String
    let number: Int
    let title: String
    let url: URL
    /// The repository as `owner/name`.
    let repository: String
    /// The author's login, or `ghost` when the account was deleted.
    let authorLogin: String
    let isDraft: Bool
    let createdAt: Date
    let updatedAt: Date
    let ciStatus: CIStatus
    let reviewState: ReviewState
}

/// The combined CI status of a pull request's head commit.
enum CIStatus: String, Equatable, Hashable, Sendable {
    case success
    case failure
    case pending
    /// The head commit has no checks or statuses.
    case none

    /// Maps `statusCheckRollup.state` (`StatusState` in GitHub's schema).
    init(rollupState: String?) {
        switch rollupState {
        case "SUCCESS": self = .success
        case "FAILURE", "ERROR": self = .failure
        case "PENDING", "EXPECTED": self = .pending
        default: self = .none
        }
    }
}

/// Where a pull request stands in review.
enum ReviewState: String, Equatable, Hashable, Sendable {
    case approved
    case changesRequested
    case reviewRequired
    /// No review policy applies, so GitHub reports no decision.
    case none

    /// Maps `reviewDecision` (`PullRequestReviewDecision` in GitHub's schema).
    init(reviewDecision: String?) {
        switch reviewDecision {
        case "APPROVED": self = .approved
        case "CHANGES_REQUESTED": self = .changesRequested
        case "REVIEW_REQUIRED": self = .reviewRequired
        default: self = .none
        }
    }
}
