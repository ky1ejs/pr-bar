import Foundation

/// What the Keychain item holds: the access token and, for a token that
/// renews itself, its refresh token and expiry times.
///
/// It is stored as a string. A token with no refresh token (a pasted
/// personal access token, or a sign-in token that never expires) is stored
/// bare, exactly as before refresh tokens existed, so items written by any
/// version read the same. A token with a refresh token (an expiring sign-in
/// token) is stored as a small JSON object.
///
/// Its descriptions show neither token.
struct Credential: Sendable, Equatable {
    /// The token sent to GitHub's API.
    let accessToken: String
    /// The token that gets a new access token. nil when the token can't renew.
    let refreshToken: String?
    /// When `accessToken` stops working, if GitHub said.
    let expiresAt: Date?
    /// When `refreshToken` stops working, if GitHub said.
    let refreshTokenExpiresAt: Date?

    /// Expiry times are rounded down to whole seconds, so a credential reads
    /// back from the Keychain equal to the one written.
    init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil, refreshTokenExpiresAt: Date? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt.map(Self.wholeSeconds)
        self.refreshTokenExpiresAt = refreshTokenExpiresAt.map(Self.wholeSeconds)
    }

    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    /// The credential a sign-in or a refresh granted.
    init(grant: AccessGrant) {
        self.init(
            accessToken: grant.accessToken,
            refreshToken: grant.refreshToken,
            expiresAt: grant.expiresAt,
            refreshTokenExpiresAt: grant.refreshTokenExpiresAt
        )
    }

    /// Reads what the Keychain item holds. A string that is not this type's
    /// JSON is a bare token.
    init(stored: String) {
        if stored.hasPrefix("{"),
           let wire = try? JSONDecoder().decode(Wire.self, from: Data(stored.utf8)),
           wire.version == Wire.currentVersion {
            self.init(
                accessToken: wire.accessToken,
                refreshToken: wire.refreshToken,
                expiresAt: wire.expiresAt.map(Date.init(timeIntervalSince1970:)),
                refreshTokenExpiresAt: wire.refreshTokenExpiresAt.map(Date.init(timeIntervalSince1970:))
            )
        } else {
            self.init(accessToken: stored)
        }
    }

    /// What to write to the Keychain item: the bare token when there is no
    /// refresh token, otherwise JSON.
    var stored: String {
        guard refreshToken != nil else { return accessToken }
        let wire = Wire(
            version: Wire.currentVersion,
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt?.timeIntervalSince1970,
            refreshTokenExpiresAt: refreshTokenExpiresAt?.timeIntervalSince1970
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // Encoding strings and doubles can't fail.
        guard let data = try? encoder.encode(wire), let text = String(data: data, encoding: .utf8) else {
            return accessToken
        }
        return text
    }

    /// Whether this credential can get a new access token by itself.
    var isRenewable: Bool { refreshToken != nil }

    /// Whether the access token expires within `margin` of `now`. False when
    /// its expiry is unknown.
    func expiresSoon(now: Date, margin: TimeInterval) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= margin
    }

    /// Whether the refresh token is known to have expired at `now`.
    func refreshTokenExpired(now: Date) -> Bool {
        guard let refreshTokenExpiresAt else { return false }
        return refreshTokenExpiresAt <= now
    }

    private struct Wire: Codable {
        static let currentVersion = 1

        let version: Int
        let accessToken: String
        let refreshToken: String?
        /// Seconds since 1970.
        let expiresAt: Double?
        let refreshTokenExpiresAt: Double?

        private enum CodingKeys: String, CodingKey {
            case version = "v"
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresAt = "expires_at"
            case refreshTokenExpiresAt = "refresh_token_expires_at"
        }
    }
}

extension Credential: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        "Credential(renewable: \(isRenewable), expiresAt: \(expiresAt.map { "\($0)" } ?? "nil"), refreshTokenExpiresAt: \(refreshTokenExpiresAt.map { "\($0)" } ?? "nil"))"
    }
    var debugDescription: String { description }
    var customMirror: Mirror {
        Mirror(self, children: [
            "isRenewable": isRenewable,
            "expiresAt": expiresAt as Any,
            "refreshTokenExpiresAt": refreshTokenExpiresAt as Any,
        ])
    }
}
