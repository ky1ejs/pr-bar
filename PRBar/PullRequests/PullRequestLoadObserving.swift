/// Told about loads that finish for the current token. The store calls it
/// only from a load that wasn't cancelled or replaced by a token change.
@MainActor
protocol PullRequestLoadObserving: AnyObject {
    /// The sections that loaded, by section ID. A section that failed is
    /// left out.
    func pullRequestsLoaded(_ results: [PullRequestSection.ID: SearchResults])
    /// The token changed or is gone: what earlier loads showed no longer counts.
    func resetBaseline()
}
