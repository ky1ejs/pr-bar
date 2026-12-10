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

/// The objects the app's scene shares, built once at launch.
@MainActor
final class AppModel {
    let mode: LaunchMode
    let tokenStore: any TokenStore
    let store: PullRequestStore
    let settings: SettingsViewModel

    /// `liveLoginItem` is what a `.live` launch uses; tests pass a fake.
    init(mode: LaunchMode, liveLoginItem: any LoginItemService = MainAppLoginItem()) {
        self.mode = mode
        let tokenStore: any TokenStore
        let makeClient: @Sendable (String) -> any PullRequestFetching
        switch mode {
        case .live:
            tokenStore = KeychainTokenStore()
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
        let store = PullRequestStore(tokenStore: tokenStore, makeClient: makeClient)
        self.tokenStore = tokenStore
        self.store = store
        // Only a live launch reaches SMAppService; every other mode is inert.
        let loginItem: any LoginItemService = mode == .live ? liveLoginItem : InertLoginItem()
        self.settings = SettingsViewModel(store: tokenStore, launchAtLogin: LaunchAtLoginModel(service: loginItem)) {
            Task { await store.tokenDidChange() }
        }
    }

    /// Whether launching loads pull requests and starts the timer.
    var loadsAtLaunch: Bool { mode != .testHost }

    /// Loads the sections for the menu bar count and starts the refresh timer.
    func start() {
        guard loadsAtLaunch else { return }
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
        return SearchResults(pullRequests: pullRequests)
    }
}
#endif
