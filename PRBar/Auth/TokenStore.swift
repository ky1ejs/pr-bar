import Foundation

/// Storage for the GitHub token: the Keychain item's string, which is a
/// bare token or a `Credential` encoded with `Credential.stored`.
protocol TokenStore: Sendable {
    /// Stores `token`, replacing any token already stored.
    func save(_ token: String) throws
    /// The stored token, or nil when none is stored.
    func read() throws -> String?
    /// Removes the stored token. Succeeds when none is stored.
    func delete() throws
    /// Stores `new` only if the stored value is still `expected`, and says
    /// whether it did. A refresh saves its new token this way, so it never
    /// overwrites a token the user saved while the refresh was running.
    func replace(_ expected: String, with new: String) throws -> Bool
}

extension TokenStore {
    /// A read and a save with no lock between them: for stores used by one
    /// caller at a time. The app's stores override it with an atomic one.
    func replace(_ expected: String, with new: String) throws -> Bool {
        guard try read() == expected else { return false }
        try save(new)
        return true
    }
}

/// Keeps the token in memory only. For tests and previews.
final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    init(token: String? = nil) {
        self.token = token
    }

    func save(_ token: String) throws {
        lock.withLock { self.token = token }
    }

    func read() throws -> String? {
        lock.withLock { token }
    }

    func delete() throws {
        lock.withLock { token = nil }
    }

    func replace(_ expected: String, with new: String) throws -> Bool {
        lock.withLock {
            guard token == expected else { return false }
            token = new
            return true
        }
    }
}
