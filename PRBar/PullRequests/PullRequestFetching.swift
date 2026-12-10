/// Fetches one section of pull requests. `GitHubClient` conforms; tests use a fake.
protocol PullRequestFetching: Sendable {
    func fetch(_ section: PullRequestSection) async throws(GitHubError) -> SearchResults
}

extension GitHubClient: PullRequestFetching {}
