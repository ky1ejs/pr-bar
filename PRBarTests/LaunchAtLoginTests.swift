import Testing
@testable import PRBar

private final class FakeLoginItem: LoginItemService, @unchecked Sendable {
    struct Failure: Error {}
    var status: LoginItemStatus
    var failRegister = false
    var failUnregister = false
    /// What a successful register leaves the status as.
    var statusAfterRegister: LoginItemStatus = .enabled
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    private(set) var openedSettings = 0

    init(status: LoginItemStatus = .notRegistered) { self.status = status }

    func register() throws {
        registerCalls += 1
        if failRegister { throw Failure() }
        status = statusAfterRegister
    }

    func unregister() throws {
        unregisterCalls += 1
        if failUnregister { throw Failure() }
        status = .notRegistered
    }

    func openSystemSettings() { openedSettings += 1 }
}

@MainActor
struct LaunchAtLoginModelTests {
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

    @Test func settingsRefreshRereadsStatus() {
        let service = FakeLoginItem()
        let login = LaunchAtLoginModel(service: service)
        let settings = SettingsViewModel(store: InMemoryTokenStore(), launchAtLogin: login)
        service.status = .enabled
        settings.refresh()
        #expect(login.isOn)
    }

    @Test func testHostUsesInertService() {
        let app = AppModel(mode: .testHost)
        app.settings.launchAtLogin.setEnabled(true)
        #expect(!app.settings.launchAtLogin.isOn)
    }

    @Test func inertServiceIsOff() {
        #expect(InertLoginItem().status == .notRegistered)
    }
}
