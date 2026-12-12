import Foundation

/// How the app was launched, which decides where the token comes from and
/// whether anything loads at launch.
enum LaunchMode: Equatable {
    /// A normal launch: the Keychain and GitHub.
    case live
    /// Hosting unit tests. Uses an empty in-memory token store and a client
    /// that never touches the network, and loads nothing at launch, so the
    /// tests never read the app's Keychain item or call GitHub.
    case testHost
    #if DEBUG
    /// Debug builds only, from the launch argument
    /// `-PRBarDebugReviewCount N`: an in-memory token and a fake client with
    /// N review requests, so the menu bar count can be checked without a
    /// real token or the network.
    case debugFakeData(reviewCount: Int)
    #endif

    static let debugReviewCountArgument = "-PRBarDebugReviewCount"

    /// Environment variables Xcode sets in a process that hosts tests.
    static let testHostVariables = ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]

    static func detect(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> LaunchMode {
        if testHostVariables.contains(where: { environment[$0] != nil }) {
            return .testHost
        }
        #if DEBUG
        if let index = arguments.firstIndex(of: debugReviewCountArgument),
           arguments.indices.contains(index + 1),
           let count = Int(arguments[index + 1]), count >= 0 {
            return .debugFakeData(reviewCount: count)
        }
        #endif
        return .live
    }
}

/// The system services a `.live` launch reaches. There are no default
/// values: `PRBarApp` passes the real ones, and anything else that builds an
/// `AppModel` (tests) has to name what it passes.
struct LiveServices {
    let tokenStore: any TokenStore
    let loginItem: any LoginItemService
    let notificationCenter: any UserNotificationCenter
    let defaults: UserDefaults
    /// "Sign in with GitHub": GitHub's device flow, the browser that opens
    /// the verification page, and the clipboard the code is copied to.
    let deviceFlow: any DeviceFlowing
    let urlOpener: any URLOpener
    let pasteboard: any PasteboardWriter
    /// Trades a refresh token for new tokens: GitHub, through `DeviceFlow`.
    let tokenRefresher: any TokenRefreshing
    /// Asks where to save an exported log, and saves it.
    let logSaver: any LogFileSaving
    /// Builds Sparkle's updater. Called only for a `.live` launch, so no
    /// other mode ever creates it.
    let makeUpdater: @MainActor () -> any AppUpdater
}

/// The objects the app's scene shares, built once at launch.
@MainActor
final class AppModel {
    let mode: LaunchMode
    let tokenStore: any TokenStore
    let store: PullRequestStore
    let settings: SettingsViewModel
    let notifications: NotificationsModel
    /// Whether the Mac is asleep; watched from `start()` in a live launch
    /// only.
    private let sleepState: SleepState

    /// Where non-live launches keep the notifications setting, apart from
    /// the app's own defaults.
    static let nonLiveDefaultsSuite = "dev.kylejs.prbar.nonlive"

    /// `live` is what a `.live` launch uses; other modes ignore it.
    init(mode: LaunchMode, live: LiveServices) {
        self.mode = mode
        let tokenStore: any TokenStore
        let makeClient: @Sendable (String) -> any PullRequestFetching
        switch mode {
        case .live:
            tokenStore = live.tokenStore
            makeClient = { GitHubClient(token: $0) }
        case .testHost:
            tokenStore = InMemoryTokenStore()
            makeClient = { _ in OfflineClient() }
        #if DEBUG
        case .debugFakeData(let reviewCount):
            tokenStore = InMemoryTokenStore(token: "debug-fake-token")
            makeClient = { _ in DebugFakeClient(reviewCount: reviewCount) }
        #endif
        }
        // Only a live launch reaches UNUserNotificationCenter or the app's
        // own defaults; every other mode is inert.
        let defaults = mode == .live ? live.defaults : UserDefaults(suiteName: Self.nonLiveDefaultsSuite)!
        let notifications = mode == .live
            ? NotificationsModel(center: live.notificationCenter, defaults: defaults)
            : NotificationsModel(center: InertNotificationCenter(), defaults: defaults)
        // Only a live launch renews tokens, which reaches GitHub.
        let renewer: (any TokenRenewing)? = mode == .live
            ? TokenRenewer(store: tokenStore, refresher: live.tokenRefresher)
            : nil
        let sleepState = SleepState()
        let store = PullRequestStore(
            tokenStore: tokenStore,
            makeClient: makeClient,
            isAsleep: { sleepState.isAsleep },
            observer: notifications,
            renewer: renewer
        )
        self.tokenStore = tokenStore
        self.sleepState = sleepState
        self.store = store
        self.notifications = notifications
        // Only a live launch reaches SMAppService; every other mode is inert.
        let loginItem: any LoginItemService = mode == .live ? live.loginItem : InertLoginItem()
        // Only a live launch reaches GitHub's device flow, the browser or the
        // clipboard; every other mode is inert.
        let signIn = mode == .live
            ? SignInModel(flow: live.deviceFlow, urlOpener: live.urlOpener, pasteboard: live.pasteboard)
            : SignInModel(flow: InertDeviceFlow(), urlOpener: InertURLOpener(), pasteboard: InertPasteboard())
        // Only a live launch creates Sparkle's updater; every other mode is
        // inert.
        let updater: any AppUpdater = mode == .live ? live.makeUpdater() : InertUpdater()
        // Only a live launch shows a save panel.
        let logExport = LogExportModel(saver: mode == .live ? live.logSaver : InertLogSaver())
        self.settings = SettingsViewModel(
            store: tokenStore,
            launchAtLogin: LaunchAtLoginModel(service: loginItem),
            notifications: notifications,
            signIn: signIn,
            updates: UpdatesModel(updater: updater),
            logExport: logExport,
            defaults: defaults
        ) {
            Task { await store.tokenDidChange() }
        }
    }

    /// Whether launching loads pull requests and starts the timer.
    var loadsAtLaunch: Bool { mode != .testHost }

    /// Starts handling notification clicks and the updater, watching sleep
    /// and wake (live only), loads the sections for the menu bar count and
    /// starts the refresh timer.
    func start() {
        guard loadsAtLaunch else { return }
        if mode == .live { sleepState.start() }
        notifications.activate()
        settings.updates.start()
        store.startTimer()
        Task { await store.refresh() }
    }
}

/// A client that always fails as if offline. Used while hosting tests.
struct OfflineClient: PullRequestFetching {
    func fetch(_ section: PullRequestSection) async throws(GitHubError) -> SearchResults {
        throw .transport("Network access is off while hosting tests.")
    }
}

#if DEBUG
/// Fake pull requests for `-PRBarDebugReviewCount`. Debug builds only.
struct DebugFakeClient: PullRequestFetching {
    let reviewCount: Int

    func fetch(_ section: PullRequestSection) async throws(GitHubError) -> SearchResults {
        let count = section == .reviewRequested ? reviewCount : 2
        let now = Date()
        let pullRequests = (0..<count).map { index in
            PullRequest(
                id: "\(section.id)-\(index)",
                number: 100 + index,
                title: "Example pull request \(index + 1)",
                url: URL(string: "https://github.com/example/repo/pull/\(100 + index)")!,
                repository: "example/repo",
                authorLogin: "example",
                isDraft: index == 1,
                createdAt: now.addingTimeInterval(-Double(index + 1) * 3600 * 20),
                updatedAt: now.addingTimeInterval(-Double(index) * 600),
                ciStatus: [CIStatus.success, .failure, .pending, .none][index % 4],
                reviewState: [ReviewState.approved, .reviewRequired, .changesRequested, .none][index % 4]
            )
        }
        return SearchResults(pullRequests: pullRequests, nodeCount: pullRequests.count)
    }
}
#endif
