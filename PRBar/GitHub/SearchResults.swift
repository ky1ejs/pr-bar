import Foundation

/// The pull requests one search returned, and any errors GitHub reported
/// alongside them.
///
/// GitHub answers with both `data` and `errors` when it can read some results
/// but not others, for example a pull request in an organization with SAML
/// single sign-on that the token isn't authorized for. That result comes back
/// as a `null` node and is left out of `pullRequests`; its error is kept in
/// `partialErrors` so the UI can say that some results are hidden.
struct SearchResults: Equatable, Sendable {
    let pullRequests: [PullRequest]
    let partialErrors: [PartialError]
    /// How many nodes GitHub returned for the page, counting null nodes and
    /// results that aren't pull requests. There is no default: a caller that
    /// rebuilds a value has to pass the count on.
    let nodeCount: Int

    init(pullRequests: [PullRequest], partialErrors: [PartialError] = [], nodeCount: Int) {
        self.pullRequests = pullRequests
        self.partialErrors = partialErrors
        self.nodeCount = nodeCount
    }

    /// True when GitHub reported errors, so some results may be missing.
    var isPartial: Bool { !partialErrors.isEmpty }
}

/// One GraphQL error that came with usable data.
struct PartialError: Equatable, Sendable {
    /// GitHub's error type, such as `FORBIDDEN`, if it sent one.
    let type: String?
    let message: String
}
