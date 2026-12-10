import Foundation

/// Storage for the GitHub personal access token.
protocol TokenStore: Sendable {
    /// Stores `token`, replacing any token already stored.
    func save(_ token: String) throws
    /// The stored token, or nil when none is stored.
    func read() throws -> String?
    /// Removes the stored token. Succeeds when none is stored.
    func delete() throws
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
}
