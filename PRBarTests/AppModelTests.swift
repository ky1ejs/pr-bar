import Foundation
import Testing
@testable import PRBar

struct LaunchModeTests {
    /// The tests run inside the app, so the app's own launch saw these
    /// variables too and used `.testHost`.
    @Test func thisProcessIsDetectedAsTestHost() {
        #expect(LaunchMode.detect() == .testHost)
    }

    @Test func plainLaunchIsLive() {
        #expect(LaunchMode.detect(environment: [:], arguments: ["PRBar"]) == .live)
    }

    @Test func eachTestVariableMeansTestHost() {
        for name in LaunchMode.testHostVariables {
            #expect(LaunchMode.detect(environment: [name: "x"], arguments: []) == .testHost)
        }
    }

    @Test func testHostWinsOverDebugArgument() {
        let mode = LaunchMode.detect(
            environment: ["XCTestConfigurationFilePath": "x"],
            arguments: ["PRBar", LaunchMode.debugReviewCountArgument, "3"]
        )
        #expect(mode == .testHost)
    }

    #if DEBUG
    @Test func debugArgumentForcesFakeData() {
        #expect(LaunchMode.detect(environment: [:], arguments: ["PRBar", "-PRBarDebugReviewCount", "3"]) == .debugFakeData(reviewCount: 3))
        #expect(LaunchMode.detect(environment: [:], arguments: ["PRBar", "-PRBarDebugReviewCount"]) == .live)
        #expect(LaunchMode.detect(environment: [:], arguments: ["PRBar", "-PRBarDebugReviewCount", "x"]) == .live)
    }
    #endif
}

@MainActor
struct AppModelTests {
    let testDefaults = TestDefaults("app")

    @Test func testHostUsesNoKeychainAndLoadsNothing() async {
        let model = AppModel(mode: .testHost, live: .fakes(defaults: testDefaults))
        #expect(model.tokenStore is InMemoryTokenStore)
        #expect(!model.loadsAtLaunch)
        model.start()
        #expect(model.store.tokenState == .unknown)
        // Even a refresh finds no token, so nothing is fetched.
        await model.store.refresh()
        #expect(model.store.tokenState == .missing)
    }

    @Test func liveUsesTheTokenStoreItIsGiven() {
        // Built only, never started: creating it reads nothing, not even the login item status.
        let store = FlakyStore(token: "ghp_live")
        let model = AppModel(mode: .live, live: .fakes(defaults: testDefaults, tokenStore: store))
        #expect(model.tokenStore as? FlakyStore === store)
        #expect(store.readCount == 0)
        #expect(model.loadsAtLaunch)
    }

    @Test func nonLiveModesKeepTheirOwnStoresWhateverLiveHolds() {
        let store = FlakyStore(token: "ghp_live")
        let testHost = AppModel(mode: .testHost, live: .fakes(defaults: testDefaults, tokenStore: store))
        #expect(testHost.tokenStore is InMemoryTokenStore)
        #if DEBUG
        let debug = AppModel(mode: .debugFakeData(reviewCount: 1), live: .fakes(defaults: testDefaults, tokenStore: store))
        #expect(debug.tokenStore is InMemoryTokenStore)
        #endif
        #expect(store.readCount == 0)
    }

    #if DEBUG
    @Test func debugFakeDataShowsTheForcedCount() async {
        let model = AppModel(mode: .debugFakeData(reviewCount: 4), live: .fakes(defaults: testDefaults))
        #expect(model.tokenStore is InMemoryTokenStore)
        await model.store.refresh()
        #expect(model.store.reviewRequestedCount == 4)
    }
    #endif

    @Test func savingTokenInSettingsReloadsTheStore() async throws {
        let model = AppModel(mode: .testHost, live: .fakes(defaults: testDefaults))
        await model.store.refresh()
        #expect(model.store.tokenState == .missing)

        model.settings.input = "ghp_new"
        model.settings.save()
        await waitUntil { model.store.tokenState == .present }
        #expect(model.store.tokenState == .present)

        model.settings.remove()
        await waitUntil { model.store.tokenState == .missing }
        #expect(model.store.tokenState == .missing)
    }
}

@MainActor
struct SettingsTokenChangeTests {
    @Test func saveAndRemoveReportTheChange() {
        var changes = 0
        let model = SettingsViewModel(store: InMemoryTokenStore()) { changes += 1 }
        model.input = "ghp_x"
        model.save()
        #expect(changes == 1)
        model.remove()
        #expect(changes == 2)
    }

    @Test func failuresAndEmptyInputReportNoChange() {
        struct Failing: TokenStore {
            func save(_ token: String) throws { throw KeychainTokenStore.KeychainError(status: -1) }
            func read() throws -> String? { nil }
            func delete() throws { throw KeychainTokenStore.KeychainError(status: -1) }
        }
        var changes = 0
        let model = SettingsViewModel(store: Failing()) { changes += 1 }
        model.save()
        model.input = "ghp_x"
        model.save()
        model.remove()
        #expect(changes == 0)
    }
}
