import Foundation
import Observation

/// Loads both sections with the stored token and keeps their state for the
/// popover and the menu bar count.
///
/// Only one refresh runs at a time: a refresh asked for while one is running
/// waits for that one instead of starting another. A token change is the
/// exception: it cancels the running load and starts a new one at once.
///
/// With a `renewer`, a token that expires soon is renewed before a load,
/// and a load GitHub answers with 401 renews the token and tries once more.
@MainActor
@Observable
final class PullRequestStore {
    /// The sections in the order the popover shows them.
    static let sections: [PullRequestSection] = [.reviewRequested, .authored]
    static let defaultRefreshInterval: Duration = .seconds(5 * 60)
    /// Opening the popover again within this time doesn't refresh again.
    static let popoverRefreshThrottle: TimeInterval = 10

    enum TokenState: Equatable {
        /// Not read yet, or the token changed since the last read.
        case unknown
        case missing
        case present
        /// The Keychain read failed.
        case unreadable
    }

    private(set) var tokenState: TokenState = .unknown
    private(set) var states: [PullRequestSection.ID: SectionState] = [:]
    /// Whether GitHub answered the last load that reached it for this token
    /// with 401. Kept while the next load runs, so the banner doesn't
    /// flicker, and through loads that never reach GitHub.
    private(set) var tokenRejected = false
    /// True while a refresh runs.
    private(set) var isRefreshing = false

    @ObservationIgnored private let tokenStore: any TokenStore
    @ObservationIgnored private let makeClient: @Sendable (String) -> any PullRequestFetching
    @ObservationIgnored private let refreshInterval: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    /// Whether the Mac is asleep: the timer skips its refresh then.
    @ObservationIgnored private let isAsleep: @MainActor () -> Bool
    /// Told about each load that finishes for the current token, and about
    /// token changes. The notifications model, in the app.
    @ObservationIgnored private let observer: (any PullRequestLoadObserving)?
    /// Renews the token; nil leaves the stored token as it is.
    @ObservationIgnored private let renewer: (any TokenRenewing)?

    /// The access token read last; nil until read. Never logged or shown.
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    /// Callers waiting for the running load. A token change hands them to
    /// the load that replaces it, so none waits on a cancelled load.
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    /// The load a token change cancelled last, so tests can wait for it to
    /// end. Nothing waits on it in the app.
    @ObservationIgnored private(set) var replacedLoad: Task<Void, Never>?
    /// Set by a manual refresh: the next load may read the Keychain again
    /// after a failed read.
    @ObservationIgnored private var retryTokenRead = false
    /// Bumped when the token changes, so a load started with the old token
    /// throws away what it fetched.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastRefreshStart: Date?
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(
        tokenStore: any TokenStore,
        makeClient: @escaping @Sendable (String) -> any PullRequestFetching,
        refreshInterval: Duration = PullRequestStore.defaultRefreshInterval,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() },
        isAsleep: @escaping @MainActor () -> Bool = { false },
        observer: (any PullRequestLoadObserving)? = nil,
        renewer: (any TokenRenewing)? = nil
    ) {
        self.tokenStore = tokenStore
        self.makeClient = makeClient
        self.refreshInterval = refreshInterval
        self.sleep = sleep
        self.now = now
        self.isAsleep = isAsleep
        self.observer = observer
        self.renewer = renewer
    }

    func state(for section: PullRequestSection) -> SectionState {
        states[section.id] ?? SectionState()
    }

    /// Whether GitHub rejected the token and it couldn't be renewed: the
    /// popover shows one banner asking for a new sign-in or token.
    var needsNewToken: Bool { tokenState == .present && tokenRejected }

    /// The number of pull requests waiting on the user's review, from the
    /// last successful load; nil before one or without a token.
    var reviewRequestedCount: Int? {
        guard tokenState == .present else { return nil }
        return state(for: .reviewRequested).results?.pullRequests.count
    }

    // MARK: - Refreshing

    /// A manual refresh: loads both sections. Returns when the load, or the
    /// one already running, has finished. After a failed Keychain read this
    /// reads the Keychain again, which the timer and popover opens don't.
    func refresh() async {
        retryTokenRead = true
        await load()
    }

    /// Call when the popover opens. Skips the refresh if one started
    /// moments ago, for example when the open is reported twice.
    func popoverOpened() async {
        if let lastRefreshStart, now().timeIntervalSince(lastRefreshStart) < Self.popoverRefreshThrottle {
            return
        }
        await load()
    }

    /// Call when Settings opens, with what the settings model read from the
    /// Keychain, so one open reads it once. After a failed read, takes that
    /// read as a retry: with a token the sections reload, with none they
    /// clear. Otherwise does nothing.
    func settingsOpened(tokenRead: Result<String?, any Error>) async {
        guard tokenState == .unreadable else { return }
        switch tokenRead {
        case .failure:
            return
        case .success(let read):
            guard let read, !read.isEmpty else {
                token = nil
                tokenState = .missing
                states = [:]
                tokenRejected = false
                observer?.resetBaseline()
                return
            }
            token = Credential(stored: read).accessToken
            await load()
        }
    }

    /// Call after the token is saved or removed. Cancels the load running
    /// with the old token, forgets that token and reloads at once: with a
    /// new token the sections load again, and with none they are cleared.
    func tokenDidChange() async {
        generation += 1
        if let inFlight {
            inFlight.cancel()
            replacedLoad = inFlight
        }
        inFlight = nil
        token = nil
        tokenState = .unknown
        states = [:]
        tokenRejected = false
        observer?.resetBaseline()
        // The renewer holds the old credential in memory.
        await renewer?.reset()
        await refresh()
    }

    /// Starts a load unless one is running, then waits for it. If a token
    /// change replaces the load, waits for the new one instead.
    private func load() async {
        if inFlight == nil {
            let generation = self.generation
            inFlight = Task {
                await loadOnce(generation: generation)
                // A token change replaced this load and owns the state now.
                guard generation == self.generation else { return }
                inFlight = nil
                isRefreshing = false
                let waiting = waiters
                waiters = []
                waiting.forEach { $0.resume() }
            }
            isRefreshing = true
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Refreshes every `refreshInterval` until `stopTimer()`, except while
    /// the Mac is asleep.
    func startTimer() {
        guard timer == nil else { return }
        let interval = refreshInterval
        let sleep = self.sleep
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                // A maintenance wake: nothing can load, and a renewal whose
                // answer is lost would spend the refresh token.
                if self.isAsleep() {
                    Log.load.notice("Skipped a refresh while the Mac sleeps")
                    continue
                }
                await self.load()
            }
        }
    }

    func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    /// One load of both sections for the token of `generation`. Does
    /// nothing, and changes no state, once a token change has replaced it.
    private func loadOnce(generation: Int) async {
        guard isCurrent(generation) else { return }
        lastRefreshStart = now()
        let retryTokenRead = self.retryTokenRead
        self.retryTokenRead = false

        if token == nil {
            // After a failed read, only a manual refresh, Settings opening
            // or a token change reads the Keychain again.
            if tokenState == .unreadable && !retryTokenRead { return }
            do {
                token = try tokenStore.read().map { Credential(stored: $0).accessToken }
            } catch {
                Log.auth.error("Couldn't read the token from the Keychain: \(Log.kind(of: error), privacy: .public)")
                tokenState = .unreadable
                return
            }
        }
        guard var token, !token.isEmpty else {
            self.token = nil
            tokenState = .missing
            states = [:]
            tokenRejected = false
            observer?.resetBaseline()
            return
        }
        tokenState = .present

        for section in Self.sections {
            states[section.id, default: SectionState()].phase = .loading
        }

        if let renewer, let renewed = await renewer.tokenForLoad(current: token) {
            guard isCurrent(generation) else { return }
            token = renewed
            self.token = renewed
        }

        var results = await fetchAll(with: token)
        // The token changed while loading: these results, and their errors,
        // are stale.
        guard isCurrent(generation) else { return }

        if let renewer, results.contains(where: Self.isUnauthorized) {
            let outcome = await renewer.renew(rejected: token)
            guard isCurrent(generation) else { return }
            switch outcome {
            case .renewed(let renewed) where renewed != token:
                token = renewed
                self.token = renewed
                results = await fetchAll(with: token)
                guard isCurrent(generation) else { return }
            case .unavailable:
                // The token may still renew once GitHub can be reached, so
                // this isn't yet a reason to sign in again.
                results = results.map { result -> Result<SearchResults, GitHubError> in
                    Self.isUnauthorized(result) ? .failure(.transport("Couldn't renew the token.")) : result
                }
            case .renewed, .notRenewable, .rejected:
                break
            }
        }
        Self.log(results)

        var loaded: [PullRequestSection.ID: SearchResults] = [:]
        for (section, result) in zip(Self.sections, results) {
            var state = self.state(for: section)
            switch result {
            case .success(let results):
                let sorted = SectionState.sorted(results)
                state.results = sorted
                state.phase = .loaded
                loaded[section.id] = sorted
            case .failure(let error):
                state.phase = .failed(LoadError(error))
            }
            states[section.id] = state
        }
        updateTokenRejected(from: results)
        // Only sections that loaded, from a load still current.
        observer?.pullRequestsLoaded(loaded)
    }

    /// Sets `tokenRejected` from what GitHub said about the token. A 401
    /// rejects it; only a section that loaded shows GitHub accepts it. A
    /// load where no section got that far, such as one with no network,
    /// says nothing about the token and leaves the flag as it was.
    private func updateTokenRejected(from results: [Result<SearchResults, GitHubError>]) {
        if results.contains(where: Self.isUnauthorized) {
            if !tokenRejected {
                Log.auth.error("GitHub rejected the token (HTTP 401)")
            }
            tokenRejected = true
        } else if results.contains(where: { if case .success = $0 { true } else { false } }) {
            if tokenRejected {
                Log.auth.notice("GitHub accepts the token again")
            }
            tokenRejected = false
        }
    }

    /// Both sections, at the same time, with `token`.
    private func fetchAll(with token: String) async -> [Result<SearchResults, GitHubError>] {
        let client = makeClient(token)
        async let first = Self.load(Self.sections[0], with: client)
        async let second = Self.load(Self.sections[1], with: client)
        return await [first, second]
    }

    private nonisolated static func isUnauthorized(_ result: Result<SearchResults, GitHubError>) -> Bool {
        if case .failure(.unauthorized) = result { return true }
        return false
    }

    /// Counts and error kinds only: never titles or repositories.
    private static func log(_ results: [Result<SearchResults, GitHubError>]) {
        for (section, result) in zip(sections, results) {
            switch result {
            case .success(let results):
                Log.load.notice("\(section.id, privacy: .public): \(results.pullRequests.count, privacy: .public) pull requests, \(results.partialErrors.count, privacy: .public) partial errors")
            case .failure(let error):
                Log.load.error("\(section.id, privacy: .public) failed: \(error.logKind, privacy: .public)")
            }
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == self.generation && !Task.isCancelled
    }

    private nonisolated static func load(
        _ section: PullRequestSection,
        with client: any PullRequestFetching
    ) async -> Result<SearchResults, GitHubError> {
        do {
            return .success(try await client.fetch(section))
        } catch {
            return .failure(error)
        }
    }
}
