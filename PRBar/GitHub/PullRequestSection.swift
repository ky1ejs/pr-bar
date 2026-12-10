/// One list in the popover, defined by a GitHub search string.
struct PullRequestSection: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let searchQuery: String

    static let authored = PullRequestSection(
        id: "authored",
        title: "Authored by me",
        searchQuery: "is:pr is:open author:@me archived:false"
    )

    static let reviewRequested = PullRequestSection(
        id: "review-requested",
        title: "Review requested",
        searchQuery: "is:pr is:open review-requested:@me archived:false"
    )

    static let all: [PullRequestSection] = [.authored, .reviewRequested]
}
