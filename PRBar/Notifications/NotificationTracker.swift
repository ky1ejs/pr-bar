/// Decides which notifications a load calls for by comparing it with the
/// loads before it. Pure: no system services, no clock.
///
/// Each section keeps its own baseline:
/// - It is nil until the section first loads, and that load only sets it, so
///   the first load after launch or after a token change notifies nothing.
/// - A section that failed to load (nil results) leaves its baseline alone
///   and notifies nothing. In a refresh where one section loads and the other
///   fails, the one that loaded is compared and notifies as usual.
/// - Partial results (GitHub hid some pull requests, for example behind SAML)
///   are read like full ones: what they show is the baseline. A token that
///   isn't SSO-authorized for an org has the same pull requests hidden on
///   every load, so those never enter the baseline, and the ones it shows
///   are reported faithfully; that keeps "leaves and comes back notifies
///   again" working for everything the user can see. The remaining edge: a
///   pull request shown in one load and hidden in the next (SSO access
///   lapsing or being granted between loads) is taken as having left, and
///   notifies again when it is shown again.
/// - A full page (`GitHubClient.pageSize` nodes as GitHub returned them,
///   null and non-pull-request nodes included) may not be the whole list, so absence from it doesn't count as
///   leaving: the section adds what it shows to its baseline and removes only
///   what it shows no longer matching. The remaining edge: a pull request that
///   really leaves and comes back while the list stays at or above the page
///   size doesn't notify again. The first load below a full page sets the
///   baseline to what it shows. And a pull request beyond the page notifies
///   the first time it is shown, however long it has been in the list.
///
/// "Review requested" notifies for each pull request not in its baseline, so
/// one that leaves and comes back notifies again. "Authored" notifies for each
/// pull request whose CI is failing and wasn't failing at the last load, so a
/// failure that stays notifies once, and one that passes and fails again
/// notifies again.
struct NotificationTracker: Equatable, Sendable {
    /// Pull requests in "Review requested" at the last load.
    private(set) var reviewRequested: Set<PullRequest.ID>?
    /// Authored pull requests whose CI was failing at the last load.
    private(set) var failingChecks: Set<PullRequest.ID>?

    /// Compares a load with the baselines, moves them on, and returns the
    /// notifications to post. Pass nil for a section that failed to load.
    mutating func update(reviewRequested: SearchResults?, authored: SearchResults?) -> [PullRequestNotification] {
        var notifications: [PullRequestNotification] = []
        if let results = reviewRequested {
            let added: [PullRequest]
            (self.reviewRequested, added) = Self.advance(
                self.reviewRequested,
                results: results,
                matching: { _ in true }
            )
            notifications += added.map { PullRequestNotification(.reviewRequested, $0) }
        }
        if let results = authored {
            let added: [PullRequest]
            (failingChecks, added) = Self.advance(
                failingChecks,
                results: results,
                matching: { $0.ciStatus == .failure }
            )
            notifications += added.map { PullRequestNotification(.checksFailed, $0) }
        }
        return notifications
    }

    /// Returns the next baseline (the shown pull requests that match) and the
    /// matching pull requests that weren't in the old one. Without a baseline,
    /// returns the first one and nothing to notify.
    private static func advance(
        _ baseline: Set<PullRequest.ID>?,
        results: SearchResults,
        matching: (PullRequest) -> Bool
    ) -> (Set<PullRequest.ID>, [PullRequest]) {
        let matches = results.pullRequests.filter(matching)
        let matchIDs = Set(matches.map(\.id))
        guard let baseline else { return (matchIDs, []) }

        var seen = Set<PullRequest.ID>()
        let added = matches.filter { !baseline.contains($0.id) && seen.insert($0.id).inserted }
        if results.nodeCount >= GitHubClient.pageSize {
            let shown = Set(results.pullRequests.map(\.id))
            return (baseline.subtracting(shown).union(matchIDs), added)
        }
        return (matchIDs, added)
    }
}
