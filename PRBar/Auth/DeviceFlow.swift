import Foundation

/// Signs in to GitHub with the OAuth device flow, as GitHub documents it in
/// "Authorizing OAuth apps", section "Device flow":
/// https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps#device-flow
///
/// Use it in two steps, in one task:
///
/// ```swift
/// let code = try await flow.requestCode()     // show code.userCode and code.verificationURL
/// let grant = try await flow.pollForToken(code) // returns once the user authorizes
/// ```
///
/// Isolation: the type is a `Sendable` struct with no mutable state and no
/// actor isolation. Its methods are nonisolated `async`, so they run off the
/// caller's actor; a `@MainActor` view model can call them and gets the
/// results back on the main actor. Polling state lives in the call to
/// `pollForToken`, so two calls never share it.
///
/// Cancellation: cancel the task that is calling a method. It then throws
/// `DeviceFlowError.cancelled` and sends no further request. A wait between
/// polls ends at once on cancellation, whether or not the injected `sleep`
/// honours it; a request in flight ends when the transport returns (a
/// `URLSession` request ends at once on cancellation).
///
/// It sends only the client ID, the scope, the device code, the refresh
/// token and the grant type; no client secret. Its log messages, its
/// descriptions and its errors never include a token or a code.
struct DeviceFlow: Sendable {
    static let deviceCodeURL = URL(string: "https://github.com/login/device/code")!
    static let accessTokenURL = URL(string: "https://github.com/login/oauth/access_token")!
    static let deviceGrantType = "urn:ietf:params:oauth:grant-type:device_code"
    static let refreshGrantType = "refresh_token"

    /// GitHub's `slow_down` adds this to the interval when its response
    /// names no new one.
    static let slowDownIncrement: Duration = .seconds(5)

    /// The interval used when GitHub's is missing or not positive: the
    /// default in RFC 8628, section 3.2, where `interval` is optional.
    /// GitHub documents that it sends one.
    static let defaultInterval: Duration = .seconds(5)

    private let clientID: String
    private let scope: String?
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    /// `now` and `sleep` are the clock: `now` sets and checks the code's
    /// expiry, `sleep` waits between polls. Tests pass a manual clock.
    init(
        clientID: String = OAuthApp.clientID,
        scope: String? = OAuthApp.scope,
        transport: any HTTPTransport = URLSession.shared,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.clientID = clientID
        self.scope = scope
        self.transport = transport
        self.now = now
        self.sleep = sleep
    }

    // MARK: - Step 1: request a code

    /// Asks GitHub for a device code and a user code. Any failure ends the
    /// flow: there is nothing to retry yet.
    func requestCode() async throws(DeviceFlowError) -> DeviceAuthorization {
        var fields = [("client_id", clientID)]
        if let scope { fields.append(("scope", scope)) }
        let request = Self.formRequest(Self.deviceCodeURL, fields)
        Log.auth.notice("Asking GitHub for a sign-in code")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            if Task.isCancelled { throw .cancelled }
            Log.auth.error("Sign-in code request got no response: \(Log.kind(of: error), privacy: .public)")
            throw .transport(error.localizedDescription)
        }
        if Task.isCancelled { throw .cancelled }
        let received = now()
        Log.auth.notice("Sign-in code request answered HTTP \(response.statusCode, privacy: .public)")

        let isSuccess = (200..<300).contains(response.statusCode)
        if let code = Self.errorCode(in: data) {
            // `authorization_pending` and `slow_down` mean nothing here.
            throw Self.finalError(code) ?? .unexpectedError(code: code)
        }
        guard isSuccess else { throw .httpStatus(response.statusCode) }

        let body: DeviceCodeResponse
        do {
            body = try JSONDecoder().decode(DeviceCodeResponse.self, from: data)
        } catch {
            throw .decoding(Self.describe(error, in: "device code response"))
        }
        guard Self.isGitHubVerificationURL(body.verificationURI) else { throw .untrustedVerificationURL }
        let interval: Duration = body.interval.map { $0 > 0 ? .seconds($0) : Self.defaultInterval } ?? Self.defaultInterval
        return DeviceAuthorization(
            deviceCode: body.deviceCode,
            userCode: body.userCode,
            verificationURL: body.verificationURI,
            expiresAt: received.addingTimeInterval(TimeInterval(body.expiresIn)),
            interval: interval
        )
    }

    /// Whether `url` is a page on github.com that the app may open: the
    /// `https` scheme, the host `github.com` exactly (any case), no user or
    /// password, and no port but 443. Anything else, such as `file:`,
    /// `http:`, another host, a subdomain, or
    /// `https://github.com@evil.example/`, is refused.
    static func isGitHubVerificationURL(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme?.lowercased() == "https"
            && parts.percentEncodedHost?.lowercased() == "github.com"
            && parts.user == nil
            && parts.password == nil
            && (parts.port == nil || parts.port == 443)
    }

    // MARK: - Step 3: poll for the token

    /// Polls GitHub for the token until the user authorizes the app, GitHub
    /// returns a final error, the code expires, or the task is cancelled.
    ///
    /// It waits `authorization.interval` before each poll. On
    /// `authorization_pending` it polls again; on `slow_down` it uses the
    /// interval GitHub returns, or adds 5 seconds when it returns none. A
    /// poll that gets no response, or a server error (5xx, or 429) with no
    /// OAuth `error` field, doesn't end the flow: it polls again after the
    /// same interval, until the code expires. Before each poll it checks
    /// the code's expiry and throws `.codeExpired` once it has passed.
    func pollForToken(_ authorization: DeviceAuthorization) async throws(DeviceFlowError) -> AccessGrant {
        let request = Self.formRequest(Self.accessTokenURL, [
            ("client_id", clientID),
            ("device_code", authorization.deviceCode),
            ("grant_type", Self.deviceGrantType),
        ])
        var interval = authorization.interval

        while true {
            guard await Self.wait(interval, using: sleep), !Task.isCancelled else {
                throw .cancelled
            }
            guard now() < authorization.expiresAt else { throw .codeExpired }

            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await transport.send(request)
            } catch {
                if Task.isCancelled { throw .cancelled }
                // A transient failure: poll again until the code expires.
                continue
            }
            if Task.isCancelled { throw .cancelled }

            switch try Self.pollOutcome(data, response: response, now: now()) {
            case .granted(let grant):
                Log.auth.notice("GitHub granted a token: \(grant.logSummary, privacy: .public)")
                return grant
            case .pending, .retry:
                continue
            case .slowDown(let newInterval):
                interval = newInterval.map { .seconds($0) } ?? interval + Self.slowDownIncrement
            }
        }
    }

    // MARK: - Responses

    enum PollOutcome: Equatable {
        case granted(AccessGrant)
        case pending
        /// `slow_down`, with the new interval in seconds if GitHub sent one.
        case slowDown(interval: Int?)
        /// A server error (5xx, or 429) with no OAuth `error` field: poll
        /// again, as after a poll that got no response.
        case retry
    }

    /// Reads one token response. GitHub answers errors with HTTP 200 and an
    /// `error` field; a non-2xx response with an `error` field is read the
    /// same way. A 5xx or 429 with no `error` field is transient; any other
    /// non-2xx status with none ends the flow.
    static func pollOutcome(_ data: Data, response: HTTPURLResponse, now: Date = Date()) throws(DeviceFlowError) -> PollOutcome {
        if let code = errorCode(in: data) {
            switch code {
            case "authorization_pending":
                return .pending
            case "slow_down":
                let interval = (try? JSONDecoder().decode(SlowDownResponse.self, from: data))?.interval
                return .slowDown(interval: interval.flatMap { $0 > 0 ? $0 : nil })
            default:
                Log.auth.error("Sign-in ended with GitHub error \(code, privacy: .public)")
                throw finalError(code) ?? .unexpectedError(code: code)
            }
        }
        let status = response.statusCode
        if (500..<600).contains(status) || status == 429 { return .retry }
        guard (200..<300).contains(status) else { throw .httpStatus(status) }

        let body: TokenResponse
        do {
            body = try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw .decoding(describe(error, in: "token response"))
        }
        return .granted(body.grant(receivedAt: now))
    }

    // MARK: - Refreshing a token

    /// Trades a refresh token for a new access token and a new refresh
    /// token, as GitHub documents in "Refreshing user access tokens":
    /// https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens
    ///
    /// Only a GitHub App's tokens have a refresh token. A token from the
    /// device flow needs no client secret. Once GitHub answers, the refresh
    /// token and the old access token stop working, so the caller must keep
    /// the new ones.
    ///
    /// Throws `.unavailable` when GitHub couldn't be reached or answered
    /// with a server error, 429 or something unreadable: trying again later
    /// may work. Throws `.rejected` when GitHub refuses the refresh token
    /// (an OAuth `error` in the body, or another status that isn't a
    /// success): signing in again is the only fix.
    func refresh(refreshToken: String) async throws(TokenRefreshError) -> AccessGrant {
        let request = Self.formRequest(Self.accessTokenURL, [
            ("client_id", clientID),
            ("grant_type", Self.refreshGrantType),
            ("refresh_token", refreshToken),
        ])

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            if Task.isCancelled { throw .cancelled }
            Log.auth.error("Token refresh got no response: \(Log.kind(of: error), privacy: .public)")
            throw .unavailable("no response")
        }
        let received = now()
        let status = response.statusCode
        Log.auth.notice("Token refresh answered HTTP \(status, privacy: .public)")

        // A server error says nothing about the refresh token, whatever its
        // body holds, so it is never a reason to give the token up.
        if (500..<600).contains(status) || status == 429 { throw .unavailable("HTTP \(status)") }
        if let code = Self.errorCode(in: data) {
            Log.auth.error("GitHub refused the refresh token: \(code, privacy: .public)")
            throw .rejected(code: code)
        }
        guard (200..<300).contains(status) else { throw .rejected(code: "HTTP \(status)") }
        do {
            let body = try JSONDecoder().decode(TokenResponse.self, from: data)
            return body.grant(receivedAt: received)
        } catch {
            throw .unavailable(Self.describe(error, in: "refresh response"))
        }
    }

    /// The error that ends the flow for a GitHub error code, or nil for a
    /// code that doesn't end it or that this type doesn't know.
    static func finalError(_ code: String) -> DeviceFlowError? {
        switch code {
        case "expired_token": .expiredToken
        case "access_denied": .accessDenied
        case "device_flow_disabled": .deviceFlowDisabled
        case "incorrect_client_credentials": .incorrectClientCredentials
        case "incorrect_device_code": .incorrectDeviceCode
        case "unsupported_grant_type": .unsupportedGrantType
        default: nil
        }
    }

    /// The `error` field of a JSON body, if it has one.
    private static func errorCode(in data: Data) -> String? {
        guard let body = try? JSONDecoder().decode(ErrorResponse.self, from: data),
              let code = body.error, !code.isEmpty else { return nil }
        return code
    }

    /// Names the field that failed and why, never a value from the body,
    /// which can hold a token or a code.
    private static func describe(_ error: any Error, in what: String) -> String {
        switch error {
        case let DecodingError.keyNotFound(key, context):
            let path = (context.codingPath + [key]).map(\.stringValue).joined(separator: ".")
            return "The \(what) has no \(path)."
        case let DecodingError.typeMismatch(_, context),
             let DecodingError.valueNotFound(_, context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return "The \(what) has an unexpected \(path.isEmpty ? "shape" : path)."
        default:
            return "The \(what) isn't valid JSON."
        }
    }

    // MARK: - Requests

    /// A form-encoded POST that asks for JSON, as GitHub's documentation
    /// describes.
    static func formRequest(_ url: URL, _ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("PRBar", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(fields.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&").utf8)
        return request
    }

    private static let formAllowed = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    private static func formEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? value
    }

    // MARK: - Waiting

    /// Waits `duration` with `sleep`. Returns false as soon as the calling
    /// task is cancelled, without waiting for `sleep` to notice, and false
    /// if `sleep` throws.
    private static func wait(_ duration: Duration, using sleep: @escaping @Sendable (Duration) async throws -> Void) async -> Bool {
        if Task.isCancelled { return false }
        let race = SleepRace()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.install(continuation)
                race.setSleeper(Task {
                    do {
                        try await sleep(duration)
                        race.finish(true)
                    } catch {
                        race.finish(false)
                    }
                })
            }
        } onCancel: {
            race.finish(false)
        }
    }
}

/// One wait between polls: the first of the sleep ending or the task being
/// cancelled resumes the continuation, once.
private final class SleepRace: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Bool?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var sleeper: Task<Void, Never>?

    func install(_ continuation: CheckedContinuation<Bool, Never>) {
        let ready: Bool? = lock.withLock {
            if let result { return result }
            self.continuation = continuation
            return nil
        }
        if let ready { continuation.resume(returning: ready) }
    }

    func setSleeper(_ task: Task<Void, Never>) {
        let finished = lock.withLock {
            if result != nil { return true }
            sleeper = task
            return false
        }
        if finished { task.cancel() }
    }

    func finish(_ value: Bool) {
        let (waiting, sleeper): (CheckedContinuation<Bool, Never>?, Task<Void, Never>?) = lock.withLock {
            if result != nil { return (nil, nil) }
            result = value
            defer { continuation = nil; self.sleeper = nil }
            return (continuation, self.sleeper)
        }
        if !value { sleeper?.cancel() }
        waiting?.resume(returning: value)
    }
}

// MARK: - Results

/// What GitHub returned for a device code request: what the user needs to
/// authorize the app, and what polling needs.
///
/// Its descriptions show neither code.
struct DeviceAuthorization: Sendable {
    /// The code polling sends. Only `DeviceFlow` reads it.
    fileprivate let deviceCode: String
    /// The code the user enters at `verificationURL`. Show it in the UI only.
    let userCode: String
    /// Where the user enters the code: `https://github.com/login/device`.
    let verificationURL: URL
    /// When the codes expire: `expires_in` seconds after GitHub answered.
    let expiresAt: Date
    /// The wait between polls GitHub asked for.
    let interval: Duration

    init(deviceCode: String, userCode: String, verificationURL: URL, expiresAt: Date, interval: Duration) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresAt = expiresAt
        self.interval = interval
    }
}

extension DeviceAuthorization: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        "DeviceAuthorization(verificationURL: \(verificationURL.absoluteString), expiresAt: \(expiresAt), interval: \(interval))"
    }
    var debugDescription: String { description }
    var customMirror: Mirror {
        Mirror(self, children: ["verificationURL": verificationURL, "expiresAt": expiresAt, "interval": interval])
    }
}

/// The token GitHub granted, the scopes it was granted with, and, for a
/// GitHub App's token, its refresh token and when each expires.
///
/// Its descriptions show the scopes and expiry times, never a token.
struct AccessGrant: Sendable, Equatable {
    /// The access token. Hand it to the token store and nowhere else.
    let accessToken: String
    /// The scopes GitHub granted, from the response's comma-separated
    /// `scope`. The user may have granted less than was asked for. A GitHub
    /// App's token has none: its access comes from the app's permissions.
    let scopes: [String]
    /// The refresh token, which only a GitHub App's token has.
    let refreshToken: String?
    /// When the access token expires: `expires_in` after GitHub answered.
    let expiresAt: Date?
    /// When the refresh token expires: `refresh_token_expires_in` after
    /// GitHub answered.
    let refreshTokenExpiresAt: Date?

    init(
        accessToken: String,
        scopes: [String],
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        refreshTokenExpiresAt: Date? = nil
    ) {
        self.accessToken = accessToken
        self.scopes = scopes
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.refreshTokenExpiresAt = refreshTokenExpiresAt
    }

    /// Whether GitHub granted `scope` itself.
    func grants(_ scope: String) -> Bool {
        scopes.contains(scope)
    }

    /// Whether GitHub granted the scope the app asks for (`OAuthApp.scope`).
    /// Always true for a GitHub App's token, which has no scopes: a refresh
    /// token, or no scope asked for, says the token is one.
    var grantsRequestedScope: Bool {
        guard let scope = OAuthApp.scope, refreshToken == nil else { return true }
        return grants(scope)
    }

    /// Safe to log: whether it renews, its scopes and its expiry times.
    var logSummary: String {
        "renewable: \(refreshToken != nil), scopes: \(scopes.joined(separator: ",")), expires: \(expiresAt.map { "\($0)" } ?? "never")"
    }

    static func parseScopes(_ scope: String?) -> [String] {
        (scope ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

extension AccessGrant: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "AccessGrant(\(logSummary))" }
    var debugDescription: String { description }
    var customMirror: Mirror {
        Mirror(self, children: [
            "scopes": scopes,
            "isRenewable": refreshToken != nil,
            "expiresAt": expiresAt as Any,
            "refreshTokenExpiresAt": refreshTokenExpiresAt as Any,
        ])
    }
}

// MARK: - Wire format

private struct DeviceCodeResponse: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: URL
    let expiresIn: Int
    let interval: Int?

    private enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let scope: String?
    let refreshToken: String?
    /// Seconds from the response until the access token expires.
    let expiresIn: Int?
    /// Seconds from the response until the refresh token expires.
    let refreshTokenExpiresIn: Int?

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case scope
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case refreshTokenExpiresIn = "refresh_token_expires_in"
    }

    /// The grant, with expiry times counted from `receivedAt`. An empty
    /// refresh token counts as none, and an expiry that isn't positive as
    /// unknown.
    func grant(receivedAt: Date) -> AccessGrant {
        func after(_ seconds: Int?) -> Date? {
            seconds.flatMap { $0 > 0 ? receivedAt.addingTimeInterval(TimeInterval($0)) : nil }
        }
        let refresh = refreshToken.flatMap { $0.isEmpty ? nil : $0 }
        return AccessGrant(
            accessToken: accessToken,
            scopes: AccessGrant.parseScopes(scope),
            refreshToken: refresh,
            expiresAt: after(expiresIn),
            refreshTokenExpiresAt: refresh == nil ? nil : after(refreshTokenExpiresIn)
        )
    }
}

private struct ErrorResponse: Decodable {
    let error: String?
}

private struct SlowDownResponse: Decodable {
    let interval: Int?
}
