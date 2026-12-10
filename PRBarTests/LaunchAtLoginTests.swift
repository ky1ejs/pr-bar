import Testing
@testable import PRBar

private final class FakeLoginItem: LoginItemService, @unchecked Sendable {
    struct Failure: Error {}
    private var _status: LoginItemStatus
    private(set) var statusReads = 0
    var status: LoginItemStatus {
        get { statusReads += 1; return _status }
        set { _status = newValue }
    }
    var failRegister = false
    var failUnregister = false
    /// What a successful register leaves the status as.
    var statusAfterRegister: LoginItemStatus = .enabled
    /// A register that throws but leaves this status (e.g. denied for approval).
    var statusAfterFailedRegister: LoginItemStatus?
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    private(set) var openedSettings = 0

    init(status: LoginItemStatus = .notRegistered) { self._status = status }

    func register() throws {
        registerCalls += 1
        if failRegister {
            if let after = statusAfterFailedRegister { _status = after }
            throw Failure()
        }
        _status = statusAfterRegister
    }

    func unregister() throws {
        unregisterCalls += 1
        if failUnregister { throw Failure() }
        _status = .notRegistered
    }

    func openSystemSettings() { openedSettings += 1 }
}

@MainActor
struct LaunchAtLoginModelTests {
    let testDefaults = TestDefaults("login")

    @Test func turnsOn() {
        let service = FakeLoginItem()
        let model = LaunchAtLoginModel(service: service)
        #expect(!model.isOn)
        model.setEnabled(true)
        #expect(service.registerCalls == 1)
        #expect(model.isOn)
        #expect(model.errorMessage == nil)
    }

    @Test func turnsOff() {
        let service = FakeLoginItem(status: .enabled)
        let model = LaunchAtLoginModel(service: service)
        model.refresh()
        #expect(model.isOn)
        model.setEnabled(false)
        #expect(service.unregisterCalls == 1)
        #expect(!model.isOn)
        #expect(model.errorMessage == nil)
    }

    @Test func failedRegisterShowsErrorAndStaysOff() {
        let service = FakeLoginItem()
        service.failRegister = true
        let model = LaunchAtLoginModel(service: service)
        model.setEnabled(true)
        #expect(!model.isOn)
        #expect(model.errorMessage != nil)
    }

    @Test func failedUnregisterShowsErrorAndStaysOn() {
        let service = FakeLoginItem(status: .enabled)
        service.failUnregister = true
        let model = LaunchAtLoginModel(service: service)
        model.refresh()
        model.setEnabled(false)
        #expect(model.isOn)
        #expect(model.errorMessage != nil)
    }

    @Test func successClearsEarlierError() {
        let service = FakeLoginItem()
        service.failRegister = true
        let model = LaunchAtLoginModel(service: service)
        model.setEnabled(true)
        service.failRegister = false
        model.setEnabled(true)
        #expect(model.errorMessage == nil)
        #expect(model.isOn)
    }

    @Test func needsApprovalShowsOnWithApprovalNote() {
        let service = FakeLoginItem()
        service.statusAfterRegister = .requiresApproval
        let model = LaunchAtLoginModel(service: service)
        model.setEnabled(true)
        #expect(model.isOn)
        #expect(model.needsApproval)
        model.openSystemSettings()
        #expect(service.openedSettings == 1)
    }

    @Test func notFoundShowsOff() {
        let model = LaunchAtLoginModel(service: FakeLoginItem(status: .notFound))
        model.refresh()
        #expect(!model.isOn)
        #expect(!model.needsApproval)
    }

    @Test func refreshPicksUpChangesMadeInSystemSettings() {
        let service = FakeLoginItem()
        let model = LaunchAtLoginModel(service: service)
        #expect(!model.isOn)
        service.status = .enabled
        model.refresh()
        #expect(model.isOn)
        service.status = .requiresApproval
        model.refresh()
        #expect(model.needsApproval)
        service.status = .notRegistered
        model.refresh()
        #expect(!model.isOn)
    }

    @Test func creatingTheModelReadsNoStatus() {
        let service = FakeLoginItem(status: .enabled)
        let model = LaunchAtLoginModel(service: service)
        #expect(service.statusReads == 0)
        #expect(!model.isOn)
        model.refresh()
        #expect(service.statusReads == 1)
        #expect(model.isOn)
    }

    @Test func liveAppModelReadsNoStatusAtInit() async {
        let service = FakeLoginItem(status: .enabled)
        let center = FakeNotificationCenter(status: .denied)
        let store = FlakyStore(token: "ghp_fake")
        let app = AppModel(mode: .live, live: .fakes(defaults: testDefaults, tokenStore: store, loginItem: service, center: center))
        #expect(service.statusReads == 0)
        #expect(store.readCount == 0)
        app.settings.refresh()
        // The token read went to the fake store, not the Keychain.
        #expect(store.readCount == 1)
        #expect(service.statusReads == 1)
        #expect(app.settings.launchAtLogin.isOn)
        // The notification status read went to the fake centre, not the real one.
        await app.notifications.pendingWork?.value
        #expect(center.statusReads == 1)
        #expect(app.notifications.authorization == .denied)
    }

    @Test func nonLiveModesIgnoreTheLiveLoginItem() {
        let service = FakeLoginItem(status: .enabled)
        let app = AppModel(mode: .testHost, live: .fakes(defaults: testDefaults, loginItem: service))
        app.settings.refresh()
        app.settings.launchAtLogin.setEnabled(false)
        #expect(service.statusReads == 0)
        #expect(service.unregisterCalls == 0)
    }

    @Test func registerDeniedPendingApprovalShowsNoError() {
        let service = FakeLoginItem()
        service.failRegister = true
        service.statusAfterFailedRegister = .requiresApproval
        let model = LaunchAtLoginModel(service: service)
        model.setEnabled(true)
        #expect(model.isOn)
        #expect(model.needsApproval)
        #expect(model.errorMessage == nil)
    }

    @Test func refreshKeepsErrorWhileStatusStillContradictsFailedRegister() {
        let service = FakeLoginItem()
        service.failRegister = true
        let model = LaunchAtLoginModel(service: service)
        model.setEnabled(true)
        model.refresh()
        #expect(model.errorMessage != nil)
    }

    @Test func refreshClearsFailedRegisterErrorOnceItIsOn() {
        let service = FakeLoginItem()
        service.failRegister = true
        let model = LaunchAtLoginModel(service: service)
        model.setEnabled(true)
        service.status = .enabled
        model.refresh()
        #expect(model.isOn)
        #expect(model.errorMessage == nil)
    }

    @Test func refreshClearsFailedUnregisterErrorOnceItIsOff() {
        let service = FakeLoginItem(status: .enabled)
        service.failUnregister = true
        let model = LaunchAtLoginModel(service: service)
        model.refresh()
        model.setEnabled(false)
        #expect(model.errorMessage != nil)
        model.refresh()
        #expect(model.errorMessage != nil)
        service.status = .notRegistered
        model.refresh()
        #expect(model.errorMessage == nil)
    }

    @Test func popoverOpenedRereadsStatusWhileSettingsShows() {
        let service = FakeLoginItem(status: .requiresApproval)
        let login = LaunchAtLoginModel(service: service)
        let settings = SettingsViewModel(store: InMemoryTokenStore(), launchAtLogin: login)
        settings.refresh()
        #expect(login.needsApproval)
        service.status = .enabled
        settings.popoverOpened(settingsShowing: true)
        #expect(login.isOn)
        #expect(!login.needsApproval)
    }

    @Test func popoverOpenedLeavesStatusAloneWhenSettingsHidden() {
        let service = FakeLoginItem()
        let login = LaunchAtLoginModel(service: service)
        let settings = SettingsViewModel(store: InMemoryTokenStore(), launchAtLogin: login)
        settings.popoverOpened(settingsShowing: false)
        #expect(service.statusReads == 0)
    }

    @Test func settingsRefreshRereadsStatus() {
        let service = FakeLoginItem()
        let login = LaunchAtLoginModel(service: service)
        let settings = SettingsViewModel(store: InMemoryTokenStore(), launchAtLogin: login)
        service.status = .enabled
        settings.refresh()
        #expect(login.isOn)
    }

    @Test func testHostUsesInertService() {
        let app = AppModel(mode: .testHost, live: .fakes(defaults: testDefaults))
        app.settings.launchAtLogin.setEnabled(true)
        #expect(!app.settings.launchAtLogin.isOn)
    }

    @Test func inertServiceIsOff() {
        #expect(InertLoginItem().status == .notRegistered)
    }
}
