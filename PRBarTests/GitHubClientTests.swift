import Foundation
import Testing
@testable import PRBar

// MARK: - Helpers

/// Answers every request with a canned response and records what was sent.
/// No test touches the network.
private actor StubTransport: HTTPTransport {
    enum Reply {
        case response(status: Int, headers: [String: String], body: Data)
        case failure(any Error)
    }

    private let reply: Reply
    private(set) var requests: [URLRequest] = []

    init(_ reply: Reply) {
        self.reply = reply
    }

    init(status: Int = 200, headers: [String: String] = [:], fixture: String) throws {
        self.init(.response(status: status, headers: headers, body: try Fixture.data(fixture)))
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        switch reply {
        case let .response(status, headers, body):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
            )!
            return (body, response)
        case let .failure(error):
            throw error
        }
    }
}

private final class FixtureBundleToken {}

private enum Fixture {
    static func data(_ name: String) throws -> Data {
        let bundle = Bundle(for: FixtureBundleToken.self)
        let url = try #require(bundle.url(forResource: name, withExtension: "json"), "Missing fixture \(name).json")
        return try Data(contentsOf: url)
    }
}

private let token = "ghp_TESTTOKEN_do_not_leak_1234567890"

/// The clock every rate-limit test uses, so reset dates are exact.
private let now = Date(timeIntervalSince1970: 1_796_000_000)

private func fetchError(_ transport: StubTransport) async -> GitHubError? {
    do {
        _ = try await GitHubClient(token: token, transport: transport, now: { now }).fetch(.authored)
        return nil
    } catch {
        return error
    }
}

private func date(_ iso: String) -> Date {
    ISO8601DateFormatter().date(from: iso)!
}

// MARK: - Decoding

struct GitHubClientDecodingTests {
    @Test func decodesFullResponse() async throws {
        let transport = try StubTransport(fixture: "search_full")
        let results = try await GitHubClient(token: token, transport: transport).fetch(.authored)
        let prs = results.pullRequests

        #expect(!results.isPartial)
        #expect(prs.count == 4)
        #expect(prs[0] == PullRequest(
            id: "PR_kwDOAAAAAc5aaaa1",
            number: 101,
            title: "Add the GraphQL client",
            url: URL(string: "https://github.com/octo-org/widgets/pull/101")!,
            repository: "octo-org/widgets",
            authorLogin: "octocat",
            isDraft: false,
            createdAt: date("2026-12-01T09:30:00Z"),
            updatedAt: date("2026-12-08T17:45:12Z"),
            ciStatus: .success,
            reviewState: .approved
        ))
        #expect(prs[1].isDraft)
        #expect(prs[1].repository == "octo-org/gadgets")
        #expect(prs[1].authorLogin == "hubot")
        #expect(prs[1].ciStatus == .failure)
        #expect(prs[1].reviewState == .changesRequested)
        #expect(prs[2].ciStatus == .pending)
        #expect(prs[2].reviewState == .reviewRequired)
    }

    @Test func skipsNonPullRequestNodes() async throws {
        let prs = try GitHubClient.decode(try Fixture.data("search_full")).pullRequests
        // The fixture has five nodes; one is an Issue.
        #expect(prs.map(\.number) == [101, 7, 3, 42])
    }

    @Test func pullRequestWithNoChecks() throws {
        let pr = try #require(try GitHubClient.decode(try Fixture.data("search_full")).pullRequests.last)
        #expect(pr.number == 42)
        #expect(pr.ciStatus == .none)
        #expect(pr.reviewState == .none)
        #expect(pr.authorLogin == "ghost")
    }

    @Test func pullRequestWithNoCommits() throws {
        let json = """
            {"data":{"search":{"nodes":[{"__typename":"PullRequest","id":"PR_1","number":1,"title":"T",
            "url":"https://github.com/a/b/pull/1","isDraft":false,"createdAt":"2026-12-01T00:00:00Z",
            "updatedAt":"2026-12-01T00:00:00Z","reviewDecision":null,"repository":{"nameWithOwner":"a/b"},
            "author":{"login":"a"},"commits":{"nodes":[]}}]}}}
            """
        let prs = try GitHubClient.decode(Data(json.utf8)).pullRequests
        #expect(prs.first?.ciStatus == CIStatus.none)
    }

    @Test func emptyResults() async throws {
        let transport = try StubTransport(fixture: "search_empty")
        let results = try await GitHubClient(token: token, transport: transport).fetch(.reviewRequested)
        #expect(results.pullRequests.isEmpty)
        #expect(!results.isPartial)
    }

    /// GitHub sends `data` and `errors` together when it can't read some
    /// results, such as a PR in an org with SAML SSO the token isn't
    /// authorized for. The readable PRs come back; the error is kept.
    @Test func partialResponseKeepsReadablePullRequests() async throws {
        let transport = try StubTransport(fixture: "search_partial")
        let results = try await GitHubClient(token: token, transport: transport).fetch(.authored)

        #expect(results.pullRequests.map(\.number) == [12])
        #expect(results.pullRequests.first?.repository == "open-org/tools")
        #expect(results.pullRequests.first?.ciStatus == .success)
        #expect(results.isPartial)
        #expect(results.partialErrors == [PartialError(
            type: "FORBIDDEN",
            message: "Resource protected by organization SAML enforcement. "
                + "You must grant your Personal Access token access to this organization."
        )])
    }

    @Test func nodeCountIncludesNullAndNonPullRequestNodes() throws {
        // search_full: four pull requests and an issue.
        #expect(try GitHubClient.decode(try Fixture.data("search_full")).nodeCount == 5)
        // search_partial: a null node, a pull request and an issue.
        let partial = try GitHubClient.decode(try Fixture.data("search_partial"))
        #expect(partial.pullRequests.count == 1)
        #expect(partial.nodeCount == 3)
    }

    @Test func errorsWithNullSearchAreGraphQLError() throws {
        let json = #"{"data":{"search":null},"errors":[{"type":"FORBIDDEN","message":"No access."}]}"#
        #expect(throws: GitHubError.graphQL(messages: ["No access."])) {
            try GitHubClient.decode(Data(json.utf8))
        }
    }
}

// MARK: - Mappings

struct StatusMappingTests {
    @Test(arguments: [
        ("SUCCESS", CIStatus.success),
        ("FAILURE", .failure),
        ("ERROR", .failure),
        ("PENDING", .pending),
        ("EXPECTED", .pending),
        ("SOMETHING_NEW", .none),
    ] as [(String, CIStatus)])
    func ciStatus(rollupState: String, expected: CIStatus) {
        #expect(CIStatus(rollupState: rollupState) == expected)
    }

    @Test func noRollupIsNone() {
        #expect(CIStatus(rollupState: nil) == .none)
    }

    @Test(arguments: [
        ("APPROVED", ReviewState.approved),
        ("CHANGES_REQUESTED", .changesRequested),
        ("REVIEW_REQUIRED", .reviewRequired),
        ("SOMETHING_NEW", .none),
    ] as [(String, ReviewState)])
    func reviewState(decision: String, expected: ReviewState) {
        #expect(ReviewState(reviewDecision: decision) == expected)
    }

    @Test func noReviewDecisionIsNone() {
        #expect(ReviewState(reviewDecision: nil) == .none)
    }
}

// MARK: - Request

struct GitHubClientRequestTests {
    @Test func sendsOneSearchQuery() async throws {
        let transport = try StubTransport(fixture: "search_empty")
        _ = try await GitHubClient(token: token, transport: transport).fetch(.reviewRequested)

        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url == GitHubClient.defaultEndpoint)

        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let query = try #require(json["query"] as? String)
        #expect(query.contains("search(query: $searchQuery, type: ISSUE, first: $first)"))
        #expect(query.contains("statusCheckRollup"))
        #expect(query.contains("reviewDecision"))
        let variables = try #require(json["variables"] as? [String: Any])
        #expect(variables["searchQuery"] as? String == "is:pr is:open review-requested:@me archived:false")
        #expect(variables["first"] as? Int == 50)
    }

    @Test func tokenIsSentOnlyInAuthorizationHeader() async throws {
        let transport = try StubTransport(fixture: "search_empty")
        _ = try await GitHubClient(token: token, transport: transport).fetch(.authored)

        let request = try #require(await transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "bearer \(token)")
        let otherHeaders = (request.allHTTPHeaderFields ?? [:]).filter { $0.key != "Authorization" }
        #expect(!otherHeaders.values.contains { $0.contains(token) })
        #expect(!(request.url?.absoluteString.contains(token) ?? false))
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(!body.contains(token))
    }

    @Test func clientDescriptionHidesToken() {
        let client = GitHubClient(token: token, transport: StubTransport(.failure(URLError(.notConnectedToInternet))))
        #expect(!String(describing: client).contains(token))
        #expect(!String(reflecting: client).contains(token))
        var dumped = ""
        dump(client, to: &dumped)
        #expect(!dumped.contains(token))
    }

    @Test func sectionDefinitions() {
        #expect(PullRequestSection.authored.searchQuery == "is:pr is:open author:@me archived:false")
        #expect(PullRequestSection.reviewRequested.searchQuery == "is:pr is:open review-requested:@me archived:false")
        #expect(PullRequestSection.all == [.authored, .reviewRequested])
    }
}

// MARK: - Errors

struct GitHubClientErrorTests {
    @Test func unauthorized() async throws {
        let error = await fetchError(try StubTransport(status: 401, fixture: "unauthorized"))
        #expect(error == .unauthorized)
    }

    @Test func rateLimitedPrimary403() async throws {
        let transport = try StubTransport(
            status: 403,
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1796001800"],
            fixture: "unauthorized"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: Date(timeIntervalSince1970: 1_796_001_800)))
    }

    @Test func rateLimitedSecondary403() async throws {
        let transport = try StubTransport(status: 403, headers: ["Retry-After": "60"], fixture: "unauthorized")
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    /// A secondary rate limit may come with no `retry-after` and with
    /// `x-ratelimit-remaining` above 0; only the message says so. The
    /// `x-ratelimit-reset` header is then the primary window's reset, about
    /// an hour away, so the wait is GitHub's documented minimum of a minute.
    @Test func rateLimitedSecondary403WithoutRetryAfter() async throws {
        let transport = try StubTransport(
            status: 403,
            headers: ["X-RateLimit-Remaining": "4990", "X-RateLimit-Reset": "1796001800"],
            fixture: "secondary_rate_limit"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    @Test func retryAfterBeatsResetHeader() async throws {
        let transport = try StubTransport(
            status: 403,
            headers: ["Retry-After": "120", "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1796001800"],
            fixture: "secondary_rate_limit"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(120)))
    }

    @Test func rateLimited429WithRemainingAboveZeroWaitsAMinute() async throws {
        let transport = try StubTransport(
            status: 429,
            headers: ["x-ratelimit-remaining": "4990", "x-ratelimit-reset": "1796001800"],
            fixture: "unauthorized"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    @Test func rateLimited429WithRemainingZeroUsesResetHeader() async throws {
        let transport = try StubTransport(
            status: 429,
            headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1796001800"],
            fixture: "unauthorized"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: Date(timeIntervalSince1970: 1_796_001_800)))
    }

    @Test func rateLimited429WithRemainingZeroAndNoResetWaitsAMinute() async throws {
        let transport = try StubTransport(status: 429, headers: ["x-ratelimit-remaining": "0"], fixture: "unauthorized")
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    @Test func forbiddenWithoutRateLimitHeadersIsNotRateLimited() async throws {
        let transport = try StubTransport(status: 403, headers: ["X-RateLimit-Remaining": "4999"], fixture: "unauthorized")
        let error = await fetchError(transport)
        #expect(error == .httpStatus(403))
    }

    @Test func rateLimitedGraphQLError() async throws {
        let error = await fetchError(try StubTransport(fixture: "graphql_rate_limited"))
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    /// The reset header is the primary window's unless remaining is 0.
    @Test func rateLimitedGraphQLErrorWithRemainingAboveZeroWaitsAMinute() async throws {
        let transport = try StubTransport(
            headers: ["X-RateLimit-Remaining": "4990", "X-RateLimit-Reset": "1796001800"],
            fixture: "graphql_rate_limited"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    /// GitHub documents that a secondary limit can answer HTTP 200 with an
    /// `errors` entry that has no `type`.
    @Test func secondaryLimitOn200ErrorsMessage() async throws {
        let transport = try StubTransport(
            headers: ["Retry-After": "90"], fixture: "graphql_secondary_rate_limit_errors"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(90)))
    }

    @Test func secondaryLimitOn200ErrorsMessageWithoutHeadersWaitsAMinute() async throws {
        let error = await fetchError(try StubTransport(fixture: "graphql_secondary_rate_limit_errors"))
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    /// GitHub documents that a secondary limit can answer HTTP 200 with a
    /// REST-style body: a top-level `message`.
    @Test func secondaryLimitOn200TopLevelMessage() async throws {
        let transport = try StubTransport(
            headers: ["X-RateLimit-Remaining": "4990", "X-RateLimit-Reset": "1796001800"],
            fixture: "secondary_rate_limit"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    @Test func secondaryLimitOn200TopLevelMessageWithRemainingZeroUsesResetHeader() async throws {
        let transport = try StubTransport(
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1796001800"],
            fixture: "secondary_rate_limit"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: Date(timeIntervalSince1970: 1_796_001_800)))
    }

    /// A 200 that has `data.search` is a result, even if an error mentions
    /// a rate limit.
    @Test func rateLimitMessageWithSearchDataKeepsResults() async throws {
        let transport = try StubTransport(fixture: "partial_with_rate_limit_message")
        let results = try await GitHubClient(token: token, transport: transport, now: { now }).fetch(.authored)
        #expect(results.pullRequests.isEmpty)
        #expect(results.partialErrors.map(\.message) == ["You have exceeded a secondary rate limit on one field."])
    }

    @Test func topLevelMessageWithoutRateLimitIsDecodingFailure() async throws {
        let transport = StubTransport(.response(status: 200, headers: [:], body: Data(#"{"message":"Bad things."}"#.utf8)))
        let error = await fetchError(transport)
        guard case .decoding? = error else {
            Issue.record("Expected decoding, got \(String(describing: error))")
            return
        }
    }

    // MARK: Unusable header values

    /// `retry-after` values that aren't finite and non-negative are ignored,
    /// so the wait is one minute.
    @Test(arguments: ["-30", "nan", "inf", "-inf", "abc", "0"])
    func unusableRetryAfterWaitsAMinute(value: String) async throws {
        let transport = try StubTransport(status: 403, headers: ["Retry-After": value], fixture: "secondary_rate_limit")
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    /// `retry-after` is honoured as sent, up to a 24-hour sanity cap.
    @Test(arguments: ["1e12", "86401", "172800"])
    func hugeRetryAfterIsCappedAtADay(value: String) async throws {
        let transport = try StubTransport(status: 403, headers: ["Retry-After": value], fixture: "secondary_rate_limit")
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(86400)))
    }

    @Test(arguments: [("3601", 3601.0), ("7200", 7200.0), ("86400", 86400.0)])
    func retryAfterBeyondAnHourIsHonoured(value: String, seconds: Double) async throws {
        let transport = try StubTransport(status: 403, headers: ["Retry-After": value], fixture: "secondary_rate_limit")
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(seconds)))
    }

    /// `x-ratelimit-reset` is the primary window, so it is clamped to an hour.
    @Test func resetBeyondAnHourIsClampedToAnHour() async throws {
        let transport = try StubTransport(
            status: 403,
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(Int(now.timeIntervalSince1970) + 7200)"],
            fixture: "unauthorized"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(3600)))
    }

    @Test func retryAfterOfAnHourIsKept() async throws {
        let transport = try StubTransport(status: 403, headers: ["Retry-After": "3600"], fixture: "secondary_rate_limit")
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(3600)))
    }

    /// A reset in the past (clock skew) or equal to now waits a minute.
    @Test(arguments: ["1795999000", "1796000000"])
    func resetNotAfterNowWaitsAMinute(value: String) async throws {
        let transport = try StubTransport(
            status: 403,
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": value],
            fixture: "unauthorized"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    @Test(arguments: ["-5", "nan", "inf", "junk"])
    func unusableResetWaitsAMinute(value: String) async throws {
        let transport = try StubTransport(
            status: 403,
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": value],
            fixture: "unauthorized"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    @Test func hugeResetIsClampedToAnHour() async throws {
        let transport = try StubTransport(
            status: 403,
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1e12"],
            fixture: "unauthorized"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(3600)))
    }

    /// The same rules apply on the HTTP 200 path.
    @Test func negativeRetryAfterOn200WaitsAMinute() async throws {
        let transport = try StubTransport(headers: ["Retry-After": "-30"], fixture: "graphql_rate_limited")
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    // MARK: Primary limit on HTTP 200

    /// GitHub documents a primary limit as HTTP 200 with
    /// `x-ratelimit-remaining: 0`; the message needn't say "rate limit".
    @Test func primaryLimitOn200WithUnrelatedMessage() async throws {
        let transport = try StubTransport(
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1796001800"],
            fixture: "graphql_api_limit_reached"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: Date(timeIntervalSince1970: 1_796_001_800)))
    }

    @Test func primaryLimitOn200WithTopLevelMessageOnly() async throws {
        let body = Data(#"{"message":"API limit reached for this token"}"#.utf8)
        let transport = StubTransport(.response(status: 200, headers: ["X-RateLimit-Remaining": "0"], body: body))
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: now.addingTimeInterval(60)))
    }

    /// With requests left, the same body is an ordinary GraphQL error.
    @Test func unrelatedMessageWithRemainingAboveZeroIsGraphQLError() async throws {
        let transport = try StubTransport(
            headers: ["X-RateLimit-Remaining": "4990"], fixture: "graphql_api_limit_reached"
        )
        let error = await fetchError(transport)
        #expect(error == .graphQL(messages: ["API limit reached for this token"]))
    }

    /// Results win over the header, as with a rate-limit message.
    @Test func remainingZeroWithSearchDataKeepsResults() async throws {
        let transport = try StubTransport(headers: ["X-RateLimit-Remaining": "0"], fixture: "search_empty")
        let results = try await GitHubClient(token: token, transport: transport, now: { now }).fetch(.authored)
        #expect(results.pullRequests.isEmpty)
    }

    @Test func rateLimitedGraphQLErrorUsesResetHeader() async throws {
        let transport = try StubTransport(
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1796001800"],
            fixture: "graphql_rate_limited"
        )
        let error = await fetchError(transport)
        #expect(error == .rateLimited(resetAt: Date(timeIntervalSince1970: 1_796_001_800)))
    }

    @Test func graphQLErrors() async throws {
        let error = await fetchError(try StubTransport(fixture: "graphql_error"))
        #expect(error == .graphQL(messages: [
            "Something went wrong while executing your query.",
            "A second problem.",
        ]))
    }

    @Test func serverError() async throws {
        let error = await fetchError(try StubTransport(status: 502, fixture: "search_empty"))
        #expect(error == .httpStatus(502))
    }

    @Test func transportFailure() async {
        let error = await fetchError(StubTransport(.failure(URLError(.notConnectedToInternet))))
        guard case .transport? = error else {
            Issue.record("Expected transport, got \(String(describing: error))")
            return
        }
    }

    @Test func decodingFailure() async throws {
        let error = await fetchError(try StubTransport(fixture: "malformed"))
        guard case .decoding? = error else {
            Issue.record("Expected decoding, got \(String(describing: error))")
            return
        }
    }

    @Test func nonJSONBodyIsDecodingFailure() async {
        let error = await fetchError(StubTransport(.response(status: 200, headers: [:], body: Data("<html>".utf8))))
        guard case .decoding? = error else {
            Issue.record("Expected decoding, got \(String(describing: error))")
            return
        }
    }

    @Test func noErrorDescriptionContainsToken() async throws {
        let transports: [StubTransport] = [
            try StubTransport(status: 401, fixture: "unauthorized"),
            try StubTransport(status: 403, headers: ["Retry-After": "60"], fixture: "unauthorized"),
            try StubTransport(status: 403, fixture: "secondary_rate_limit"),
            try StubTransport(fixture: "graphql_rate_limited"),
            try StubTransport(fixture: "graphql_error"),
            try StubTransport(status: 500, fixture: "search_empty"),
            StubTransport(.failure(URLError(.timedOut))),
            try StubTransport(fixture: "malformed"),
        ]
        for transport in transports {
            let error = try #require(await fetchError(transport))
            #expect(!String(describing: error).contains(token))
            #expect(!String(reflecting: error).contains(token))
            #expect(!error.localizedDescription.contains(token))
            #expect(!(error.errorDescription ?? "").isEmpty)
        }
    }
}
