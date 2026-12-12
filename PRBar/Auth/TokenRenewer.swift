import Foundation

/// Why a refresh token didn't give a new access token.
enum TokenRefreshError: Error, Equatable, Sendable {
    /// GitHub refused the refresh token: it expired, was used already, or
    /// the app's authorization was revoked. Only a new sign-in helps.
    /// `code` is GitHub's OAuth error code, or the HTTP status.
    case rejected(code: String)
    /// GitHub couldn't be reached, or answered with a server error or a body
    /// that couldn't be read. Trying again later may work.
    case unavailable(String)
    /// The task asking was cancelled.
    case cancelled
}

/// Trades a refresh token for new tokens. `DeviceFlow` is the real one.
protocol TokenRefreshing: Sendable {
    func refresh(refreshToken: String) async throws(TokenRefreshError) -> AccessGrant
}

extension DeviceFlow: TokenRefreshing {}

extension RenewalOutcome: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Never shows the renewed token.
    var description: String {
        switch self {
        case .renewed: "renewed"
        case .notRenewable: "notRenewable"
        case .rejected: "rejected"
        case .unavailable: "unavailable"
        }
    }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// What `TokenRenewing.renew(rejected:)` found.
enum RenewalOutcome: Equatable, Sendable {
    /// A token to use instead of the rejected one.
    case renewed(String)
    /// The token can't renew itself (a pasted token, or a sign-in token
    /// with no refresh token), or there is no token stored. Signing in again is the fix.
    case notRenewable
    /// GitHub refused the refresh token. Signing in again is the fix.
    case rejected
    /// GitHub couldn't be reached to renew it. Trying later may work.
    case unavailable
}

/// Keeps the stored token working. `TokenRenewer` is the real one.
protocol TokenRenewing: Sendable {
    /// Before a load: a token to use instead of `current`, or nil to use
    /// `current`. Renews a token that expires soon; returns the stored token
    /// when it is no longer `current`.
    func tokenForLoad(current: String) async -> String?
    /// After GitHub answered 401 to `rejected`: renews it if it can.
    func renew(rejected: String) async -> RenewalOutcome
    /// The user saved or removed a token: forget everything about the old one.
    func reset() async
}

/// Renews a token that has a refresh token: shortly before it expires, and
/// when GitHub rejects it.
///
/// A refresh token works once, so refreshes are serialized: callers asking
/// while one runs for the same refresh token wait for it and share its
/// result, and a refresh token GitHub refused is never sent again. The new
/// credential is saved with `TokenStore.replace`, only over the one that was
/// refreshed, so a refresh that ends after the user signed in again or
/// signed out changes nothing.
///
/// A token with no refresh token (pasted, or a sign-in token that never
/// expires) is left alone: if GitHub rejects it only a new sign-in or a new
/// token helps.
actor TokenRenewer: TokenRenewing {
    /// How long before the access token expires it is renewed. The refresh
    /// timer runs every five minutes, so this leaves at least one load to
    /// do it before the token stops working.
    static let refreshMargin: TimeInterval = 10 * 60

    private let store: any TokenStore
    private let refresher: any TokenRefreshing
    private let now: @Sendable () -> Date

    /// The refresh running now, and the refresh token it sent.
    private var running: (refreshToken: String, task: Task<RenewalOutcome, Never>)?
    /// The refresh token GitHub refused last, so it is never sent again.
    private var refused: String?
    /// Bumped by `reset()`, so a refresh started before it saves nothing.
    private var epoch = 0
    /// The credential in use, read from the Keychain once. After a renewal
    /// it is the new one, even if saving it failed.
    private var credential: Credential?
    /// What the Keychain holds, as last read or written. A renewal is saved
    /// only over this value.
    private var keychainValue: String?

    init(store: any TokenStore, refresher: any TokenRefreshing, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.refresher = refresher
        self.now = now
    }

    func tokenForLoad(current: String) async -> String? {
        guard let credential = storedCredential() else { return nil }
        if credential.accessToken != current { return credential.accessToken }
        guard credential.isRenewable, credential.expiresSoon(now: now(), margin: Self.refreshMargin) else { return nil }
        Log.auth.notice("The access token expires soon; renewing it")
        // On failure keep using the current token: it may still work, and a
        // 401 brings the caller back through `renew(rejected:)`.
        if case .renewed(let token) = await refreshing(credential) { return token }
        return nil
    }

    func renew(rejected: String) async -> RenewalOutcome {
        guard let credential = storedCredential() else {
            Log.auth.notice("GitHub rejected the token; none is stored to renew")
            return .notRenewable
        }
        // Renewed or replaced since the caller read it.
        if credential.accessToken != rejected { return .renewed(credential.accessToken) }
        guard credential.isRenewable else {
            Log.auth.notice("GitHub rejected the token, which has no refresh token; signing in again is needed")
            return .notRenewable
        }
        Log.auth.notice("GitHub rejected the token; renewing it")
        return await refreshing(credential)
    }

    func reset() {
        epoch += 1
        running = nil
        refused = nil
        credential = nil
        keychainValue = nil
    }

    /// The credential in use. The Keychain is read only the first time, and
    /// again after `reset()`: every token change in the app goes through it.
    private func storedCredential() -> Credential? {
        if let credential { return credential }
        do {
            keychainValue = try store.read()
            credential = keychainValue.map(Credential.init(stored:))
            return credential
        } catch {
            Log.auth.error("Couldn't read the token from the Keychain: \(Log.kind(of: error), privacy: .public)")
            return nil
        }
    }

    /// Refreshes `credential`, or waits for the refresh already running for
    /// its refresh token.
    private func refreshing(_ credential: Credential) async -> RenewalOutcome {
        guard let refreshToken = credential.refreshToken else { return .notRenewable }
        if let running, running.refreshToken == refreshToken {
            return await running.task.value
        }
        if refreshToken == refused { return .rejected }
        if credential.refreshTokenExpired(now: now()) {
            Log.auth.notice("The refresh token expired; signing in again is needed")
            refused = refreshToken
            return .rejected
        }
        let task = Task { await self.refresh(credential, using: refreshToken) }
        running = (refreshToken, task)
        let outcome = await task.value
        if running?.refreshToken == refreshToken { running = nil }
        return outcome
    }

    private func refresh(_ old: Credential, using refreshToken: String) async -> RenewalOutcome {
        let epoch = self.epoch
        let grant: AccessGrant
        do throws(TokenRefreshError) {
            grant = try await refresher.refresh(refreshToken: refreshToken)
        } catch {
            switch error {
            case .rejected:
                if epoch == self.epoch { refused = refreshToken }
                return .rejected
            case .unavailable, .cancelled:
                Log.auth.notice("Token refresh failed for now; will try again")
                return .unavailable
            }
        }
        guard epoch == self.epoch else {
            Log.auth.notice("The token changed during a refresh; dropping the refreshed one")
            return .unavailable
        }

        // GitHub always sends a new refresh token; if one ever doesn't come,
        // the token can't renew again, and a 401 leads to signing in.
        let new = Credential(grant: grant)
        do {
            guard try store.replace(keychainValue ?? old.stored, with: new.stored) else {
                Log.auth.notice("The stored token changed during a refresh; using the stored one")
                credential = nil
                return storedCredential().map { RenewalOutcome.renewed($0.accessToken) } ?? .notRenewable
            }
            keychainValue = new.stored
        } catch {
            // The old refresh token is used up, so the new credential stays
            // in memory and is used and renewed from there. The next renewal
            // tries the save again; if PR Bar quits first, signing in again
            // is needed.
            Log.auth.error("Couldn't save the renewed token to the Keychain: \(Log.kind(of: error), privacy: .public)")
        }
        credential = new
        Log.auth.notice("Renewed the token: \(grant.logSummary, privacy: .public)")
        return .renewed(new.accessToken)
    }
}
