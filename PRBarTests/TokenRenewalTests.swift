import Foundation
import Testing
@testable import PRBar

// MARK: - Credential

struct CredentialTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func tokenWithoutRefreshTokenIsStoredBare() {
        let credential = Credential(accessToken: "gho_abc")
        #expect(credential.stored == "gho_abc")
        #expect(Credential(stored: "gho_abc") == credential)
        #expect(!credential.isRenewable)
    }

    @Test func existingItemsReadAsBareTokens() {
        for stored in ["ghp_classic", "github_pat_11ABC", "gho_oauth", "{not json", #"{"v": 2, "access_token": "x"}"#] {
            #expect(Credential(stored: stored) == Credential(accessToken: stored))
        }
    }

    @Test func renewableCredentialRoundTrips() {
        let credential = Credential(grant: renewableGrant("ghu_access", refresh: "ghr_refresh", now: now))
        #expect(credential.isRenewable)
        #expect(credential.stored.hasPrefix("{"))
        #expect(Credential(stored: credential.stored) == credential)
    }

    @Test func expiryChecks() {
        let credential = Credential(
            accessToken: "a", refreshToken: "r",
            expiresAt: now.addingTimeInterval(600), refreshTokenExpiresAt: now.addingTimeInterval(60)
        )
        #expect(credential.expiresSoon(now: now, margin: 600))
        #expect(!credential.expiresSoon(now: now, margin: 599))
        #expect(!credential.refreshTokenExpired(now: now))
        #expect(credential.refreshTokenExpired(now: now.addingTimeInterval(60)))
        #expect(!Credential(accessToken: "a").expiresSoon(now: now, margin: 1_000_000))
    }

    @Test func descriptionsHideBothTokens() {
        let credential = Credential(grant: renewableGrant("ghu_secret_access", refresh: "ghr_secret_refresh", now: now))
        var dumped = ""
        dump(credential, to: &dumped)
        for output in [String(describing: credential), String(reflecting: credential), dumped] {
            #expect(!output.contains("ghu_secret_access"))
            #expect(!output.contains("ghr_secret_refresh"))
        }
    }
}

// MARK: - TokenRenewer

struct TokenRenewerTests {
    let clock = ManualClock()

    private func renewable(_ access: String, _ refresh: String, expiresIn: TimeInterval = 8 * 3600) -> Credential {
        Credential(
            accessToken: access, refreshToken: refresh,
            expiresAt: clock.now.addingTimeInterval(expiresIn),
            refreshTokenExpiresAt: clock.now.addingTimeInterval(15_897_600)
        )
    }

    private func makeRenewer(_ store: any TokenStore, _ refresher: FakeTokenRefresher) -> TokenRenewer {
        let clock = self.clock
        return TokenRenewer(store: store, refresher: refresher, now: { clock.now })
    }

    private func stored(_ store: InMemoryTokenStore) throws -> Credential? {
        try store.read().map(Credential.init(stored:))
    }

    @Test func bareTokenIsNotRenewable() async {
        let store = InMemoryTokenStore(token: "gho_oauth")
        let refresher = FakeTokenRefresher()
        let renewer = makeRenewer(store, refresher)
        #expect(await renewer.renew(rejected: "gho_oauth") == .notRenewable)
        #expect(await renewer.tokenForLoad(current: "gho_oauth") == nil)
        #expect(refresher.sent.isEmpty)
    }

    @Test func noStoredTokenIsNotRenewable() async {
        let renewer = makeRenewer(InMemoryTokenStore(), FakeTokenRefresher())
        #expect(await renewer.renew(rejected: "x") == .notRenewable)
    }

    @Test func rejectedTokenIsRenewedAndSaved() async throws {
        let store = InMemoryTokenStore(token: renewable("a1", "r1").stored)
        let refresher = FakeTokenRefresher([.success(renewableGrant("a2", refresh: "r2", now: clock.now))])
        let renewer = makeRenewer(store, refresher)

        #expect(await renewer.renew(rejected: "a1") == .renewed("a2"))
        #expect(refresher.sent == ["r1"])
        let saved = try #require(try stored(store))
        #expect(saved.accessToken == "a2")
        #expect(saved.refreshToken == "r2")
    }

    @Test func tokenChangedSinceTheReadIsReturnedWithoutARefresh() async {
        let store = InMemoryTokenStore(token: renewable("a2", "r2").stored)
        let refresher = FakeTokenRefresher()
        let renewer = makeRenewer(store, refresher)
        #expect(await renewer.renew(rejected: "a1") == .renewed("a2"))
        #expect(await renewer.tokenForLoad(current: "a1") == "a2")
        #expect(refresher.sent.isEmpty)
    }

    @Test func tokenThatExpiresSoonIsRenewedBeforeALoad() async {
        let store = InMemoryTokenStore(token: renewable("a1", "r1", expiresIn: 5 * 60).stored)
        let refresher = FakeTokenRefresher([.success(renewableGrant("a2", refresh: "r2", now: clock.now))])
        let renewer = makeRenewer(store, refresher)
        #expect(await renewer.tokenForLoad(current: "a1") == "a2")
        #expect(refresher.sent == ["r1"])
    }

    @Test func tokenWithTimeLeftIsNotRenewed() async {
        let store = InMemoryTokenStore(token: renewable("a1", "r1", expiresIn: 3600).stored)
        let refresher = FakeTokenRefresher()
        let renewer = makeRenewer(store, refresher)
        #expect(await renewer.tokenForLoad(current: "a1") == nil)
        #expect(refresher.sent.isEmpty)
    }

    @Test func failedRenewalBeforeALoadKeepsTheCurrentToken() async {
        let store = InMemoryTokenStore(token: renewable("a1", "r1", expiresIn: 5 * 60).stored)
        let renewer = makeRenewer(store, FakeTokenRefresher([.failure(.unavailable("offline"))]))
        #expect(await renewer.tokenForLoad(current: "a1") == nil)
    }

    @Test func concurrentRenewalsShareOneRefresh() async {
        let store = InMemoryTokenStore(token: renewable("a1", "r1").stored)
        let refresher = FakeTokenRefresher([.success(renewableGrant("a2", refresh: "r2", now: clock.now))])
        refresher.isGated = true
        let renewer = makeRenewer(store, refresher)

        async let first = renewer.renew(rejected: "a1")
        await refresher.waitUntilWaiting(1)
        async let second = renewer.renew(rejected: "a1")
        // The second caller joins the running refresh rather than sending r1 again.
        try? await Task.sleep(for: .milliseconds(50))
        refresher.release()
        let outcomes = await [first, second]

        #expect(outcomes == [.renewed("a2"), .renewed("a2")])
        #expect(refresher.sent == ["r1"])
    }

    @Test func refusedRefreshTokenIsNeverSentAgain() async {
        let store = InMemoryTokenStore(token: renewable("a1", "r1").stored)
        let refresher = FakeTokenRefresher([.failure(.rejected(code: "bad_refresh_token"))])
        let renewer = makeRenewer(store, refresher)
        #expect(await renewer.renew(rejected: "a1") == .rejected)
        #expect(await renewer.renew(rejected: "a1") == .rejected)
        #expect(refresher.sent == ["r1"])
    }

    @Test func unavailableRefreshIsTriedAgainLater() async {
        let store = InMemoryTokenStore(token: renewable("a1", "r1").stored)
        let refresher = FakeTokenRefresher([
            .failure(.unavailable("HTTP 502")),
            .success(renewableGrant("a2", refresh: "r2", now: clock.now)),
        ])
        let renewer = makeRenewer(store, refresher)
        #expect(await renewer.renew(rejected: "a1") == .unavailable)
        #expect(await renewer.renew(rejected: "a1") == .renewed("a2"))
        #expect(refresher.sent == ["r1", "r1"])
    }

    @Test func expiredRefreshTokenIsNotSent() async {
        let credential = Credential(
            accessToken: "a1", refreshToken: "r1",
            expiresAt: clock.now.addingTimeInterval(-60), refreshTokenExpiresAt: clock.now.addingTimeInterval(-1)
        )
        let refresher = FakeTokenRefresher()
        let renewer = makeRenewer(InMemoryTokenStore(token: credential.stored), refresher)
        #expect(await renewer.renew(rejected: "a1") == .rejected)
        #expect(refresher.sent.isEmpty)
    }

    @Test func refreshThatEndsAfterASignOutSavesNothing() async throws {
        let store = InMemoryTokenStore(token: renewable("a1", "r1").stored)
        let refresher = FakeTokenRefresher([.success(renewableGrant("a2", refresh: "r2", now: clock.now))])
        refresher.isGated = true
        let renewer = makeRenewer(store, refresher)

        async let outcome = renewer.renew(rejected: "a1")
        await refresher.waitUntilWaiting(1)
        try store.delete()
        await renewer.reset()
        refresher.release()

        #expect(await outcome == .unavailable)
        #expect(try store.read() == nil)
    }

    @Test func refreshNeverOverwritesATokenSavedMeanwhile() async throws {
        let store = InMemoryTokenStore(token: renewable("a1", "r1").stored)
        let refresher = FakeTokenRefresher([.success(renewableGrant("a2", refresh: "r2", now: clock.now))])
        refresher.isGated = true
        let renewer = makeRenewer(store, refresher)

        async let outcome = renewer.renew(rejected: "a1")
        await refresher.waitUntilWaiting(1)
        try store.save("ghp_pasted")
        refresher.release()

        #expect(await outcome == .renewed("ghp_pasted"))
        #expect(try store.read() == "ghp_pasted")
    }

    @Test func keychainIsReadOnceUntilReset() async throws {
        let store = CountingTokenStore(token: renewable("a1", "r1", expiresIn: 3600).stored)
        let renewer = makeRenewer(store, FakeTokenRefresher())
        _ = await renewer.tokenForLoad(current: "a1")
        _ = await renewer.tokenForLoad(current: "a1")
        #expect(store.reads == 1)

        try store.save(renewable("b1", "s1", expiresIn: 3600).stored)
        await renewer.reset()
        #expect(await renewer.tokenForLoad(current: "a1") == "b1")
        #expect(store.reads == 2)
    }

    @Test func renewalThatCantBeSavedIsKeptAndSavedNextTime() async throws {
        let store = CountingTokenStore(token: renewable("a1", "r1").stored)
        store.failsSaves = true
        let refresher = FakeTokenRefresher([
            .success(renewableGrant("a2", refresh: "r2", now: clock.now)),
            .success(renewableGrant("a3", refresh: "r3", now: clock.now)),
        ])
        let renewer = makeRenewer(store, refresher)

        #expect(await renewer.renew(rejected: "a1") == .renewed("a2"))
        // The Keychain still holds a1, but the renewed token is used, and
        // the used refresh token is never sent again.
        #expect(await renewer.tokenForLoad(current: "a1") == "a2")
        #expect(await renewer.renew(rejected: "a1") == .renewed("a2"))

        store.failsSaves = false
        #expect(await renewer.renew(rejected: "a2") == .renewed("a3"))
        #expect(refresher.sent == ["r1", "r2"])
        #expect(try stored(store.inner)?.accessToken == "a3")
    }
}

/// An in-memory store that counts reads and can refuse to save.
private final class CountingTokenStore: TokenStore, @unchecked Sendable {
    let inner: InMemoryTokenStore
    private let lock = NSLock()
    private var _reads = 0
    private var _failsSaves = false

    init(token: String) {
        inner = InMemoryTokenStore(token: token)
    }

    var reads: Int { lock.withLock { _reads } }
    var failsSaves: Bool {
        get { lock.withLock { _failsSaves } }
        set { lock.withLock { _failsSaves = newValue } }
    }

    func save(_ token: String) throws {
        if failsSaves { throw KeychainTokenStore.KeychainError(status: -1) }
        try inner.save(token)
    }

    func read() throws -> String? {
        lock.withLock { _reads += 1 }
        return try inner.read()
    }

    func delete() throws {
        try inner.delete()
    }

    func replace(_ expected: String, with new: String) throws -> Bool {
        if failsSaves { throw KeychainTokenStore.KeychainError(status: -1) }
        return try inner.replace(expected, with: new)
    }
}

// MARK: - The store renews and retries

/// A client that answers 401 for the tokens in `rejected` and an empty list
/// otherwise, and records the token of each client made.
private final class TokenCheckingFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var _tokens: [String] = []
    let rejected: Set<String>

    init(rejected: Set<String>) { self.rejected = rejected }

    var tokens: [String] { lock.withLock { _tokens } }

    var make: @Sendable (String) -> any PullRequestFetching {
        { token in
            self.lock.withLock { self._tokens.append(token) }
            return Client(rejected: self.rejected.contains(token))
        }
    }

    private struct Client: PullRequestFetching {
        let rejected: Bool
        func fetch(_ section: PullRequestSection) async throws(GitHubError) -> SearchResults {
            if rejected { throw .unauthorized }
            return SearchResults(pullRequests: [], nodeCount: 0)
        }
    }
}

@MainActor
struct PullRequestStoreRenewalTests {
    let clock = ManualClock()

    private func makeStore(
        stored: String,
        rejected: Set<String>,
        refresher: FakeTokenRefresher
    ) -> (PullRequestStore, TokenCheckingFactory, InMemoryTokenStore) {
        let tokenStore = InMemoryTokenStore(token: stored)
        let factory = TokenCheckingFactory(rejected: rejected)
        let clock = self.clock
        let store = PullRequestStore(
            tokenStore: tokenStore,
            makeClient: factory.make,
            now: { clock.now },
            renewer: TokenRenewer(store: tokenStore, refresher: refresher, now: { clock.now })
        )
        return (store, factory, tokenStore)
    }

    private func renewable(_ access: String, _ refresh: String, expiresIn: TimeInterval = 8 * 3600) -> String {
        Credential(
            accessToken: access, refreshToken: refresh,
            expiresAt: clock.now.addingTimeInterval(expiresIn),
            refreshTokenExpiresAt: clock.now.addingTimeInterval(15_897_600)
        ).stored
    }

    @Test func rejectedTokenIsRenewedAndTheLoadRetried() async {
        let refresher = FakeTokenRefresher([.success(renewableGrant("a2", refresh: "r2", now: clock.now))])
        let (store, factory, _) = makeStore(stored: renewable("a1", "r1"), rejected: ["a1"], refresher: refresher)

        await store.refresh()

        #expect(factory.tokens == ["a1", "a2"])
        #expect(store.state(for: .reviewRequested).phase == .loaded)
        #expect(store.state(for: .authored).phase == .loaded)
        #expect(!store.needsNewToken)

        // The next load uses the renewed token straight away.
        await store.refresh()
        #expect(factory.tokens == ["a1", "a2", "a2"])
    }

    @Test func tokenThatExpiresSoonIsRenewedBeforeTheLoad() async {
        let refresher = FakeTokenRefresher([.success(renewableGrant("a2", refresh: "r2", now: clock.now))])
        let (store, factory, _) = makeStore(stored: renewable("a1", "r1", expiresIn: 60), rejected: [], refresher: refresher)
        await store.refresh()
        #expect(factory.tokens == ["a2"])
    }

    @Test func tokenThatCantRenewShowsOneBanner() async {
        let (store, factory, _) = makeStore(stored: "gho_oauth", rejected: ["gho_oauth"], refresher: FakeTokenRefresher())
        await store.refresh()
        #expect(factory.tokens == ["gho_oauth"])
        #expect(store.state(for: .reviewRequested).phase == .failed(.unauthorized))
        #expect(store.state(for: .authored).phase == .failed(.unauthorized))
        #expect(store.needsNewToken)
    }

    @Test func refusedRefreshShowsTheBanner() async {
        let refresher = FakeTokenRefresher([.failure(.rejected(code: "bad_refresh_token"))])
        let (store, _, _) = makeStore(stored: renewable("a1", "r1"), rejected: ["a1"], refresher: refresher)
        await store.refresh()
        #expect(store.needsNewToken)
    }

    @Test func renewalThatCantReachGitHubIsShownAsOffline() async {
        let refresher = FakeTokenRefresher([.failure(.unavailable("no response"))])
        let (store, _, _) = makeStore(stored: renewable("a1", "r1"), rejected: ["a1"], refresher: refresher)
        await store.refresh()
        #expect(store.state(for: .authored).phase == .failed(.offline))
        #expect(!store.needsNewToken)
    }

    @Test func refusedRefreshKeepsTheBannerOnTheNextLoad() async {
        let refresher = FakeTokenRefresher([.failure(.rejected(code: "bad_refresh_token"))])
        let (store, _, _) = makeStore(stored: renewable("a1", "r1"), rejected: ["a1"], refresher: refresher)
        await store.refresh()
        #expect(store.needsNewToken)

        // The refused refresh token is never sent again, so the next load
        // gets 401 and can't renew: the banner stays.
        await store.refresh()
        #expect(store.needsNewToken)
    }

    @Test func noBannerWithoutAToken() async {
        let (store, _, _) = makeStore(stored: "", rejected: [], refresher: FakeTokenRefresher())
        await store.refresh()
        #expect(store.tokenState == .missing)
        #expect(!store.needsNewToken)
    }

    @Test func signingInAgainClearsTheBanner() async throws {
        let (store, _, tokenStore) = makeStore(stored: "gho_old", rejected: ["gho_old"], refresher: FakeTokenRefresher())
        await store.refresh()
        #expect(store.needsNewToken)

        try tokenStore.save(Credential(grant: renewableGrant("a1", refresh: "r1", now: clock.now)).stored)
        await store.tokenDidChange()
        #expect(!store.needsNewToken)
        #expect(store.state(for: .authored).phase == .loaded)
    }
}

// MARK: - Settings

@MainActor
struct SignInAgainTests {
    @Test func signInWithARefreshTokenStoresItAndSignInAgainRunsWhileSignedIn() async throws {
        let defaults = TestDefaults("sign-in-again")
        let tokenStore = InMemoryTokenStore(token: "gho_old")
        defaults.defaults.set(TokenSource.signIn.rawValue, forKey: TokenSource.defaultsKey)
        let flow = FakeDeviceFlow()
        var changes = 0
        let settings = SettingsViewModel(
            store: tokenStore,
            signIn: SignInModel(flow: flow, urlOpener: FakeURLOpener(), pasteboard: FakePasteboard()),
            defaults: defaults.defaults
        ) { changes += 1 }
        settings.refresh()
        #expect(settings.storedTokenSource == .signIn)

        settings.signInAgain()
        await flow.waitUntilPolling(1)
        // The old token stays until GitHub grants the new one.
        #expect(try tokenStore.read() == "gho_old")
        #expect(settings.status == .stored)

        let running = try #require(settings.signIn.running)
        let grant = renewableGrant("ghu_new", refresh: "ghr_new", now: Date())
        flow.finishPoll(with: .success(grant))
        await running.value

        let stored = try #require(try tokenStore.read())
        #expect(Credential(stored: stored) == Credential(grant: grant))
        #expect(settings.tokenSource == .signIn)
        #expect(changes == 1)
    }
}
