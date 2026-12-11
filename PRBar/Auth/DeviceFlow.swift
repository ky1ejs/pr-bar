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
/// It sends only the client ID, the scope, the device code and the grant
/// type; no client secret. Its log messages, its descriptions and its errors
/// never include the access token, the device code or the user code.
struct DeviceFlow: Sendable {
    static let deviceCodeURL = URL(string: "https://github.com/login/device/code")!
    static let accessTokenURL = URL(string: "https://github.com/login/oauth/access_token")!
    static let deviceGrantType = "urn:ietf:params:oauth:grant-type:device_code"

    /// GitHub's `slow_down` adds this to the interval when its response
    /// names no new one.
    static let slowDownIncrement: Duration = .seconds(5)

    /// The interval used when GitHub's is missing or not positive: the
    /// default in RFC 8628, section 3.2, where `interval` is optional.
    /// GitHub documents that it sends one.
    static let defaultInterval: Duration = .seconds(5)

    private let clientID: String
    private let scope: String
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    /// `now` and `sleep` are the clock: `now` sets and checks the code's
    /// expiry, `sleep` waits between polls. Tests pass a manual clock.
    init(
        clientID: String = OAuthApp.clientID,
        scope: String = OAuthApp.scope,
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
        let request = Self.formRequest(Self.deviceCodeURL, [
            ("client_id", clientID),
            ("scope", scope),
        ])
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

            switch try Self.pollOutcome(data, response: response) {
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
    static func pollOutcome(_ data: Data, response: HTTPURLResponse) throws(DeviceFlowError) -> PollOutcome {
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
        return .granted(AccessGrant(accessToken: body.accessToken, scopes: AccessGrant.parseScopes(body.scope)))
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

/// The token GitHub granted, and the scopes it was granted with.
///
/// Its descriptions show the scopes, never the token.
struct AccessGrant: Sendable, Equatable {
    /// The OAuth access token. Hand it to the token store and nowhere else.
    let accessToken: String
    /// The scopes GitHub granted, from the response's comma-separated
    /// `scope`. The user may have granted less than was asked for.
    let scopes: [String]

    /// Whether GitHub granted `scope` itself.
    func grants(_ scope: String) -> Bool {
        scopes.contains(scope)
    }

    /// Whether GitHub granted the scope the app asks for (`OAuthApp.scope`).
    var grantsRequestedScope: Bool { grants(OAuthApp.scope) }

    /// Safe to log: the scopes, never the token.
    var logSummary: String { "scopes: \(scopes.joined(separator: ","))" }

    static func parseScopes(_ scope: String?) -> [String] {
        (scope ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

extension AccessGrant: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "AccessGrant(scopes: \(scopes))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["scopes": scopes]) }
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

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case scope
    }
}

private struct ErrorResponse: Decodable {
    let error: String?
}

private struct SlowDownResponse: Decodable {
    let interval: Int?
}
