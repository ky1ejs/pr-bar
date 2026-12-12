import Foundation
import Testing
@testable import PRBar

// MARK: - Helpers

/// Answers requests in order from a script, then repeats the last reply,
/// and records every request. No test touches the network.
private actor ScriptedTransport: HTTPTransport {
    enum Reply {
        case response(status: Int, body: Data)
        case failure(any Error)

        static func fixture(_ name: String, status: Int = 200) throws -> Reply {
            .response(status: status, body: try Fixture.data(name))
        }

        static func json(_ text: String, status: Int = 200) -> Reply {
            .response(status: status, body: Data(text.utf8))
        }

        static var offline: Reply { .failure(URLError(.notConnectedToInternet)) }
    }

    private var script: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ script: [Reply]) {
        precondition(!script.isEmpty)
        self.script = script
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let reply = script.count > 1 ? script.removeFirst() : script[0]
        switch reply {
        case let .response(status, body):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json; charset=utf-8"]
            )!
            return (body, response)
        case let .failure(error):
            throw error
        }
    }

    /// The token requests sent, after the device code request.
    var polls: [URLRequest] {
        requests.filter { $0.url == DeviceFlow.accessTokenURL }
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

/// The values in the fixtures that must never be shown.
private let fixtureAccessToken = "gho_16C7e42F292c6912E7710c838347Ae178B4a"
private let fixtureDeviceCode = "3584d83530557fdd1f46af8289938c8ef79f9dc5"
private let fixtureUserCode = "WDJB-MJHT"

private func capture<T>(_ body: () async throws(DeviceFlowError) -> T) async -> Result<T, DeviceFlowError> {
    do {
        return .success(try await body())
    } catch {
        return .failure(error)
    }
}

private func formFields(_ request: URLRequest) -> [String: String] {
    let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    var fields: [String: String] = [:]
    for pair in body.split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map {
            String($0).removingPercentEncoding ?? String($0)
        }
        fields[parts[0]] = parts.count > 1 ? parts[1] : ""
    }
    return fields
}

/// One call to `pollForToken` running in its own task.
private final class PollRun: @unchecked Sendable {
    private let lock = NSLock()
    private var _result: Result<AccessGrant, DeviceFlowError>?
    /// Becomes 1 when the call returns.
    let finished = Counter()
    private(set) var task: Task<Void, Never>!

    var result: Result<AccessGrant, DeviceFlowError>? { lock.withLock { _result } }

    init(_ flow: DeviceFlow, _ authorization: DeviceAuthorization) {
        task = Task { [self] in
            let result = await capture { () async throws(DeviceFlowError) in
                try await flow.pollForToken(authorization)
            }
            lock.withLock { _result = result }
            finished.set(1)
        }
    }
}

/// A flow on a manual clock with a scripted transport.
private struct Harness {
    let clock = ManualClock()
    let transport: ScriptedTransport
    let flow: DeviceFlow
    let start: Date

    init(_ script: [ScriptedTransport.Reply]) {
        transport = ScriptedTransport(script)
        let clock = self.clock
        start = clock.now
        flow = DeviceFlow(transport: transport, now: { clock.now }, sleep: { try await clock.sleep($0) })
    }

    init(polls: [ScriptedTransport.Reply]) throws {
        self.init([try .fixture("device_code")] + polls)
    }

    /// Requests a code, then polls, firing each wait until the call returns.
    /// `beforeWait(n)` runs before the nth wait is fired, to move the clock.
    /// After `maxWaits` waits it cancels the call, so a flow that never ends
    /// fails its test instead of hanging it. Returns the result and how many
    /// waits were fired.
    func run(
        maxWaits: Int = 20,
        beforeWait: (Int) -> Void = { _ in }
    ) async throws -> (result: Result<AccessGrant, DeviceFlowError>, waits: Int) {
        let authorization = try await flow.requestCode()
        let run = PollRun(flow, authorization)
        var waits = 0
        while true {
            if await nextEvent(run) == .finished {
                return (try #require(run.result), waits)
            }
            waits += 1
            if waits > maxWaits {
                run.task.cancel()
                await run.finished.waitUntil(1)
                return (try #require(run.result), waits - 1)
            }
            beforeWait(waits)
            clock.fire()
        }
    }

    private enum Event { case sleeping, finished }

    /// Waits, with no timer, until the call is waiting between polls or has
    /// returned.
    private func nextEvent(_ run: PollRun) async -> Event {
        let clock = self.clock
        return await withTaskGroup(of: Event.self) { group in
            group.addTask {
                await run.finished.waitUntil(1)
                return .finished
            }
            group.addTask {
                await clock.waitUntilSleeping(1)
                return .sleeping
            }
            let first = await group.next()!
            group.cancelAll()
            return first
        }
    }
}

// MARK: - Requesting a code

/// A regression that stops a test's flow fails it within the limit rather
/// than hanging the run.
@Suite(.timeLimit(.minutes(1)))
struct DeviceFlowCodeTests {
    @Test func constantsLiveInOnePlace() {
        #expect(OAuthApp.clientID == "Ov23lix199E5m1PoUJNH")
        #expect(OAuthApp.scope == "repo")
    }

    @Test func requestsACodeAsGitHubDocuments() async throws {
        let harness = try Harness(polls: [try .fixture("access_token")])
        _ = try await harness.flow.requestCode()

        let request = try #require(await harness.transport.requests.first)
        #expect(request.url?.absoluteString == "https://github.com/login/device/code")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(formFields(request) == ["client_id": "Ov23lix199E5m1PoUJNH", "scope": "repo"])
    }

    @Test func exposesWhatTheUINeeds() async throws {
        let harness = try Harness(polls: [try .fixture("access_token")])
        let authorization = try await harness.flow.requestCode()

        #expect(authorization.userCode == fixtureUserCode)
        #expect(authorization.verificationURL == URL(string: "https://github.com/login/device"))
        #expect(authorization.expiresAt == harness.start.addingTimeInterval(900))
        #expect(authorization.interval == .seconds(5))
    }

    @Test func missingIntervalUsesTheDefault() async throws {
        // RFC 8628 makes `interval` optional; without it the flow waits 5
        // seconds instead of failing to decode the response.
        let device = #"{"device_code":"dc","user_code":"AAAA-BBBB","verification_uri":"https://github.com/login/device","expires_in":900}"#
        let harness = Harness([.json(device), try .fixture("access_token")])
        let (result, waits) = try await harness.run()

        #expect(result.success?.accessToken == fixtureAccessToken)
        #expect(waits == 1)
        #expect(harness.clock.requested == [DeviceFlow.defaultInterval])
        #expect(DeviceFlow.defaultInterval == .seconds(5))
    }

    @Test(arguments: [
        "file:///System/Applications/Calculator.app",
        "http://github.com/login/device",
        "https://evil.example/login/device",
        "x-apple.systempreferences:com.apple.preference.security",
        "https://github.com@evil.example/login/device",
        "https://gist.github.com/login/device",
        "https://github.com.evil.example/login/device",
        "https://user@github.com/login/device",
        "https://github.com:8443/login/device",
    ])
    func verificationPageOffGitHubEndsTheRequest(url: String) async throws {
        #expect(!DeviceFlow.isGitHubVerificationURL(try #require(URL(string: url))))
        let device = #"{"device_code":"dc","user_code":"AAAA-BBBB","verification_uri":"\#(url)","expires_in":900,"interval":5}"#
        let harness = Harness([.json(device)])
        let result = await capture { () async throws(DeviceFlowError) in try await harness.flow.requestCode() }
        #expect(result.failure == .untrustedVerificationURL)
    }

    @Test(arguments: ["https://github.com/login/device", "https://GitHub.com/login/device", "https://github.com:443/login/device"])
    func verificationPageOnGitHubIsAccepted(url: String) throws {
        #expect(DeviceFlow.isGitHubVerificationURL(try #require(URL(string: url))))
    }

    @Test func transportFailureEndsTheRequest() async {
        let harness = Harness([.offline])
        let result = await capture { () async throws(DeviceFlowError) in try await harness.flow.requestCode() }
        guard case .failure(.transport) = result else {
            Issue.record("Expected a transport error, got \(result)")
            return
        }
    }

    @Test func nonSuccessStatusEndsTheRequest() async {
        let harness = Harness([.json("<html>Bad gateway</html>", status: 502)])
        let result = await capture { () async throws(DeviceFlowError) in try await harness.flow.requestCode() }
        #expect(result.failure == .httpStatus(502))
    }

    @Test func undecodableBodyEndsTheRequest() async {
        let harness = Harness([.json(#"{"device_code": "abc", "user_code": 7}"#)])
        let result = await capture { () async throws(DeviceFlowError) in try await harness.flow.requestCode() }
        guard case .failure(.decoding) = result else {
            Issue.record("Expected a decoding error, got \(result)")
            return
        }
    }

    @Test func errorWithHTTP200EndsTheRequest() async {
        let harness = Harness([.json(#"{"error": "device_flow_disabled"}"#)])
        let result = await capture { () async throws(DeviceFlowError) in try await harness.flow.requestCode() }
        #expect(result.failure == .deviceFlowDisabled)
    }

    @Test func errorWithNonSuccessStatusEndsTheRequest() async {
        let harness = Harness([.json(#"{"error": "incorrect_client_credentials"}"#, status: 401)])
        let result = await capture { () async throws(DeviceFlowError) in try await harness.flow.requestCode() }
        #expect(result.failure == .incorrectClientCredentials)
    }
}

// MARK: - Polling

@Suite(.timeLimit(.minutes(1)))
struct DeviceFlowPollingTests {
    @Test func pollsAsGitHubDocumentsAndReturnsTheToken() async throws {
        let harness = try Harness(polls: [try .fixture("access_token")])
        let (result, waits) = try await harness.run()

        let grant = try result.get()
        #expect(grant.accessToken == fixtureAccessToken)
        #expect(waits == 1)

        let polls = await harness.transport.polls
        #expect(polls.count == 1)
        let poll = try #require(polls.first)
        #expect(poll.url?.absoluteString == "https://github.com/login/oauth/access_token")
        #expect(poll.httpMethod == "POST")
        #expect(poll.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(poll.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(formFields(poll) == [
            "client_id": "Ov23lix199E5m1PoUJNH",
            "device_code": fixtureDeviceCode,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
        ])
    }

    @Test func waitsTheReturnedIntervalBeforeEachPoll() async throws {
        let device = #"{"device_code":"dc","user_code":"AAAA-BBBB","verification_uri":"https://github.com/login/device","expires_in":900,"interval":7}"#
        let harness = Harness([
            .json(device),
            try .fixture("token_authorization_pending"),
            try .fixture("token_authorization_pending"),
            try .fixture("access_token"),
        ])
        let (result, waits) = try await harness.run()

        #expect(result.success != nil)
        #expect(waits == 3)
        #expect(harness.clock.requested == [.seconds(7), .seconds(7), .seconds(7)])
        // No poll before the first wait ends.
        #expect(await harness.transport.polls.count == 3)
    }

    @Test func authorizationPendingKeepsPolling() async throws {
        let harness = try Harness(polls: Array(repeating: try .fixture("token_authorization_pending"), count: 4)
            + [try .fixture("access_token")])
        let (result, waits) = try await harness.run()

        #expect(result.success?.accessToken == fixtureAccessToken)
        #expect(waits == 5)
        #expect(await harness.transport.polls.count == 5)
    }

    @Test func slowDownUsesTheIntervalGitHubReturns() async throws {
        // token_slow_down.json returns "interval": 10, which is also 5 more
        // than before; the second slow_down returns 30, which isn't.
        let harness = try Harness(polls: [
            try .fixture("token_slow_down"),
            try .fixture("token_authorization_pending"),
            .json(#"{"error":"slow_down","interval":30}"#),
            try .fixture("token_authorization_pending"),
            try .fixture("access_token"),
        ])
        let (result, _) = try await harness.run()

        #expect(result.success != nil)
        #expect(harness.clock.requested == [.seconds(5), .seconds(10), .seconds(10), .seconds(30), .seconds(30)])
    }

    @Test func slowDownWithNoIntervalAddsFiveSeconds() async throws {
        let harness = try Harness(polls: [
            try .fixture("token_slow_down_no_interval"),
            try .fixture("token_authorization_pending"),
            try .fixture("token_slow_down_no_interval"),
            try .fixture("access_token"),
        ])
        let (result, _) = try await harness.run()

        #expect(result.success != nil)
        #expect(harness.clock.requested == [.seconds(5), .seconds(10), .seconds(10), .seconds(15)])
    }

    @Test func grantedScopesAreExposed() async throws {
        let harness = try Harness(polls: [try .fixture("access_token")])
        let grant = try await harness.run().result.get()

        #expect(grant.scopes == ["repo", "read:org"])
        #expect(grant.grants("repo"))
        #expect(grant.grantsRequestedScope)
    }

    /// PR Bar's OAuth App answers a sign-in with an expiring token: GitHub
    /// rejected one 8 hours after it was granted (Dec 12, 2026).
    @Test func expiringSignInKeepsItsRefreshTokenAndScope() async throws {
        let harness = try Harness(polls: [.json(#"{"access_token":"gho_x","expires_in":28800,"refresh_token":"ghr_x","refresh_token_expires_in":15897600,"scope":"repo","token_type":"bearer"}"#)])
        let grant = try await harness.run().result.get()

        #expect(grant.refreshToken == "ghr_x")
        #expect(grant.expiresAt != nil)
        #expect(grant.refreshTokenExpiresAt != nil)
        #expect(grant.grantsRequestedScope)
        #expect(Credential(grant: grant).isRenewable)
    }

    @Test(arguments: [
        ("public_repo", ["public_repo"]),
        ("", []),
        ("read:org, gist", ["read:org", "gist"]),
    ])
    func grantWithLessThanRepoIsVisible(scope: String, expected: [String]) async throws {
        let harness = try Harness(polls: [.json(#"{"access_token":"gho_x","token_type":"bearer","scope":"\#(scope)"}"#)])
        let grant = try await harness.run().result.get()

        #expect(grant.scopes == expected)
        #expect(!grant.grantsRequestedScope)
    }

    @Test(arguments: [
        ("expired_token", DeviceFlowError.expiredToken),
        ("access_denied", .accessDenied),
        ("device_flow_disabled", .deviceFlowDisabled),
        ("incorrect_client_credentials", .incorrectClientCredentials),
        ("incorrect_device_code", .incorrectDeviceCode),
        ("unsupported_grant_type", .unsupportedGrantType),
        ("something_new", .unexpectedError(code: "something_new")),
    ])
    func finalErrorEndsTheFlow(code: String, expected: DeviceFlowError) async throws {
        // A token follows, so a flow that kept polling would get it.
        let harness = try Harness(polls: [
            .json(#"{"error":"\#(code)","error_description":"d","error_uri":"https://docs.github.com"}"#),
            try .fixture("access_token"),
        ])
        let (result, waits) = try await harness.run()

        #expect(result.failure == expected)
        #expect(waits == 1)
        #expect(await harness.transport.polls.count == 1)
    }

    @Test func finalErrorFromFixture() async throws {
        let harness = try Harness(polls: [try .fixture("token_access_denied"), try .fixture("access_token")])
        #expect(try await harness.run().result.failure == .accessDenied)
    }

    @Test func errorWithNonSuccessStatusIsReadToo() async throws {
        let harness = try Harness(polls: [
            .json(#"{"error":"authorization_pending"}"#, status: 400),
            .json(#"{"error":"access_denied"}"#, status: 400),
            try .fixture("access_token"),
        ])
        let (result, waits) = try await harness.run()

        #expect(result.failure == .accessDenied)
        #expect(waits == 2)
    }

    @Test(arguments: [400, 401, 403, 404, 422])
    func clientErrorStatusEndsTheFlow(status: Int) async throws {
        let harness = try Harness(polls: [.json("<html>Nope</html>", status: status), try .fixture("access_token")])
        let (result, waits) = try await harness.run()

        #expect(result.failure == .httpStatus(status))
        #expect(waits == 1)
    }

    @Test(arguments: [
        (500, "<html>Server error</html>"),
        (502, "<html>Bad gateway</html>"),
        (503, ""),
        (504, "{}"),
        (429, ""),
        (429, #"{"message":"API rate limit exceeded"}"#),
    ])
    func serverErrorKeepsPolling(status: Int, body: String) async throws {
        // Like a poll that got no response: wait the same interval, poll again.
        let harness = try Harness(polls: [.json(body, status: status), .json(body, status: status), try .fixture("access_token")])
        let (result, waits) = try await harness.run()

        #expect(result.success?.accessToken == fixtureAccessToken)
        #expect(waits == 3)
        #expect(harness.clock.requested == [.seconds(5), .seconds(5), .seconds(5)])
        #expect(await harness.transport.polls.count == 3)
    }

    @Test func serverErrorKeepsPollingUntilExpiry() async throws {
        // The token at the end would arrive if expiry didn't stop the flow.
        let harness = try Harness(polls: [
            .json("", status: 503), .json("", status: 429), try .fixture("access_token"),
        ])
        let start = harness.clock.now
        let (result, waits) = try await harness.run { wait in
            harness.clock.now = start.addingTimeInterval(wait < 3 ? 600 : 900)
        }

        #expect(result.failure == .codeExpired)
        #expect(waits == 3)
        #expect(await harness.transport.polls.count == 2)
    }

    @Test func serverErrorWithAnOAuthErrorIsReadAsThatError() async throws {
        let harness = try Harness(polls: [
            .json(#"{"error":"authorization_pending"}"#, status: 503),
            .json(#"{"error":"access_denied"}"#, status: 500),
            try .fixture("access_token"),
        ])
        let (result, waits) = try await harness.run()

        #expect(result.failure == .accessDenied)
        #expect(waits == 2)
    }

    @Test func undecodableBodyEndsTheFlow() async throws {
        let harness = try Harness(polls: [.json(#"{"token_type":"bearer"}"#), try .fixture("access_token")])
        let (result, waits) = try await harness.run()

        guard case .failure(.decoding) = result else {
            Issue.record("Expected a decoding error, got \(result)")
            return
        }
        #expect(waits == 1)
    }

    @Test func transientTransportFailureKeepsPolling() async throws {
        let harness = try Harness(polls: [.offline, .offline, try .fixture("access_token")])
        let (result, waits) = try await harness.run()

        #expect(result.success?.accessToken == fixtureAccessToken)
        #expect(waits == 3)
        #expect(harness.clock.requested == [.seconds(5), .seconds(5), .seconds(5)])
    }

    @Test func transportFailureKeepsPollingUntilExpiry() async throws {
        // The token at the end would arrive if expiry didn't stop the flow.
        let harness = try Harness(polls: [.offline, .offline, try .fixture("access_token")])
        let start = harness.clock.now
        let (result, waits) = try await harness.run { wait in
            harness.clock.now = start.addingTimeInterval(wait < 3 ? 600 : 900)
        }

        #expect(result.failure == .codeExpired)
        #expect(waits == 3)
        #expect(await harness.transport.polls.count == 2)
    }

    @Test func endsWhenTheCodeExpires() async throws {
        let harness = try Harness(polls: [try .fixture("token_authorization_pending"), try .fixture("access_token")])
        let start = harness.clock.now
        let (result, waits) = try await harness.run { wait in
            // A second before expiry it still polls; at expiry it stops.
            harness.clock.now = start.addingTimeInterval(wait == 1 ? 899 : 900)
        }

        #expect(result.failure == .codeExpired)
        #expect(waits == 2)
        #expect(await harness.transport.polls.count == 1)
    }

    @Test func cancellingMidWaitStopsAtOnce() async throws {
        let harness = try Harness(polls: [try .fixture("access_token")])
        let authorization = try await harness.flow.requestCode()
        let run = PollRun(harness.flow, authorization)

        await harness.clock.waitUntilSleeping(1)
        run.task.cancel()
        // The manual clock's sleep ignores cancellation, so this returns only
        // because the flow stops waiting on its own.
        await run.finished.waitUntil(1)

        #expect(run.result?.failure == .cancelled)
        // Firing the abandoned wait sends nothing.
        harness.clock.fire()
        await Task.yield()
        #expect(await harness.transport.polls.isEmpty)
    }

    @Test func cancellingBeforePollingSendsNothing() async throws {
        let harness = try Harness(polls: [try .fixture("access_token")])
        let authorization = try await harness.flow.requestCode()
        let flow = harness.flow

        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await capture { () async throws(DeviceFlowError) in try await flow.pollForToken(authorization) }
        }.value

        #expect(result.failure == .cancelled)
        #expect(harness.clock.sleeperCount == 0)
        #expect(await harness.transport.polls.isEmpty)
    }
}

// MARK: - Refreshing an expiring token

struct DeviceFlowRefreshTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func refresh(_ reply: ScriptedTransport.Reply) async -> (Result<AccessGrant, TokenRefreshError>, ScriptedTransport) {
        let transport = ScriptedTransport([reply])
        let now = self.now
        let flow = DeviceFlow(transport: transport, now: { now })
        do throws(TokenRefreshError) {
            return (.success(try await flow.refresh(refreshToken: "ghr_old")), transport)
        } catch {
            return (.failure(error), transport)
        }
    }

    @Test func sendsTheRefreshTokenAsGitHubDocuments() async throws {
        let body = #"{"access_token": "ghu_new", "expires_in": 28800, "refresh_token": "ghr_new", "refresh_token_expires_in": 15897600, "scope": "repo", "token_type": "bearer"}"#
        let (result, transport) = await refresh(.json(body))

        let request = try #require(await transport.requests.first)
        #expect(request.url == DeviceFlow.accessTokenURL)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(formFields(request) == [
            "client_id": OAuthApp.clientID,
            "grant_type": "refresh_token",
            "refresh_token": "ghr_old",
        ])

        let grant = try result.get()
        #expect(grant.accessToken == "ghu_new")
        #expect(grant.refreshToken == "ghr_new")
        #expect(grant.scopes == ["repo"])
        #expect(grant.grantsRequestedScope)
        #expect(grant.expiresAt == now.addingTimeInterval(28800))
        #expect(grant.refreshTokenExpiresAt == now.addingTimeInterval(15_897_600))
    }

    @Test func refusedRefreshTokenIsRejected() async {
        let (result, _) = await refresh(.json(#"{"error": "bad_refresh_token", "error_description": "The refresh token passed is incorrect or expired."}"#))
        #expect(result.failure == .rejected(code: "bad_refresh_token"))
    }

    @Test(arguments: [400, 401, 404])
    func clientErrorIsRejected(status: Int) async {
        let (result, _) = await refresh(.json("{}", status: status))
        #expect(result.failure == .rejected(code: "HTTP \(status)"))
    }

    @Test(arguments: [429, 500, 502, 503])
    func serverErrorIsUnavailableWhateverTheBody(status: Int) async {
        let (result, _) = await refresh(.json(#"{"error": "server_error"}"#, status: status))
        #expect(result.failure == .unavailable("HTTP \(status)"))
    }

    @Test func noResponseIsUnavailable() async {
        let (result, _) = await refresh(.offline)
        #expect(result.failure == .unavailable("no response"))
    }

    @Test func unreadableBodyIsUnavailableAndQuotesNothing() async throws {
        let (result, _) = await refresh(.json(#"{"refresh_token": "ghr_secret"}"#))
        guard case .unavailable(let detail) = try #require(result.failure) else {
            Issue.record("Expected unavailable, got \(String(describing: result.failure))")
            return
        }
        #expect(!detail.contains("ghr_secret"))
    }

    @Test func nonExpiringTokenHasNoRefreshToken() async throws {
        let (result, _) = await refresh(.json(#"{"access_token": "gho_x", "scope": "repo", "token_type": "bearer"}"#))
        let grant = try result.get()
        #expect(grant.refreshToken == nil)
        #expect(grant.expiresAt == nil)
    }
}

// MARK: - Secrets stay out of output

struct DeviceFlowRedactionTests {
    private let secrets = [fixtureAccessToken, fixtureDeviceCode, fixtureUserCode]

    private func expectNoSecrets(_ value: Any, sourceLocation: SourceLocation = #_sourceLocation) {
        var dumped = ""
        dump(value, to: &dumped)
        let outputs = [
            String(describing: value),
            String(reflecting: value),
            "\(value)",
            dumped,
            (value as? any Error)?.localizedDescription ?? "",
        ]
        for output in outputs {
            for secret in secrets {
                #expect(!output.contains(secret), "Output shows a secret: \(output)", sourceLocation: sourceLocation)
            }
        }
    }

    @Test func authorizationAndGrantHideCodesAndToken() async throws {
        let harness = try Harness(polls: [try .fixture("access_token")])
        let authorization = try await harness.flow.requestCode()
        // The values are there; only the output hides them.
        #expect(authorization.userCode == fixtureUserCode)
        expectNoSecrets(authorization)

        let grant = try await Harness(polls: [try .fixture("access_token")]).run().result.get()
        #expect(grant.accessToken == fixtureAccessToken)
        expectNoSecrets(grant)
        expectNoSecrets(DeviceFlow(transport: harness.transport))
    }

    @Test func decodingErrorsDoNotQuoteTheBody() async throws {
        let bodies = [
            #"{"access_token": ["\#(fixtureAccessToken)"], "scope": "repo"}"#,
            #"{"access_token": "\#(fixtureAccessToken)", "scope": 7}"#,
            #"{"access_token": "\#(fixtureAccessToken)"#,
        ]
        for body in bodies {
            let harness = try Harness(polls: [.json(body)])
            let error = try #require(try await harness.run().result.failure)
            guard case .decoding = error else {
                Issue.record("Expected a decoding error, got \(error)")
                continue
            }
            expectNoSecrets(error)
        }

        let badDevice = #"{"device_code": "\#(fixtureDeviceCode)", "user_code": "\#(fixtureUserCode)", "verification_uri": 5}"#
        let harness = Harness([.json(badDevice)])
        let result = await capture { () async throws(DeviceFlowError) in try await harness.flow.requestCode() }
        let error = try #require(result.failure)
        expectNoSecrets(error)
    }

    @Test func everyErrorDescriptionIsFreeOfSecrets() {
        let errors: [DeviceFlowError] = [
            .expiredToken, .accessDenied, .deviceFlowDisabled, .incorrectClientCredentials,
            .incorrectDeviceCode, .unsupportedGrantType, .codeExpired, .unexpectedError(code: "x"),
            .httpStatus(500), .transport("offline"), .decoding("bad"), .untrustedVerificationURL, .cancelled,
        ]
        for error in errors {
            #expect(!error.description.isEmpty)
            expectNoSecrets(error)
        }
    }
}

private extension Result {
    var success: Success? {
        if case .success(let value) = self { value } else { nil }
    }

    var failure: Failure? {
        if case .failure(let error) = self { error } else { nil }
    }
}
