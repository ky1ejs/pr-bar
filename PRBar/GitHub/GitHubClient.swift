import Foundation

/// Fetches pull requests from GitHub's GraphQL API, one section per request.
///
/// The token goes only into the `Authorization` header. The client logs
/// nothing, and its descriptions and errors never include the token.
struct GitHubClient: Sendable {
    static let defaultEndpoint = URL(string: "https://api.github.com/graphql")!

    /// The most results one section shows. Pagination is out of scope.
    static let pageSize = 50

    private let token: String
    private let transport: any HTTPTransport
    private let endpoint: URL
    private let now: @Sendable () -> Date

    /// `now` is the clock behind a rate limit's reset date when GitHub gives
    /// no time of its own. Tests pass a fixed one.
    init(
        token: String,
        transport: any HTTPTransport = URLSession.shared,
        endpoint: URL = defaultEndpoint,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.token = token
        self.transport = transport
        self.endpoint = endpoint
        self.now = now
    }

    func fetch(_ section: PullRequestSection) async throws(GitHubError) -> SearchResults {
        try await search(section.searchQuery)
    }

    /// Runs one GraphQL `search` (`type: ISSUE`, first 50) and returns the
    /// pull requests in it, skipping any other kind of result and any result
    /// GitHub couldn't read. Errors that came with usable results are in
    /// `SearchResults.partialErrors`; it throws only when there are none.
    func search(_ searchQuery: String) async throws(GitHubError) -> SearchResults {
        let request = makeRequest(searchQuery: searchQuery)

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            throw .transport(Self.describe(error))
        }

        let received = now()
        try Self.checkStatus(response, body: data, now: received)
        return try Self.decode(data, response: response, now: received)
    }

    func makeRequest(searchQuery: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("PRBar", forHTTPHeaderField: "User-Agent")
        let body = RequestBody(query: Self.query, variables: .init(searchQuery: searchQuery, first: Self.pageSize))
        // Encoding two strings and an Int can't fail.
        request.httpBody = try? JSONEncoder().encode(body)
        return request
    }

    static let query = """
        query PRBarSearch($searchQuery: String!, $first: Int!) {
          search(query: $searchQuery, type: ISSUE, first: $first) {
            nodes {
              __typename
              ... on PullRequest {
                id
                number
                title
                url
                isDraft
                createdAt
                updatedAt
                reviewDecision
                repository { nameWithOwner }
                author { login }
                commits(last: 1) {
                  nodes { commit { statusCheckRollup { state } } }
                }
              }
            }
          }
        }
        """

    // MARK: - Responses

    private static func checkStatus(_ response: HTTPURLResponse, body: Data, now: Date) throws(GitHubError) {
        let status = response.statusCode
        switch status {
        case 200..<300:
            return
        case 401:
            throw .unauthorized
        case 403, 429:
            if status == 429 || hasRateLimitHeaders(response) || mentionsRateLimit(body) {
                throw .rateLimited(resetAt: resetDate(response, now: now))
            }
            throw .httpStatus(status)
        default:
            throw .httpStatus(status)
        }
    }

    /// GitHub sets `x-ratelimit-remaining: 0` for the primary rate limit and
    /// `retry-after` for secondary rate limits.
    private static func hasRateLimitHeaders(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
            || response.value(forHTTPHeaderField: "retry-after") != nil
    }

    /// A secondary rate limit doesn't always send `retry-after`, and leaves
    /// `x-ratelimit-remaining` above 0. GitHub's message then says that a
    /// secondary rate limit was hit.
    private static func mentionsRateLimit(_ body: Data) -> Bool {
        guard let payload = try? JSONDecoder().decode(MessagePayload.self, from: body) else {
            return false
        }
        return payload.message.localizedCaseInsensitiveContains("rate limit")
    }

    /// GitHub's minimum wait when it names no time: one minute.
    static let defaultWait: TimeInterval = 60

    /// The longest wait taken from `x-ratelimit-reset`: one hour, the length
    /// of GitHub's primary rate-limit window. A later reset is clamped to it,
    /// so a bad header can't park the client for days or overflow a `Date`.
    static let maxWait: TimeInterval = 3600

    /// The longest wait taken from `retry-after`: 24 hours. GitHub documents
    /// no bound, so the value is honoured as sent; this only keeps a junk
    /// value such as 1e12 from producing an absurd date.
    static let maxRetryAfter: TimeInterval = 86400

    /// When to try again, following GitHub's documentation: `retry-after`
    /// (seconds) when present; otherwise `x-ratelimit-reset` (epoch seconds),
    /// but only when `x-ratelimit-remaining` is 0, since GitHub sends that
    /// header on every response and it is the primary window's reset;
    /// otherwise one minute from `now`.
    ///
    /// A header counts only if it is a finite, non-negative number. The
    /// result is always after `now` (a date that isn't becomes now plus
    /// `defaultWait`). `retry-after` is honoured as sent, at most
    /// `maxRetryAfter` after `now`; `x-ratelimit-reset` is at most `maxWait`
    /// after it.
    private static func resetDate(_ response: HTTPURLResponse?, now: Date) -> Date {
        let fallback = now.addingTimeInterval(defaultWait)
        if let retryAfter = response?.value(forHTTPHeaderField: "retry-after").flatMap(headerNumber) {
            let candidate = now.addingTimeInterval(min(retryAfter, maxRetryAfter))
            return candidate > now ? candidate : fallback
        } else if response?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0",
                  let reset = response?.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(headerNumber) {
            let candidate = Date(timeIntervalSince1970: reset)
            guard candidate > now else { return fallback }
            return min(candidate, now.addingTimeInterval(maxWait))
        } else {
            return fallback
        }
    }

    /// A header value as a number, or nil unless it is finite and not negative.
    private static func headerNumber(_ value: String) -> TimeInterval? {
        guard let number = TimeInterval(value.trimmingCharacters(in: .whitespaces)),
              number.isFinite, number >= 0 else { return nil }
        return number
    }

    /// Decodes a response body. `response` and `now` supply the rate-limit
    /// reset time when the body reports a rate limit.
    static func decode(_ data: Data, response: HTTPURLResponse? = nil, now: Date = Date()) throws(GitHubError) -> SearchResults {
        let envelope: ResponseEnvelope
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            envelope = try decoder.decode(ResponseEnvelope.self, from: data)
        } catch {
            throw .decoding(describe(error))
        }

        let errors = envelope.errors ?? []
        if errors.contains(where: { $0.type == "RATE_LIMITED" }) {
            throw .rateLimited(resetAt: resetDate(response, now: now))
        }
        guard let search = envelope.data?.search else {
            // GitHub documents that a rate limit can answer HTTP 200: a
            // primary limit with `x-ratelimit-remaining: 0`, whatever the
            // message says, and a secondary limit with a message about it, in
            // `errors` or at the top level. (GitHub's current documentation
            // doesn't use the older "abuse detection" wording, so it isn't
            // matched.)
            let messages = errors.map(\.message) + [envelope.message].compactMap { $0 }
            if response?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
                || messages.contains(where: { $0.localizedCaseInsensitiveContains("rate limit") }) {
                throw .rateLimited(resetAt: resetDate(response, now: now))
            }
            if !errors.isEmpty {
                throw .graphQL(messages: errors.map(\.message))
            }
            throw .decoding("The response has no data.")
        }
        // A result GitHub couldn't read is a null node; compactMap drops it.
        return SearchResults(
            pullRequests: search.nodes.compactMap { $0?.pullRequest },
            partialErrors: errors.map { PartialError(type: $0.type, message: $0.message) },
            nodeCount: search.nodes.count
        )
    }

    /// A short description of an underlying error. The request's headers
    /// aren't part of any error these come from, so the token can't be.
    private static func describe(_ error: any Error) -> String {
        switch error {
        case let DecodingError.typeMismatch(_, context),
             let DecodingError.valueNotFound(_, context),
             let DecodingError.keyNotFound(_, context),
             let DecodingError.dataCorrupted(context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        default:
            return error.localizedDescription
        }
    }
}

extension GitHubClient: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "GitHubClient(endpoint: \(endpoint.absoluteString))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["endpoint": endpoint]) }
}

// MARK: - Wire format

private struct RequestBody: Encodable {
    struct Variables: Encodable {
        let searchQuery: String
        let first: Int
    }

    let query: String
    let variables: Variables
}

private struct ResponseEnvelope: Decodable {
    let data: ResponseData?
    let errors: [GraphQLErrorPayload]?
    /// Set instead of `data` and `errors` on a REST-style error body.
    let message: String?
}

private struct MessagePayload: Decodable {
    let message: String
}

private struct GraphQLErrorPayload: Decodable {
    let type: String?
    let message: String
}

private struct ResponseData: Decodable {
    let search: SearchResult?
}

private struct SearchResult: Decodable {
    let nodes: [SearchNode?]
}

/// One search result. Only pull requests are decoded; issues and anything
/// else leave `pullRequest` nil.
private struct SearchNode: Decodable {
    let pullRequest: PullRequest?

    private enum CodingKeys: String, CodingKey {
        case typename = "__typename"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let typename = try container.decodeIfPresent(String.self, forKey: .typename)
        guard typename == "PullRequest" else {
            pullRequest = nil
            return
        }
        pullRequest = try PullRequestNode(from: decoder).pullRequest
    }
}

private struct PullRequestNode: Decodable {
    struct Repository: Decodable { let nameWithOwner: String }
    struct Author: Decodable { let login: String }
    struct Commits: Decodable { let nodes: [CommitNode?]? }
    struct CommitNode: Decodable { let commit: Commit }
    struct Commit: Decodable { let statusCheckRollup: Rollup? }
    struct Rollup: Decodable { let state: String }

    let id: String
    let number: Int
    let title: String
    let url: URL
    let isDraft: Bool
    let createdAt: Date
    let updatedAt: Date
    let reviewDecision: String?
    let repository: Repository
    let author: Author?
    let commits: Commits?

    var pullRequest: PullRequest {
        let headCommit = commits?.nodes?.last??.commit
        return PullRequest(
            id: id,
            number: number,
            title: title,
            url: url,
            repository: repository.nameWithOwner,
            authorLogin: author?.login ?? "ghost",
            isDraft: isDraft,
            createdAt: createdAt,
            updatedAt: updatedAt,
            ciStatus: CIStatus(rollupState: headCommit?.statusCheckRollup?.state),
            reviewState: ReviewState(reviewDecision: reviewDecision)
        )
    }
}
