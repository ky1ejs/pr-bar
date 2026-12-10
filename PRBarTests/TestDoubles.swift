import Foundation
@testable import PRBar

extension LiveServices {
    /// Fakes for every service a `.live` `AppModel` reaches, so no test
    /// reaches SMAppService, UNUserNotificationCenter or the app's defaults.
    static func fakes(
        defaults: TestDefaults,
        tokenStore: any TokenStore = InMemoryTokenStore(),
        loginItem: any LoginItemService = InertLoginItem(),
        center: any UserNotificationCenter = FakeNotificationCenter()
    ) -> LiveServices {
        LiveServices(tokenStore: tokenStore, loginItem: loginItem, notificationCenter: center, defaults: defaults.defaults)
    }
}

/// A client with a scripted result per section. With `isGated`, each fetch
/// waits until it is released, and ignores cancellation while it waits, like
/// a request that hangs. Records every call and the token it was made for.
final class FakeClient: PullRequestFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [PullRequestSection.ID: Result<SearchResults, GitHubError>] = [:]
    private var _calls: [PullRequestSection.ID] = []
    private var _cancelledCount = 0
    private var _active = 0
    private var _maxActive = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let waitingCounter = Counter()
    private var _isGated = false

    var calls: [PullRequestSection.ID] { lock.withLock { _calls } }
    /// How many fetches had been cancelled by the time they finished.
    var cancelledCount: Int { lock.withLock { _cancelledCount } }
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
        respond(section, with: .success(SearchResults(pullRequests: pullRequests, nodeCount: pullRequests.count)))
    }

    /// Returns once `count` fetches are waiting to be released.
    func waitUntilWaiting(_ count: Int) async {
        await waitingCounter.waitUntil(count)
    }

    /// Lets every waiting fetch finish.
    func release() {
        let waiting = lock.withLock {
            let waiting = waiters
            waiters = []
            return waiting
        }
        waitingCounter.set(0)
        waiting.forEach { $0.resume() }
    }

    /// Lets the `count` fetches that started waiting last finish.
    func releaseNewest(_ count: Int) {
        let (waiting, remaining) = lock.withLock {
            let waiting = waiters.suffix(count)
            waiters.removeLast(waiting.count)
            return (waiting, waiters.count)
        }
        waitingCounter.set(remaining)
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
                let count = lock.withLock {
                    waiters.append(continuation)
                    return waiters.count
                }
                waitingCounter.set(count)
            }
        }
        let cancelled = Task.isCancelled
        let response = lock.withLock {
            if cancelled { _cancelledCount += 1 }
            _active -= 1
            return responses[section.id] ?? .success(SearchResults(pullRequests: [], nodeCount: 0))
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

    private let sleeperCounter = Counter()

    var requested: [Duration] { lock.withLock { _requested } }
    var sleeperCount: Int { lock.withLock { sleepers.count } }

    /// Returns once `count` sleeps are waiting to be fired.
    func waitUntilSleeping(_ count: Int) async {
        await sleeperCounter.waitUntil(count)
    }

    func sleep(_ duration: Duration) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let count = lock.withLock {
                _requested.append(duration)
                sleepers.append(continuation)
                return sleepers.count
            }
            sleeperCounter.set(count)
        }
    }

    /// Ends every sleep now waiting, as if its time had passed.
    func fire() {
        let waiting = lock.withLock {
            let waiting = sleepers
            sleepers = []
            return waiting
        }
        sleeperCounter.set(0)
        waiting.forEach { $0.resume() }
    }
}

/// A count that tasks can wait on, without polling: `waitUntil(n)` returns
/// as soon as the count equals `n`, or at once if it already does. A waiter
/// whose task is cancelled returns too, so a test that fails can't hang.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private var waiters: [UUID: (target: Int, continuation: CheckedContinuation<Void, Never>)] = [:]

    func set(_ newValue: Int) {
        let ready = lock.withLock {
            value = newValue
            let ready = waiters.filter { $0.value.target == newValue }
            ready.keys.forEach { waiters[$0] = nil }
            return ready.values.map(\.continuation)
        }
        ready.forEach { $0.resume() }
    }

    func waitUntil(_ target: Int) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let done = lock.withLock {
                    if value == target || Task.isCancelled { return true }
                    waiters[id] = (target, continuation)
                    return false
                }
                if done { continuation.resume() }
            }
        } onCancel: {
            let waiter = lock.withLock { waiters.removeValue(forKey: id) }
            waiter?.continuation.resume()
        }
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
