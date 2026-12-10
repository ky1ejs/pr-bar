import Foundation
import Testing
@testable import PRBar

/// A notification centre that records what the app asks of it.
final class FakeNotificationCenter: UserNotificationCenter, @unchecked Sendable {
    private let lock = NSLock()
    private var _status: NotificationAuthorization
    private var _statusAfterRequest: NotificationAuthorization
    private var _statusReads = 0
    private var _requests = 0
    private var _activations = 0
    private var _posted: [PullRequestNotification] = []

    init(status: NotificationAuthorization = .authorized, statusAfterRequest: NotificationAuthorization = .authorized) {
        _status = status
        _statusAfterRequest = statusAfterRequest
    }

    var status: NotificationAuthorization {
        get { lock.withLock { _status } }
        set { lock.withLock { _status = newValue } }
    }
    var statusReads: Int { lock.withLock { _statusReads } }
    var requests: Int { lock.withLock { _requests } }
    var activations: Int { lock.withLock { _activations } }
    var posted: [PullRequestNotification] { lock.withLock { _posted } }
    /// Every call of any kind, to check that nothing touched the centre.
    var touches: Int { lock.withLock { _statusReads + _requests + _activations + _posted.count } }

    @MainActor func activate() { lock.withLock { _activations += 1 } }

    func authorizationStatus() async -> NotificationAuthorization {
        lock.withLock {
            _statusReads += 1
            return _status
        }
    }

    func requestAuthorization() async {
        lock.withLock {
            _requests += 1
            if _status == .notDetermined { _status = _statusAfterRequest }
        }
    }

    func post(_ notification: PullRequestNotification) async {
        lock.withLock { _posted.append(notification) }
    }
}

/// A defaults suite apart from the app's, so tests never write the app's real
/// defaults. Its name is an absolute path, which makes the preferences system
/// keep it in a new folder in the user's temporary directory instead of in
/// `~/Library/Preferences`. `removePersistentDomain(forName:)` alone empties a
/// suite but leaves its file behind, so when the test ends the suite is
/// emptied and its folder deleted.
final class TestDefaults {
    let name: String
    let defaults: UserDefaults
    let folder: URL

    init(_ name: String) {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("dev.kylejs.prbar.tests.\(name).\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.name = folder.appendingPathComponent("defaults").path
        defaults = UserDefaults(suiteName: self.name)!
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
@Suite(.serialized)
struct NotificationsModelTests {
    let center = FakeNotificationCenter()
    let testDefaults = TestDefaults("model")

    func makeModel(center: FakeNotificationCenter? = nil) -> NotificationsModel {
        NotificationsModel(center: center ?? self.center, defaults: testDefaults.defaults)
    }

    func load(_ model: NotificationsModel, review: [String], authored: [String: CIStatus] = [:]) async {
        model.pullRequestsLoaded([
            PullRequestSection.reviewRequested.id: SearchResults(pullRequests: review.map { makePullRequest(id: $0) }, nodeCount: review.count),
            PullRequestSection.authored.id: SearchResults(
                pullRequests: authored.sorted { $0.key < $1.key }.map { makePullRequest(id: $0.key, ciStatus: $0.value) },
                nodeCount: authored.count
            ),
        ])
        await model.pendingWork?.value
    }

    // MARK: - Setting

    @Test func onByDefault() {
        #expect(makeModel().isEnabled)
    }

    @Test func toggleIsSavedInTheInjectedDefaults() {
        let model = makeModel()
        model.setEnabled(false)
        #expect(!model.isEnabled)
        #expect(testDefaults.defaults.object(forKey: NotificationsModel.enabledKey) as? Bool == false)
        #expect(!makeModel().isEnabled)
        model.setEnabled(true)
        #expect(makeModel().isEnabled)
    }

    @Test func creatingTheModelTouchesNothing() {
        let model = makeModel()
        #expect(center.touches == 0)
        #expect(model.authorization == nil)
    }

    @Test func testDefaultsAreKeptInTheirOwnFolder() {
        let model = makeModel()
        model.setEnabled(false)
        testDefaults.defaults.synchronize()
        let file = testDefaults.folder.appendingPathComponent("defaults.plist")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(testDefaults.name.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    // MARK: - Posting

    @Test func postsTheNotificationsTheTrackerReturns() async {
        let model = makeModel()
        await load(model, review: ["r1"], authored: ["a1": .success])
        #expect(center.posted.isEmpty)

        await load(model, review: ["r1", "r2"], authored: ["a1": .failure])
        #expect(center.posted.map(\.id) == ["reviewRequested-r2", "checksFailed-a1"])
        let review = center.posted[0]
        #expect(review.title == "Review requested")
        #expect(review.body == "octo/repo#1: PR r2")
        #expect(review.url == URL(string: "https://github.com/octo/repo/pull/1")!)
        #expect(center.posted[1].title == "Checks failed")
    }

    @Test func toggledOffPostsNothingAndAsksNothing() async {
        let center = FakeNotificationCenter(status: .notDetermined)
        let model = makeModel(center: center)
        model.setEnabled(false)
        await load(model, review: ["r1"])
        await load(model, review: ["r1", "r2"], authored: ["a1": .failure])
        #expect(center.posted.isEmpty)
        #expect(center.requests == 0)
        #expect(center.statusReads == 0)
    }

    @Test func changesWhileOffAreNotPostedAfterTurningOn() async {
        let model = makeModel()
        await load(model, review: ["r1"])
        model.setEnabled(false)
        await load(model, review: ["r1", "r2"])
        model.setEnabled(true)
        await load(model, review: ["r1", "r2"])
        #expect(center.posted.isEmpty)
        await load(model, review: ["r1", "r2", "r3"])
        #expect(center.posted.map(\.id) == ["reviewRequested-r3"])
    }

    @Test func resetBaselineMakesTheNextLoadSilent() async {
        let model = makeModel()
        await load(model, review: ["r1"])
        model.resetBaseline()
        await load(model, review: ["r1", "r2"], authored: ["a1": .failure])
        #expect(center.posted.isEmpty)
    }

    // MARK: - Authorization

    @Test func authorizationIsRequestedTheFirstTimeSomethingIsPosted() async {
        let center = FakeNotificationCenter(status: .notDetermined, statusAfterRequest: .authorized)
        let model = makeModel(center: center)
        // A baseline and an unchanged load need no authorization.
        await load(model, review: ["r1"])
        await load(model, review: ["r1"])
        #expect(center.requests == 0)

        await load(model, review: ["r1", "r2"])
        #expect(center.requests == 1)
        #expect(center.posted.map(\.id) == ["reviewRequested-r2"])
        #expect(model.authorization == .authorized)

        await load(model, review: ["r1", "r2", "r3"])
        #expect(center.requests == 1)
        #expect(center.posted.count == 2)
    }

    @Test func deniedAuthorizationPostsNothingAndSettingsSaysSo() async {
        let center = FakeNotificationCenter(status: .notDetermined, statusAfterRequest: .denied)
        let model = makeModel(center: center)
        let settings = SettingsViewModel(store: InMemoryTokenStore(), notifications: model)
        await load(model, review: ["r1"])
        await load(model, review: ["r1", "r2"])
        #expect(center.requests == 1)
        #expect(center.posted.isEmpty)
        #expect(model.isDenied)
        #expect(settings.notifications.isDenied)

        // Not asked again once denied.
        await load(model, review: ["r1", "r2", "r3"])
        #expect(center.requests == 1)
        #expect(center.posted.isEmpty)
    }

    @Test func openingSettingsReadsTheAuthorizationStatus() async {
        let center = FakeNotificationCenter(status: .denied)
        let model = makeModel(center: center)
        let settings = SettingsViewModel(store: InMemoryTokenStore(), notifications: model)
        #expect(center.statusReads == 0)
        settings.refresh()
        await model.pendingWork?.value
        #expect(center.statusReads == 1)
        #expect(model.isDenied)

        // Allowed in System Settings, then the popover opens again.
        center.status = .authorized
        settings.popoverOpened(settingsShowing: true)
        await model.pendingWork?.value
        #expect(!model.isDenied)
        #expect(center.requests == 0)
    }

    // MARK: - App wiring

    @Test func liveAppModelTouchesNoCentreAtInit() {
        let app = AppModel(mode: .live, live: .fakes(defaults: testDefaults, center: center))
        #expect(center.touches == 0)
        #expect(app.settings.notifications === app.notifications)
    }

    @Test func nonLiveModesIgnoreTheLiveCentre() async {
        let app = AppModel(mode: .testHost, live: .fakes(defaults: testDefaults, center: center))
        app.start()
        app.settings.refresh()
        app.notifications.pullRequestsLoaded([PullRequestSection.reviewRequested.id: SearchResults(pullRequests: [], nodeCount: 0)])
        app.notifications.pullRequestsLoaded([PullRequestSection.reviewRequested.id: SearchResults(pullRequests: [makePullRequest(id: "r1")], nodeCount: 1)])
        await app.notifications.pendingWork?.value
        #expect(center.touches == 0)
    }
}

/// The store feeding the notifications model: only successful, current loads count.
@MainActor
@Suite(.serialized)
struct StoreNotificationTests {
    let factory = ClientFactory()
    let center = FakeNotificationCenter()
    let testDefaults = TestDefaults("store")

    var client: FakeClient { factory.client }

    func make(tokenStore: InMemoryTokenStore = InMemoryTokenStore(token: "ghp_test")) -> (PullRequestStore, NotificationsModel) {
        let model = NotificationsModel(center: center, defaults: testDefaults.defaults)
        let store = PullRequestStore(tokenStore: tokenStore, makeClient: factory.make, observer: model)
        return (store, model)
    }

    func refresh(_ store: PullRequestStore, _ model: NotificationsModel) async {
        await store.refresh()
        await model.pendingWork?.value
    }

    @Test func firstLoadAfterLaunchPostsNothing() async {
        let (store, model) = make()
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        client.respond(.authored, with: [makePullRequest(id: "a1", ciStatus: .failure)])
        await refresh(store, model)
        #expect(center.posted.isEmpty)

        client.respond(.reviewRequested, with: [makePullRequest(id: "r1"), makePullRequest(id: "r2")])
        await refresh(store, model)
        #expect(center.posted.map(\.id) == ["reviewRequested-r2"])
    }

    @Test func failedRefreshPostsNothingAndKeepsTheBaseline() async {
        let (store, model) = make()
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        client.respond(.authored, with: [makePullRequest(id: "a1", ciStatus: .failure)])
        await refresh(store, model)

        client.respond(.reviewRequested, with: .failure(.transport("offline")))
        client.respond(.authored, with: .failure(.transport("offline")))
        await refresh(store, model)
        #expect(center.posted.isEmpty)
        #expect(model.tracker.reviewRequested == ["r1"])
        #expect(model.tracker.failingChecks == ["a1"])

        // Back online with the same lists: nothing is new.
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        client.respond(.authored, with: [makePullRequest(id: "a1", ciStatus: .failure)])
        await refresh(store, model)
        #expect(center.posted.isEmpty)
    }

    @Test func partlyFailedRefreshNotifiesOnlyForTheSectionThatLoaded() async {
        let (store, model) = make()
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        client.respond(.authored, with: [makePullRequest(id: "a1", ciStatus: .success)])
        await refresh(store, model)

        client.respond(.reviewRequested, with: .failure(.rateLimited(resetAt: nil)))
        client.respond(.authored, with: [makePullRequest(id: "a1", ciStatus: .failure)])
        await refresh(store, model)
        #expect(center.posted.map(\.id) == ["checksFailed-a1"])
        #expect(model.tracker.reviewRequested == ["r1"])

        // The failed section loads again unchanged: still nothing for it.
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        await refresh(store, model)
        #expect(center.posted.map(\.id) == ["checksFailed-a1"])
    }

    @Test func firstLoadAfterATokenChangePostsNothing() async throws {
        let tokenStore = InMemoryTokenStore(token: "ghp_old")
        let (store, model) = make(tokenStore: tokenStore)
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        await refresh(store, model)

        try tokenStore.save("ghp_new")
        client.respond(.reviewRequested, with: [makePullRequest(id: "r2")])
        client.respond(.authored, with: [makePullRequest(id: "a1", ciStatus: .failure)])
        await store.tokenDidChange()
        await model.pendingWork?.value
        #expect(center.posted.isEmpty)
        #expect(model.tracker.reviewRequested == ["r2"])
    }

    @Test func removingTheTokenResetsTheBaseline() async throws {
        let tokenStore = InMemoryTokenStore(token: "ghp_old")
        let (store, model) = make(tokenStore: tokenStore)
        await refresh(store, model)
        #expect(model.tracker.reviewRequested == [])
        try tokenStore.delete()
        await store.tokenDidChange()
        #expect(model.tracker == NotificationTracker())
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoadReplacedByATokenChangeFeedsNothing() async throws {
        let tokenStore = InMemoryTokenStore(token: "ghp_old")
        let (store, model) = make(tokenStore: tokenStore)
        await refresh(store, model)

        // A load with the old token hangs.
        client.isGated = true
        let oldRefresh = Task { await store.refresh() }
        await client.waitUntilWaiting(2)

        // The token changes; the new load sets the baseline.
        try tokenStore.save("ghp_new")
        let change = Task { await store.tokenDidChange() }
        await client.waitUntilWaiting(4)
        client.releaseNewest(2)
        await change.value
        await oldRefresh.value
        #expect(model.tracker.reviewRequested == [])

        // The old load ends late with new pull requests: no notification,
        // and the baseline is unchanged.
        client.respond(.reviewRequested, with: [makePullRequest(id: "r1")])
        client.respond(.authored, with: [makePullRequest(id: "a1", ciStatus: .failure)])
        let replaced = try #require(store.replacedLoad)
        client.release()
        await replaced.value
        await model.pendingWork?.value
        #expect(center.posted.isEmpty)
        #expect(model.tracker.reviewRequested == [])
        #expect(model.tracker.failingChecks == [])

        // The next current load does notify for them.
        client.isGated = false
        await refresh(store, model)
        #expect(center.posted.map(\.id) == ["reviewRequested-r1", "checksFailed-a1"])
    }
}
