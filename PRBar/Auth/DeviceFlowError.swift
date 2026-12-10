import Foundation

/// Why the device flow ended without a token. No case carries the access
/// token, the device code or the user code, so no description of an error
/// can show them.
enum DeviceFlowError: Error, Equatable, Sendable {
    /// GitHub's `expired_token`: the device code expired. Start again.
    case expiredToken
    /// GitHub's `access_denied`: the user cancelled on GitHub. The user code
    /// can't be used again.
    case accessDenied
    /// GitHub's `device_flow_disabled`: the OAuth App doesn't allow the
    /// device flow.
    case deviceFlowDisabled
    /// GitHub's `incorrect_client_credentials`: GitHub doesn't know the
    /// client ID.
    case incorrectClientCredentials
    /// GitHub's `incorrect_device_code`: GitHub doesn't know the device code.
    case incorrectDeviceCode
    /// GitHub's `unsupported_grant_type`: the request's `grant_type` was
    /// missing or wrong.
    case unsupportedGrantType
    /// The code's own expiry (`expires_in` after it was issued) passed
    /// before the user authorized the app. Start again.
    case codeExpired
    /// GitHub answered with an error code this type doesn't know, or with
    /// `authorization_pending` or `slow_down` to the device code request.
    case unexpectedError(code: String)
    /// HTTP status that isn't a success, with no OAuth error in the body.
    case httpStatus(Int)
    /// The device code request never got a response, for example with no
    /// network. A failed poll doesn't end the flow, so this comes only from
    /// `DeviceFlow.requestCode()`.
    case transport(String)
    /// The response wasn't the JSON GitHub documents.
    case decoding(String)
    /// The device code response named a verification page that isn't an
    /// `https` page on github.com, so the app won't open it.
    case untrustedVerificationURL
    /// The task running the flow was cancelled.
    case cancelled
}

extension DeviceFlowError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .expiredToken, .codeExpired:
            "The sign-in code expired. Start again to get a new one."
        case .accessDenied:
            "Sign-in was cancelled on GitHub."
        case .deviceFlowDisabled:
            "GitHub has device sign-in turned off for PR Bar."
        case .incorrectClientCredentials:
            "GitHub did not recognise PR Bar's client ID."
        case .incorrectDeviceCode:
            "GitHub did not recognise the sign-in code. Start again."
        case .unsupportedGrantType:
            "GitHub rejected the sign-in request."
        case .unexpectedError(let code):
            "GitHub returned an unexpected error: \(code)"
        case .httpStatus(let status):
            "GitHub returned HTTP \(status)."
        case .transport(let detail):
            "Could not reach GitHub: \(detail)"
        case .decoding(let detail):
            "Could not read GitHub's response: \(detail)"
        case .untrustedVerificationURL:
            "GitHub's response pointed somewhere other than github.com, so PR Bar stopped the sign-in. Start again."
        case .cancelled:
            "Sign-in was cancelled."
        }
    }
}

extension DeviceFlowError: CustomStringConvertible {
    var description: String { errorDescription ?? "Device flow error" }
}
