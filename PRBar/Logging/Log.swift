import Foundation
import OSLog

/// PR Bar's log, written to Apple's unified logging under the subsystem
/// `dev.kylejs.prbar`. Settings' "Export Logs…" saves it to a file.
///
/// Rules for every message, so an exported log can be sent to anyone:
/// - Never log a token, a refresh token, a device code or a user code, not
///   even as `.private`.
/// - Mark as `.public` only values PR Bar defines or that say nothing about
///   the user: counts, HTTP status codes, GitHub's OAuth error codes, error
///   kinds (`kind(of:)`, `GitHubError.logKind`), times and enum names.
/// - Anything else (repository names, pull request titles, messages from
///   GitHub, file paths) is `.private`, or left out. Console and `log` show
///   a private value as `<private>`. The export replaces it with
///   `<private>` itself (`LogRedaction`), because a process reading its own
///   log gets private values in full.
/// - Log what happened (`notice`) and what failed (`error`). `info` and
///   `debug` messages are not kept, so the export would not have them.
enum Log {
    static let subsystem = "dev.kylejs.prbar"

    /// Launching, settings.
    static let app = Logger(subsystem: subsystem, category: "app")
    /// Signing in, storing and renewing the token.
    static let auth = Logger(subsystem: subsystem, category: "auth")
    /// Loading pull requests.
    static let load = Logger(subsystem: subsystem, category: "load")

    /// What kind of error this is, safe to log as public: its type and code,
    /// never its message, which can hold a URL or text from a server.
    static func kind(of error: any Error) -> String {
        switch error {
        case let error as URLError:
            return "URLError \(error.code.rawValue)"
        case let error as KeychainTokenStore.KeychainError:
            return "KeychainError \(error.status)"
        case let error as GitHubError:
            return error.logKind
        case let error as DeviceFlowError:
            return error.logKind
        default:
            let error = error as NSError
            return "\(error.domain) \(error.code)"
        }
    }
}

extension DeviceFlowError {
    /// The case and its safe details, for the log: GitHub's OAuth error
    /// codes and HTTP statuses, never a description, which can quote a
    /// response.
    var logKind: String {
        switch self {
        case .expiredToken: "expired_token"
        case .accessDenied: "access_denied"
        case .deviceFlowDisabled: "device_flow_disabled"
        case .incorrectClientCredentials: "incorrect_client_credentials"
        case .incorrectDeviceCode: "incorrect_device_code"
        case .unsupportedGrantType: "unsupported_grant_type"
        case .codeExpired: "code expired before authorization"
        case .unexpectedError(let code): "unexpected GitHub error \(code)"
        case .httpStatus(let status): "HTTP \(status)"
        case .transport: "no response"
        case .decoding: "unreadable response"
        case .untrustedVerificationURL: "verification page not on github.com"
        case .cancelled: "cancelled"
        }
    }
}

extension GitHubError {
    /// The case and its safe details, for the log: never GitHub's messages,
    /// which can name repositories.
    var logKind: String {
        switch self {
        case .unauthorized: "unauthorized (HTTP 401)"
        case .rateLimited: "rate limited"
        case .graphQL(let messages): "GraphQL errors (\(messages.count))"
        case .httpStatus(let status): "HTTP \(status)"
        case .transport: "no response"
        case .decoding: "unreadable response"
        }
    }
}
