import Foundation

/// Why a section failed to load, grouped the way the popover explains it.
enum LoadError: Equatable, Sendable {
    /// GitHub rejected the token.
    case unauthorized
    /// GitHub's rate limit was reached. `resetAt` is when to try again, if known.
    case rateLimited(resetAt: Date?)
    /// The request got no response, for example with no network.
    case offline
    /// Anything else, with a description that never holds the token.
    case other(String)

    init(_ error: GitHubError) {
        switch error {
        case .unauthorized: self = .unauthorized
        case .rateLimited(let resetAt): self = .rateLimited(resetAt: resetAt)
        case .transport: self = .offline
        case .graphQL, .httpStatus, .decoding: self = .other(error.description)
        }
    }
}

/// What one section of the popover shows.
struct SectionState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// Nothing requested yet, or cleared because there is no token.
        case idle
        case loading
        case loaded
        case failed(LoadError)
    }

    var phase: Phase = .idle
    /// The results of the last load that succeeded, pull requests sorted by
    /// most recently updated first. Kept while a later load is running or
    /// after it fails, so the list doesn't disappear.
    var results: SearchResults?

    var pullRequests: [PullRequest] { results?.pullRequests ?? [] }

    /// Sorts by `updatedAt`, newest first; ties keep a stable order by ID.
    static func sorted(_ results: SearchResults) -> SearchResults {
        let pullRequests = results.pullRequests.sorted { a, b in
            a.updatedAt != b.updatedAt ? a.updatedAt > b.updatedAt : a.id < b.id
        }
        return SearchResults(
            pullRequests: pullRequests,
            partialErrors: results.partialErrors,
            nodeCount: results.nodeCount
        )
    }
}
