import Foundation
import Testing
@testable import PRBar

@MainActor
struct PullRequestStoreTests {
    let factory = ClientFactory()
    let clock = ManualClock()

    var client: FakeClient { factory.client }

    func makeStore(token: String? = "ghp_test", tokenStore: (any TokenStore)? = nil) -> PullRequestStore {
        let clock = self.clock
        return PullRequestStore(
            tokenStore: tokenStore ?? InMemoryTokenStore(token: token),
            makeClient: factory.make,
            refreshInterval: .seconds(300),
            sleep: { try await clock.sleep($0) },
            now: { clock.now }
        )
    }

    // MARK: - Loading and sorting

    @Test func startsIdleAndReadsNothing() {
        let tokenStore = FlakyStore(token: "x")
        let store = makeStore(tokenStore: tokenStore)
        #expect(tokenStore.readCount == 0)
        #expect(store.tokenState == .unknown)
        #expect(store.state(for: .authored) == SectionState())
        #expect(store.reviewRequestedCount == nil)
    }

    @Test func loadsBothSectionsWithStoredToken() async {
        let store = makeStore(token: "ghp_test")
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        client.respond(.authored, with: [makePullRequest(id: "a1"), makePullRequest(id: "a2")])

        await store.refresh()

        #expect(factory.tokens == ["ghp_test"])
        #expect(Set(client.calls) == [PullRequestSection.reviewRequested.id, PullRequestSection.authored.id])
        #expect(store.tokenState == .present)
        #expect(store.state(for: .reviewRequested).phase == .loaded)
        #expect(store.state(for: .reviewRequested).pullRequests.map(\.id) == ["r1"])
        #expect(store.state(for: .authored).pullRequests.count == 2)
    }

    @Test func sortsByMostRecentlyUpdated() async {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let store = makeStore()
        client.respond(.authored, with: [
            makePullRequest(id: "old", updatedAt: base.addingTimeInterval(-3600)),
            makePullRequest(id: "new", updatedAt: base),
            makePullRequest(id: "mid", updatedAt: base.addingTimeInterval(-60)),
        ])
        await store.refresh()
        #expect(store.state(for: .authored).pullRequests.map(\.id) == ["new", "mid", "old"])
    }

    @Test func sectionsAreShownReviewRequestedFirst() {
        #expect(PullRequestStore.sections == [.reviewRequested, .authored])
        #expect(PullRequestStore.sections.map(\.title) == ["Review requested", "Authored by me"])
    }

    @Test func showsLoadingWhileFetching() async {
        let store = makeStore()
        client.isGated = true
        let refresh = Task { await store.refresh() }
        await waitUntil { client.waitingCount == 2 }
        #expect(store.isRefreshing)
        #expect(store.state(for: .reviewRequested).phase == .loading)
        #expect(store.state(for: .authored).phase == .loading)
        client.release()
        await refresh.value
        #expect(!store.isRefreshing)
        #expect(store.state(for: .authored).phase == .loaded)
    }

    // MARK: - Errors

    @Test(arguments: [
        (GitHubError.unauthorized, LoadError.unauthorized),
        (.rateLimited(resetAt: nil), .rateLimited(resetAt: nil)),
        (.transport("offline"), .offline),
        (.httpStatus(502), .other(GitHubError.httpStatus(502).description)),
    ])
    func eachErrorIsReported(error: GitHubError, expected: LoadError) async {
        let store = makeStore()
        client.respond(.reviewRequested, with: .failure(error))
        await store.refresh()
        #expect(store.state(for: .reviewRequested).phase == .failed(expected))
        #expect(store.state(for: .reviewRequested).results == nil)
        #expect(store.state(for: .authored).phase == .loaded)
    }

    @Test func failedRefreshKeepsLastLoadedPullRequests() async {
        let store = makeStore()
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1"), makePullRequest(id: "r2")])
        await store.refresh()

        client.respond(.reviewRequested, with: .failure(.transport("offline")))
        await store.refresh()

        let state = store.state(for: .reviewRequested)
        #expect(state.phase == .failed(.offline))
        #expect(state.pullRequests.map(\.id).sorted() == ["r1", "r2"])
        #expect(store.reviewRequestedCount == 2)

        // The next successful refresh clears the error.
        client.respond(.reviewRequested, with: [makePullRequest(id: "r3")])
        await store.refresh()
        #expect(store.state(for: .reviewRequested).phase == .loaded)
        #expect(store.state(for: .reviewRequested).pullRequests.map(\.id) == ["r3"])
    }

    @Test func keepsPartialErrors() async {
        let store = makeStore()
        let partial = PartialError(type: "FORBIDDEN", message: "Resource protected by organization SAML enforcement.")
        client.respond(.authored, with: .success(SearchResults(pullRequests: [makePullRequest(id: "a1")], partialErrors: [partial])))
        await store.refresh()
        let results = store.state(for: .authored).results
        #expect(results?.isPartial == true)
        #expect(results?.partialErrors == [partial])
        #expect(results?.pullRequests.map(\.id) == ["a1"])
    }

    @Test func noTokenMeansNothingIsFetched() async {
        let store = makeStore(token: nil)
        await store.refresh()
        #expect(store.tokenState == .missing)
        #expect(client.calls.isEmpty)
        #expect(factory.tokens.isEmpty)
        #expect(store.reviewRequestedCount == nil)
    }

    @Test func unreadableTokenIsReportedAndRetried() async {
        let tokenStore = FlakyStore(token: "ghp_x")
        tokenStore.failReads = true
        let store = makeStore(tokenStore: tokenStore)
        await store.refresh()
        #expect(store.tokenState == .unreadable)
        #expect(client.calls.isEmpty)

        tokenStore.failReads = false
        await store.refresh()
        #expect(store.tokenState == .present)
        #expect(client.calls.count == 2)
    }

    @Test func readsTheTokenOnceUntilItChanges() async {
        let tokenStore = FlakyStore(token: "ghp_x")
        let store = makeStore(tokenStore: tokenStore)
        await store.refresh()
        await store.refresh()
        #expect(tokenStore.readCount == 1)
        await store.tokenDidChange()
        #expect(tokenStore.readCount == 2)
    }

    // MARK: - Overlap

    @Test func overlappingRefreshesDoNotRunAtTheSameTime() async {
        let store = makeStore()
        client.isGated = true
        let first = Task { await store.refresh() }
        await waitUntil { client.waitingCount == 2 }
        let second = Task { await store.refresh() }
        let third = Task { await store.popoverOpened() }
        // Give the extra requests time to start fetching, if they were going to.
        for _ in 0..<50 { await Task.yield() }
        #expect(client.calls.count == 2)

        client.release()
        await first.value
        await second.value
        await third.value
        #expect(client.calls.count == 2)
        #expect(client.maxActive == 2)

        // Once finished, a new refresh runs.
        client.isGated = false
        await store.refresh()
        #expect(client.calls.count == 4)
    }

    // MARK: - Triggers

    @Test func popoverOpenRefreshes() async {
        let store = makeStore()
        await store.popoverOpened()
        #expect(client.calls.count == 2)

        // Reported again moments later: no second refresh.
        clock.now = clock.now.addingTimeInterval(2)
        await store.popoverOpened()
        #expect(client.calls.count == 2)

        clock.now = clock.now.addingTimeInterval(PullRequestStore.popoverRefreshThrottle)
        await store.popoverOpened()
        #expect(client.calls.count == 4)
    }

    @Test func manualRefreshAlwaysRuns() async {
        let store = makeStore()
        await store.refresh()
        await store.refresh()
        #expect(client.calls.count == 4)
    }

    @Test func timerRefreshesEveryInterval() async {
        let store = makeStore()
        store.startTimer()
        await waitUntil { clock.sleeperCount == 1 }
        #expect(clock.requested == [.seconds(300)])
        #expect(client.calls.isEmpty)

        clock.fire()
        await waitUntil { client.calls.count == 2 && clock.sleeperCount == 1 }
        #expect(client.calls.count == 2)

        clock.fire()
        await waitUntil { client.calls.count == 4 && clock.sleeperCount == 1 }
        #expect(client.calls.count == 4)
        #expect(clock.requested == [.seconds(300), .seconds(300), .seconds(300)])

        store.stopTimer()
        clock.fire()
        for _ in 0..<50 { await Task.yield() }
        #expect(client.calls.count == 4)
    }

    @Test func defaultIntervalIsFiveMinutes() {
        #expect(PullRequestStore.defaultRefreshInterval == .seconds(300))
    }

    // MARK: - Token changes

    @Test func savingANewTokenReloadsWithIt() async throws {
        let tokenStore = InMemoryTokenStore(token: nil)
        let store = makeStore(tokenStore: tokenStore)
        await store.refresh()
        #expect(store.tokenState == .missing)

        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        try tokenStore.save("ghp_new")
        await store.tokenDidChange()
        #expect(factory.tokens == ["ghp_new"])
        #expect(store.tokenState == .present)
        #expect(store.reviewRequestedCount == 1)
    }

    @Test func removingTheTokenClearsTheList() async throws {
        let tokenStore = InMemoryTokenStore(token: "ghp_old")
        let store = makeStore(tokenStore: tokenStore)
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        await store.refresh()
        #expect(store.reviewRequestedCount == 1)

        try tokenStore.delete()
        await store.tokenDidChange()
        #expect(store.tokenState == .missing)
        #expect(store.state(for: .reviewRequested) == SectionState())
        #expect(store.state(for: .authored) == SectionState())
        #expect(store.reviewRequestedCount == nil)
        #expect(client.calls.count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func tokenChangeCancelsTheRunningLoadAndReloadsAtOnce() async throws {
        let tokenStore = InMemoryTokenStore(token: "ghp_old")
        let store = makeStore(tokenStore: tokenStore)
        client.isGated = true
        let refresh = Task { await store.refresh() }
        await client.waitUntilWaiting(2)

        try tokenStore.save("ghp_new")
        let change = Task { await store.tokenDidChange() }
        // The new load starts while the old one's fetches are still waiting.
        await client.waitUntilWaiting(4)
        #expect(factory.tokens == ["ghp_old", "ghp_new"])
        #expect(store.isRefreshing)

        // The new load finishes first; the old one is still waiting.
        client.respond(.reviewRequested, with: [makePullRequest(id: "r3")])
        client.releaseNewest(2)
        await change.value
        #expect(store.state(for: .reviewRequested).pullRequests.map(\.id) == ["r3"])
        #expect(store.state(for: .reviewRequested).phase == .loaded)
        #expect(!store.isRefreshing)

        // The old load ends late, with results and an error: neither shows.
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1"), makePullRequest(id: "r2")])
        client.respond(.authored, with: .failure(.unauthorized))
        client.release()
        await refresh.value
        #expect(client.cancelledCount == 2)
        #expect(store.state(for: .reviewRequested).pullRequests.map(\.id) == ["r3"])
        #expect(store.state(for: .reviewRequested).phase == .loaded)
        #expect(store.state(for: .authored).phase == .loaded)
        #expect(!store.isRefreshing)
    }

    @Test(.timeLimit(.minutes(1)))
    func removingTheTokenDuringALoadClearsAtOnce() async throws {
        let tokenStore = InMemoryTokenStore(token: "ghp_old")
        let store = makeStore(tokenStore: tokenStore)
        client.isGated = true
        let refresh = Task { await store.refresh() }
        await client.waitUntilWaiting(2)

        // Returns while the old load's fetches are still waiting.
        try tokenStore.delete()
        await store.tokenDidChange()
        #expect(client.waitingCount == 2)
        #expect(store.tokenState == .missing)
        #expect(!store.isRefreshing)

        // The old load ends late: nothing it fetched shows.
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        client.respond(.authored, with: .failure(.unauthorized))
        client.release()
        await refresh.value
        #expect(client.cancelledCount == 2)
        #expect(store.tokenState == .missing)
        #expect(store.state(for: .reviewRequested) == SectionState())
        #expect(store.state(for: .authored) == SectionState())
        #expect(store.reviewRequestedCount == nil)
        #expect(!store.isRefreshing)
    }

    // MARK: - Keychain reads after a failed read

    func makeStoreWithUnreadableToken() async -> (PullRequestStore, FlakyStore) {
        let tokenStore = FlakyStore(token: "ghp_x")
        tokenStore.failReads = true
        let store = makeStore(tokenStore: tokenStore)
        await store.refresh()
        #expect(store.tokenState == .unreadable)
        #expect(tokenStore.readCount == 1)
        return (store, tokenStore)
    }

    @Test(.timeLimit(.minutes(1)))
    func timerTicksDoNotRereadAfterAFailedRead() async {
        let (store, tokenStore) = await makeStoreWithUnreadableToken()
        store.startTimer()
        for _ in 0..<3 {
            await clock.waitUntilSleeping(1)
            clock.fire()
        }
        // Sleeping again means the third tick's refresh has returned.
        await clock.waitUntilSleeping(1)
        store.stopTimer()
        #expect(clock.requested.count == 4)
        #expect(tokenStore.readCount == 1)
        #expect(store.tokenState == .unreadable)
        #expect(client.calls.isEmpty)
    }

    @Test func popoverOpensDoNotRereadAfterAFailedRead() async {
        let (store, tokenStore) = await makeStoreWithUnreadableToken()
        for _ in 0..<3 {
            clock.now = clock.now.addingTimeInterval(PullRequestStore.popoverRefreshThrottle + 1)
            await store.popoverOpened()
        }
        #expect(tokenStore.readCount == 1)
        #expect(store.tokenState == .unreadable)
    }

    @Test func manualRefreshRereadsAfterAFailedRead() async {
        let (store, tokenStore) = await makeStoreWithUnreadableToken()
        await store.refresh()
        #expect(tokenStore.readCount == 2)
        await store.refresh()
        #expect(tokenStore.readCount == 3)
        #expect(store.tokenState == .unreadable)
    }

    @Test func openingSettingsRereadsAfterAFailedRead() async {
        let (store, tokenStore) = await makeStoreWithUnreadableToken()
        await store.settingsOpened()
        #expect(tokenStore.readCount == 2)

        tokenStore.failReads = false
        await store.settingsOpened()
        #expect(tokenStore.readCount == 3)
        #expect(store.tokenState == .present)
        #expect(client.calls.count == 2)

        // With the token read, opening Settings reads nothing and loads nothing.
        await store.settingsOpened()
        #expect(tokenStore.readCount == 3)
        #expect(client.calls.count == 2)
    }

    @Test func tokenChangeRereadsAfterAFailedRead() async {
        let (store, tokenStore) = await makeStoreWithUnreadableToken()
        await store.tokenDidChange()
        #expect(tokenStore.readCount == 2)

        tokenStore.failReads = false
        await store.tokenDidChange()
        #expect(tokenStore.readCount == 3)
        #expect(store.tokenState == .present)
    }

    // MARK: - Menu bar count

    @Test func menuBarCountIsTheReviewRequestedCount() async {
        let store = makeStore()
        #expect(store.reviewRequestedCount == nil)
        client.respond(.reviewRequested, with: (1...3).map { makePullRequest(id: "r\($0)") })
        client.respond(.authored, with: (1...5).map { makePullRequest(id: "a\($0)") })
        await store.refresh()
        #expect(store.reviewRequestedCount == 3)
        #expect(MenuBarLabel.countText(reviewRequestCount: store.reviewRequestedCount) == "3")

        client.respond(.reviewRequested, with: [])
        await store.refresh()
        #expect(store.reviewRequestedCount == 0)
        #expect(MenuBarLabel.countText(reviewRequestCount: store.reviewRequestedCount) == nil)
    }

    @Test func menuBarCountIsUnknownUntilReviewRequestsLoad() async {
        let store = makeStore()
        client.respond(.reviewRequested, with: .failure(.unauthorized))
        await store.refresh()
        #expect(store.reviewRequestedCount == nil)
    }
}
