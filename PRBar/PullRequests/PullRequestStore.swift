import Foundation
import Observation

/// Loads both sections with the stored token and keeps their state for the
/// popover and the menu bar count.
///
/// Only one refresh runs at a time: a refresh asked for while one is running
/// waits for that one instead of starting another.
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
    /// True while a refresh runs.
    private(set) var isRefreshing = false

    @ObservationIgnored private let tokenStore: any TokenStore
    @ObservationIgnored private let makeClient: @Sendable (String) -> any PullRequestFetching
    @ObservationIgnored private let refreshInterval: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let now: @Sendable () -> Date

    /// The token read last; nil until read. Never logged or shown.
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    @ObservationIgnored private var reloadRequested = false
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
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.tokenStore = tokenStore
        self.makeClient = makeClient
        self.refreshInterval = refreshInterval
        self.sleep = sleep
        self.now = now
    }

    func state(for section: PullRequestSection) -> SectionState {
        states[section.id] ?? SectionState()
    }

    /// The number of pull requests waiting on the user's review, from the
    /// last successful load; nil before one or without a token.
    var reviewRequestedCount: Int? {
        guard tokenState == .present else { return nil }
        return state(for: .reviewRequested).results?.pullRequests.count
    }

    // MARK: - Refreshing

    /// Loads both sections. Returns when the load, or the one already
    /// running, has finished.
    func refresh() async {
        if let inFlight {
            await inFlight.value
            return
        }
        let task = Task {
            repeat {
                reloadRequested = false
                await loadOnce()
            } while reloadRequested
            inFlight = nil
            isRefreshing = false
        }
        inFlight = task
        isRefreshing = true
        await task.value
    }

    /// Call when the popover opens. Skips the refresh if one started
    /// moments ago, for example when the open is reported twice.
    func popoverOpened() async {
        if let lastRefreshStart, now().timeIntervalSince(lastRefreshStart) < Self.popoverRefreshThrottle {
            return
        }
        await refresh()
    }

    /// Call after the token is saved or removed. Forgets the old token and
    /// reloads: with a new token the sections load again, and with none they
    /// are cleared.
    func tokenDidChange() async {
        generation += 1
        token = nil
        tokenState = .unknown
        states = [:]
        if inFlight != nil {
            reloadRequested = true
        }
        await refresh()
    }

    /// Refreshes every `refreshInterval` until `stopTimer()`.
    func startTimer() {
        guard timer == nil else { return }
        let interval = refreshInterval
        let sleep = self.sleep
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                await self.refresh()
            }
        }
    }

    func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func loadOnce() async {
        lastRefreshStart = now()
        let generation = self.generation

        if token == nil {
            do {
                token = try tokenStore.read()
            } catch {
                tokenState = .unreadable
                return
            }
        }
        guard let token, !token.isEmpty else {
            self.token = nil
            tokenState = .missing
            states = [:]
            return
        }
        tokenState = .present

        for section in Self.sections {
            states[section.id, default: SectionState()].phase = .loading
        }

        let client = makeClient(token)
        async let first = Self.load(Self.sections[0], with: client)
        async let second = Self.load(Self.sections[1], with: client)
        let results = await [first, second]

        // The token changed while loading: these results are stale.
        guard generation == self.generation else { return }

        for (section, result) in zip(Self.sections, results) {
            var state = self.state(for: section)
            switch result {
            case .success(let results):
                state.results = SectionState.sorted(results)
                state.phase = .loaded
            case .failure(let error):
                state.phase = .failed(LoadError(error))
            }
            states[section.id] = state
        }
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
