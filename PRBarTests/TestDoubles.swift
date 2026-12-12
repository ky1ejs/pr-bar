import Foundation
@testable import PRBar

extension LiveServices {
    /// Fakes for every service a `.live` `AppModel` reaches, so no test
    /// reaches SMAppService, UNUserNotificationCenter, the app's defaults,
    /// GitHub's device flow, the browser, the clipboard or Sparkle.
    @MainActor
    static func fakes(
        defaults: TestDefaults,
        tokenStore: any TokenStore = InMemoryTokenStore(),
        loginItem: any LoginItemService = InertLoginItem(),
        center: any UserNotificationCenter = FakeNotificationCenter(),
        deviceFlow: any DeviceFlowing = FakeDeviceFlow(),
        urlOpener: any URLOpener = FakeURLOpener(),
        pasteboard: any PasteboardWriter = FakePasteboard(),
        tokenRefresher: any TokenRefreshing = FakeTokenRefresher(),
        logSaver: any LogFileSaving = InertLogSaver(),
        makeUpdater: @escaping @MainActor () -> any AppUpdater = { FakeUpdater() }
    ) -> LiveServices {
        LiveServices(
            tokenStore: tokenStore, loginItem: loginItem, notificationCenter: center, defaults: defaults.defaults,
            deviceFlow: deviceFlow, urlOpener: urlOpener, pasteboard: pasteboard,
            tokenRefresher: tokenRefresher, logSaver: logSaver, makeUpdater: makeUpdater
        )
    }
}

/// A device flow that never reaches GitHub. `requestCode()` answers from a
/// script, in order, then repeats the last answer. `pollForToken` waits
/// until the test finishes it, and ends with `.cancelled` at once when its
/// task is cancelled, as `DeviceFlow` does. With `ignoresCancellation`, a
/// poll keeps waiting after its task is cancelled and returns whatever the
/// test finishes it with: a grant that arrives late, as from a real flow
/// whose cancellation lands after its last check.
final class FakeDeviceFlow: DeviceFlowing, @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [Result<DeviceAuthorization, DeviceFlowError>]
    private let ignoresCancellation: Bool
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Result<AccessGrant, DeviceFlowError>, Never>)] = []
    private var _requestCount = 0
    private var _pollCount = 0
    private var _cancelledPolls = 0
    private var _polledCodes: [String] = []
    private let waitingCounter = Counter()

    static func authorization(
        userCode: String = "WDJB-MJHT",
        expiresAt: Date = Date(timeIntervalSince1970: 1_800_000_900),
        verificationURL: URL = URL(string: "https://github.com/login/device")!
    ) -> DeviceAuthorization {
        DeviceAuthorization(
            deviceCode: "device-\(userCode)",
            userCode: userCode,
            verificationURL: verificationURL,
            expiresAt: expiresAt,
            interval: .seconds(5)
        )
    }

    init(
        codes: [Result<DeviceAuthorization, DeviceFlowError>] = [.success(FakeDeviceFlow.authorization())],
        ignoresCancellation: Bool = false
    ) {
        precondition(!codes.isEmpty)
        self.codes = codes
        self.ignoresCancellation = ignoresCancellation
    }

    var requestCount: Int { lock.withLock { _requestCount } }
    var pollCount: Int { lock.withLock { _pollCount } }
    /// Polls that ended because their task was cancelled.
    var cancelledPolls: Int { lock.withLock { _cancelledPolls } }
    /// The user code of each authorization polled for, in order.
    var polledCodes: [String] { lock.withLock { _polledCodes } }

    /// Returns once `count` polls are waiting to be finished.
    func waitUntilPolling(_ count: Int) async {
        await waitingCounter.waitUntil(count)
    }

    /// Ends the poll that started waiting first.
    func finishPoll(with result: Result<AccessGrant, DeviceFlowError>) {
        let (first, remaining) = lock.withLock {
            let first = waiting.isEmpty ? nil : waiting.removeFirst()
            return (first, waiting.count)
        }
        precondition(first != nil, "No poll is waiting")
        waitingCounter.set(remaining)
        first?.continuation.resume(returning: result)
    }

    func requestCode() async throws(DeviceFlowError) -> DeviceAuthorization {
        let result = lock.withLock {
            _requestCount += 1
            return codes.count > 1 ? codes.removeFirst() : codes[0]
        }
        return try result.get()
    }

    func pollForToken(_ authorization: DeviceAuthorization) async throws(DeviceFlowError) -> AccessGrant {
        let id = UUID()
        lock.withLock {
            _pollCount += 1
            _polledCodes.append(authorization.userCode)
        }
        let ignoresCancellation = self.ignoresCancellation
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let count: Int? = lock.withLock {
                    if Task.isCancelled && !ignoresCancellation {
                        _cancelledPolls += 1
                        return nil
                    }
                    waiting.append((id, continuation))
                    return waiting.count
                }
                if let count {
                    waitingCounter.set(count)
                } else {
                    continuation.resume(returning: .failure(.cancelled))
                }
            }
        } onCancel: {
            if ignoresCancellation { return }
            let (cancelled, remaining) = lock.withLock {
                guard let index = waiting.firstIndex(where: { $0.id == id }) else {
                    return (nil as CheckedContinuation<Result<AccessGrant, DeviceFlowError>, Never>?, waiting.count)
                }
                _cancelledPolls += 1
                return (waiting.remove(at: index).continuation, waiting.count)
            }
            if let cancelled {
                waitingCounter.set(remaining)
                cancelled.resume(returning: .failure(.cancelled))
            }
        }
        return try result.get()
    }
}

/// An updater that never reaches Sparkle or the network. Counts what the app
/// asks of it.
@MainActor
final class FakeUpdater: AppUpdater {
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = true {
        didSet { automaticSets.append(automaticallyChecksForUpdates) }
    }
    var onChange: (() -> Void)?
    private(set) var startCount = 0
    private(set) var checkCount = 0
    /// Every value the app set `automaticallyChecksForUpdates` to.
    private(set) var automaticSets: [Bool] = []

    init() {}

    func start() { startCount += 1 }
    func checkForUpdates() { checkCount += 1 }
}

/// Records the URLs it was asked to open, and opens nothing.
@MainActor
final class FakeURLOpener: URLOpener {
    private(set) var opened: [URL] = []
    func open(_ url: URL) { opened.append(url) }
}

/// Records what was copied, and never touches the real clipboard.
@MainActor
final class FakePasteboard: PasteboardWriter {
    private(set) var copied: [String] = []
    func copy(_ text: String) { copied.append(text) }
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

/// A refresher that answers from a script, in order, then repeats the last
/// answer, and records every refresh token sent. With `isGated`, each
/// refresh waits until the test releases it.
final class FakeTokenRefresher: TokenRefreshing, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [Result<AccessGrant, TokenRefreshError>]
    private var _sent: [String] = []
    private var _isGated = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let waitingCounter = Counter()

    init(_ script: [Result<AccessGrant, TokenRefreshError>] = [.failure(.unavailable("not scripted"))]) {
        precondition(!script.isEmpty)
        self.script = script
    }

    /// The refresh tokens sent, in order.
    var sent: [String] { lock.withLock { _sent } }

    var isGated: Bool {
        get { lock.withLock { _isGated } }
        set { lock.withLock { _isGated = newValue } }
    }

    /// Returns once `count` refreshes are waiting to be released.
    func waitUntilWaiting(_ count: Int) async {
        await waitingCounter.waitUntil(count)
    }

    /// Lets every waiting refresh finish.
    func release() {
        let waiting = lock.withLock {
            let waiting = waiters
            waiters = []
            return waiting
        }
        waitingCounter.set(0)
        waiting.forEach { $0.resume() }
    }

    func refresh(refreshToken: String) async throws(TokenRefreshError) -> AccessGrant {
        let gated = lock.withLock {
            _sent.append(refreshToken)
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
        let result = lock.withLock { script.count > 1 ? script.removeFirst() : script[0] }
        return try result.get()
    }
}

/// An expiring grant: an access token that expires in eight hours
/// and a refresh token that expires in six months, from `now`.
func renewableGrant(_ accessToken: String, refresh refreshToken: String, now: Date) -> AccessGrant {
    AccessGrant(
        accessToken: accessToken,
        scopes: ["repo"],
        refreshToken: refreshToken,
        expiresAt: now.addingTimeInterval(8 * 3600),
        refreshTokenExpiresAt: now.addingTimeInterval(15_897_600)
    )
}

/// A flag the main actor reads and sets, such as whether the Mac sleeps.
@MainActor
final class MainActorFlag {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}
