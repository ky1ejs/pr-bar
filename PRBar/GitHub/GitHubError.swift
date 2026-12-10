import Foundation

/// Why fetching pull requests failed. No case carries the token, so no
/// description of an error can show it.
enum GitHubError: Error, Equatable, Sendable {
    /// HTTP 401: the token is missing, wrong, expired or revoked.
    case unauthorized
    /// HTTP 429; HTTP 403 with rate-limit headers or a message about a rate
    /// limit; a GraphQL `RATE_LIMITED` error; or an HTTP 200 with no search
    /// results that has `x-ratelimit-remaining: 0` or a message about a rate
    /// limit. `resetAt` is when to try again: the time from `retry-after`
    /// (up to 24 hours) or `x-ratelimit-reset` (up to an hour), or one minute
    /// after the response when GitHub gave none or an unusable one. The
    /// client always sets it, but the type allows nil.
    case rateLimited(resetAt: Date?)
    /// HTTP 200 with an `errors` array and no search results, and no sign of
    /// a rate limit (see `rateLimited`). Holds each error's message. Errors that come with results are returned in
    /// `SearchResults.partialErrors` instead.
    case graphQL(messages: [String])
    /// Any other HTTP status that isn't a success.
    case httpStatus(Int)
    /// The request never got a response, for example with no network.
    case transport(String)
    /// The response wasn't the JSON the query asks for.
    case decoding(String)
}

extension GitHubError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unauthorized:
            "GitHub rejected the token. Check that it is valid and has not expired."
        case .rateLimited(let resetAt):
            if let resetAt {
                "GitHub's rate limit was reached. It resets at \(resetAt.formatted(date: .omitted, time: .shortened))."
            } else {
                // The client always sets `resetAt`, so this is unreachable
                // from it; it stays because the type allows nil.
                "GitHub's rate limit was reached. Try again later."
            }
        case .graphQL(let messages):
            "GitHub returned an error: \(messages.joined(separator: "; "))"
        case .httpStatus(let status):
            "GitHub returned HTTP \(status)."
        case .transport(let detail):
            "Could not reach GitHub: \(detail)"
        case .decoding(let detail):
            "Could not read GitHub's response: \(detail)"
        }
    }
}

extension GitHubError: CustomStringConvertible {
    var description: String { errorDescription ?? "GitHub error" }
}
