import Foundation
@testable import PRBar

/// A client with a scripted result per section. With `isGated`, each fetch
/// waits until `release()`. Records every call and the token it was made for.
final class FakeClient: PullRequestFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [PullRequestSection.ID: Result<SearchResults, GitHubError>] = [:]
    private var _calls: [PullRequestSection.ID] = []
    private var _active = 0
    private var _maxActive = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var _isGated = false

    var calls: [PullRequestSection.ID] { lock.withLock { _calls } }
    /// The most fetches that were running at once.
    var maxActive: Int { lock.withLock { _maxActive } }
    var waitingCount: Int { lock.withLock { waiters.count } }

    var isGated: Bool {
        get { lock.withLock { _isGated } }
        set { lock.withLock { _isGated = newValue } }
    }

    func respond(_ section: PullRequestSection, with result: Result<SearchResults, GitHubError>) {
        lock.withLock { responses[section.id] = result }
    }

    func respond(_ section: PullRequestSection, with pullRequests: [PullRequest]) {
        respond(section, with: .success(SearchResults(pullRequests: pullRequests)))
    }

    /// Lets every waiting fetch finish.
    func release() {
        let waiting = lock.withLock {
            let waiting = waiters
            waiters = []
            return waiting
        }
        waiting.forEach { $0.resume() }
    }

    func fetch(_ section: PullRequestSection) async throws(GitHubError) -> SearchResults {
        let gated = lock.withLock {
            _calls.append(section.id)
            _active += 1
            _maxActive = max(_maxActive, _active)
            return _isGated
        }
        if gated {
            await withCheckedContinuation { continuation in
                lock.withLock { waiters.append(continuation) }
            }
        }
        let response = lock.withLock {
            _active -= 1
            return responses[section.id] ?? .success(SearchResults(pullRequests: []))
        }
        switch response {
        case .success(let results): return results
        case .failure(let error): throw error
        }
    }
}

/// Hands out one `FakeClient` and records the tokens clients were made for.
final class ClientFactory: @unchecked Sendable {
    let client = FakeClient()
    private let lock = NSLock()
    private var _tokens: [String] = []
    var tokens: [String] { lock.withLock { _tokens } }

    var make: @Sendable (String) -> any PullRequestFetching {
        { token in
            self.lock.withLock { self._tokens.append(token) }
            return self.client
        }
    }
}

/// A sleep that waits until the test fires it, and a settable clock.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var sleepers: [CheckedContinuation<Void, any Error>] = []
    private var _requested: [Duration] = []
    private var _now = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }

    var requested: [Duration] { lock.withLock { _requested } }
    var sleeperCount: Int { lock.withLock { sleepers.count } }

    func sleep(_ duration: Duration) async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                _requested.append(duration)
                sleepers.append(continuation)
            }
        }
    }

    /// Ends every sleep now waiting, as if its time had passed.
    func fire() {
        let waiting = lock.withLock {
            let waiting = sleepers
            sleepers = []
            return waiting
        }
        waiting.forEach { $0.resume() }
    }
}

/// Polls `condition` until it holds or about two seconds pass.
@MainActor
func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<2000 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

func makePullRequest(
    id: String,
    number: Int = 1,
    repository: String = "octo/repo",
    updatedAt: Date = Date(timeIntervalSince1970: 1_800_000_000),
    createdAt: Date = Date(timeIntervalSince1970: 1_799_000_000),
    isDraft: Bool = false,
    ciStatus: CIStatus = .success,
    reviewState: ReviewState = .none
) -> PullRequest {
    PullRequest(
        id: id,
        number: number,
        title: "PR \(id)",
        url: URL(string: "https://github.com/\(repository)/pull/\(number)")!,
        repository: repository,
        authorLogin: "octocat",
        isDraft: isDraft,
        createdAt: createdAt,
        updatedAt: updatedAt,
        ciStatus: ciStatus,
        reviewState: reviewState
    )
}
