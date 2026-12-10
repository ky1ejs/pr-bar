import Foundation
import Testing
@testable import PRBar

/// Counts the updaters a `LiveServices` builds.
@MainActor
private final class UpdaterFactory {
    private(set) var made: [FakeUpdater] = []

    func make() -> any AppUpdater {
        let updater = FakeUpdater()
        made.append(updater)
        return updater
    }
}

@MainActor
struct UpdatesAppModelTests {
    let testDefaults = TestDefaults("updates")

    @Test func testHostNeverBuildsTheRealUpdater() {
        let factory = UpdaterFactory()
        let model = AppModel(mode: .testHost, live: .fakes(defaults: testDefaults, makeUpdater: factory.make))
        model.start()
        model.settings.updates.checkForUpdates()
        #expect(factory.made.isEmpty)
        #expect(!model.settings.updates.canCheckForUpdates)
    }

    #if DEBUG
    @Test func debugFakeDataNeverBuildsTheRealUpdater() {
        let factory = UpdaterFactory()
        let model = AppModel(mode: .debugFakeData(reviewCount: 1), live: .fakes(defaults: testDefaults, makeUpdater: factory.make))
        model.start()
        model.settings.updates.checkForUpdates()
        #expect(factory.made.isEmpty)
        #expect(!model.settings.updates.canCheckForUpdates)
    }
    #endif

    @Test func liveBuildsOneUpdaterAndStartsItOnlyAtStart() throws {
        let factory = UpdaterFactory()
        let model = AppModel(mode: .live, live: .fakes(defaults: testDefaults, makeUpdater: factory.make))
        let updater = try #require(factory.made.first)
        #expect(factory.made.count == 1)
        // Building the model starts nothing.
        #expect(updater.startCount == 0)
        #expect(updater.checkCount == 0)

        model.start()
        #expect(updater.startCount == 1)
        #expect(updater.checkCount == 0)
        #expect(model.settings.updates.canCheckForUpdates)
    }
}

@MainActor
struct UpdatesModelTests {
    @Test func creatingTheModelTouchesNothing() {
        let updater = FakeUpdater()
        let model = UpdatesModel(updater: updater, version: AppVersion(marketing: "0.1.4", build: "7"))
        #expect(updater.startCount == 0)
        #expect(updater.checkCount == 0)
        #expect(updater.automaticSets.isEmpty)
        #expect(!model.canCheckForUpdates)
        #expect(!model.automaticallyChecks)
    }

    @Test func refreshReadsTheUpdater() {
        let updater = FakeUpdater()
        let model = UpdatesModel(updater: updater)
        model.refresh()
        #expect(model.canCheckForUpdates)
        #expect(model.automaticallyChecks)
        // Reading never writes the setting back.
        #expect(updater.automaticSets.isEmpty)
    }

    @Test func checkForUpdatesAsksTheUpdater() {
        let updater = FakeUpdater()
        let model = UpdatesModel(updater: updater)
        model.checkForUpdates()
        #expect(updater.checkCount == 1)
    }

    @Test func checkForUpdatesDoesNothingWhileACheckIsRunning() {
        let updater = FakeUpdater()
        updater.canCheckForUpdates = false
        let model = UpdatesModel(updater: updater)
        model.checkForUpdates()
        #expect(updater.checkCount == 0)
        #expect(!model.canCheckForUpdates)
    }

    @Test func toggleSetsTheUpdaterOnlyWhenTheUserChangesIt() {
        let updater = FakeUpdater()
        let model = UpdatesModel(updater: updater)
        model.start()
        #expect(updater.automaticSets.isEmpty)
        model.setAutomaticallyChecks(false)
        #expect(updater.automaticSets == [false])
        #expect(!model.automaticallyChecks)
        model.setAutomaticallyChecks(true)
        #expect(updater.automaticSets == [false, true])
        #expect(model.automaticallyChecks)
    }

    @Test func followsTheUpdatersChanges() {
        let updater = FakeUpdater()
        let model = UpdatesModel(updater: updater)
        model.refresh()
        #expect(model.canCheckForUpdates)
        updater.canCheckForUpdates = false
        updater.onChange?()
        #expect(!model.canCheckForUpdates)
    }

    @Test func settingsRefreshReadsTheUpdater() {
        let updater = FakeUpdater()
        let settings = SettingsViewModel(store: InMemoryTokenStore(), updates: UpdatesModel(updater: updater))
        #expect(!settings.updates.canCheckForUpdates)
        settings.refresh()
        #expect(settings.updates.canCheckForUpdates)
        updater.canCheckForUpdates = false
        settings.popoverOpened(settingsShowing: false)
        #expect(settings.updates.canCheckForUpdates)
        settings.popoverOpened(settingsShowing: true)
        #expect(!settings.updates.canCheckForUpdates)
    }

    @Test func inertUpdaterNeverChecks() {
        let model = UpdatesModel(updater: InertUpdater())
        model.start()
        model.checkForUpdates()
        #expect(!model.canCheckForUpdates)
        model.setAutomaticallyChecks(true)
        #expect(model.automaticallyChecks)
    }
}

struct AppVersionTests {
    @Test func showsVersionAndBuild() {
        #expect(AppVersion(marketing: "0.1.4", build: "123").displayText == "Version 0.1.4 (123)")
        #expect(AppVersion(marketing: "0.1.4", build: nil).displayText == "Version 0.1.4")
        #expect(AppVersion(marketing: nil, build: "5").displayText == "Version unknown (5)")
        #expect(AppVersion(infoDictionary: nil).displayText == "Version unknown")
        #expect(AppVersion(infoDictionary: ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "9"])
            == AppVersion(marketing: "1.2.3", build: "9"))
    }
}

/// The host app's `Info.plist`, which `project.yml` generates.
struct UpdaterInfoPlistTests {
    @Test func feedKeyAndAutomaticChecks() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(Bundle.main.bundleIdentifier == "dev.kylejs.prbar")
        #expect(info["SUFeedURL"] as? String == "https://github.com/ky1ejs/pr-bar/releases/latest/download/appcast.xml")
        #expect(info["SUPublicEDKey"] as? String == "UAbVHSrxFu+P8LUNGEsuSLOGnSihxvekBs1XgtPM6zs=")
        #expect(info["SUEnableAutomaticChecks"] as? Bool == true)
        // Sparkle's default interval: no interval of our own.
        #expect(info["SUScheduledCheckInterval"] == nil)
    }

    @Test func publicKeyIsAnEd25519Key() throws {
        let key = try #require(Bundle.main.infoDictionary?["SUPublicEDKey"] as? String)
        #expect(Data(base64Encoded: key)?.count == 32)
    }
}
