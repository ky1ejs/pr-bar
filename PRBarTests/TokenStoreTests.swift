import Foundation
import Security
import Testing
@testable import PRBar

/// Uses the real Keychain with a test-only service name, and removes
/// everything it stores. Serialized so tests never share an item.
@Suite(.serialized)
struct KeychainTokenStoreTests {
    private func makeStore() -> KeychainTokenStore {
        KeychainTokenStore(service: "dev.kylejs.prbar.tests.\(UUID().uuidString)")
    }

    @Test func usesAppServiceByDefault() {
        #expect(KeychainTokenStore().service == KeychainTokenStore.defaultService)
        // Tests build in Debug, whose item is apart from the installed app's.
        #if DEBUG
        #expect(KeychainTokenStore.defaultService == "dev.kylejs.prbar.debug")
        #else
        #expect(KeychainTokenStore.defaultService == "dev.kylejs.prbar")
        #endif
    }

    @Test func replaceStoresOnlyOverTheExpectedValue() throws {
        let store = makeStore()
        defer { try? store.delete() }
        #expect(try !store.replace("old", with: "new"))
        #expect(try store.read() == nil)
        try store.save("old")
        #expect(try store.replace("old", with: "new"))
        #expect(try store.read() == "new")
        #expect(try !store.replace("old", with: "newer"))
        #expect(try store.read() == "new")
    }

    @Test func addQueryHasExpectedAttributes() {
        let store = makeStore()
        let query = store.addQuery(for: Data("t".utf8))
        #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(query[kSecAttrService as String] as? String == store.service)
        #expect(query[kSecAttrAccount as String] as? String == "github-token")
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(query[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlock as String)
        #expect(query[kSecValueData as String] as? Data == Data("t".utf8))
        // Not the data protection keychain: this app can't use it.
        #expect(query[kSecUseDataProtectionKeychain as String] == nil)
    }

    @Test func readsNilWhenEmpty() throws {
        let store = makeStore()
        #expect(try store.read() == nil)
    }

    @Test func savesAndReads() throws {
        let store = makeStore()
        defer { try? store.delete() }
        try store.save("ghp_first")
        #expect(try store.read() == "ghp_first")
    }

    @Test func saveReplacesExistingToken() throws {
        let store = makeStore()
        defer { try? store.delete() }
        try store.save("ghp_first")
        try store.save("ghp_second")
        #expect(try store.read() == "ghp_second")
    }

    @Test func deleteRemovesToken() throws {
        let store = makeStore()
        defer { try? store.delete() }
        try store.save("ghp_first")
        try store.delete()
        #expect(try store.read() == nil)
    }

    @Test func deleteWhenEmptySucceeds() throws {
        let store = makeStore()
        try store.delete()
    }

    @Test func storesAreIndependentPerService() throws {
        let a = makeStore()
        let b = makeStore()
        defer { try? a.delete(); try? b.delete() }
        try a.save("a")
        #expect(try b.read() == nil)
    }
}

struct InMemoryTokenStoreTests {
    @Test func saveReadReplaceDelete() throws {
        let store = InMemoryTokenStore()
        #expect(try store.read() == nil)
        try store.save("one")
        #expect(try store.read() == "one")
        try store.save("two")
        #expect(try store.read() == "two")
        try store.delete()
        #expect(try store.read() == nil)
    }
}

/// A store whose reads can be made to fail. Not thread-safe; tests use it on one actor.
final class FlakyStore: TokenStore, @unchecked Sendable {
    var token: String?
    var failReads = false
    private(set) var readCount = 0

    init(token: String? = nil) { self.token = token }

    func save(_ token: String) throws { self.token = token }

    func read() throws -> String? {
        readCount += 1
        if failReads { throw KeychainTokenStore.KeychainError(status: errSecAuthFailed) }
        return token
    }

    func delete() throws { token = nil }
}

@MainActor
struct SettingsViewModelTests {
    @Test func emptyAndWhitespaceCannotBeSaved() throws {
        let store = InMemoryTokenStore()
        let model = SettingsViewModel(store: store)
        for text in ["", "   ", " \n\t "] {
            model.input = text
            #expect(!model.canSave)
            model.save()
            #expect(try store.read() == nil)
            #expect(!model.hasToken)
        }
    }

    @Test func savesTrimmedTokenAndClearsInput() throws {
        let store = InMemoryTokenStore()
        let model = SettingsViewModel(store: store)
        model.input = "  ghp_abc \n"
        #expect(model.canSave)
        model.save()
        #expect(try store.read() == "ghp_abc")
        #expect(model.hasToken)
        #expect(model.input.isEmpty)
    }

    @Test func reportsExistingToken() {
        let model = SettingsViewModel(store: InMemoryTokenStore(token: "x"))
        model.refresh()
        #expect(model.hasToken)
    }

    @Test func initDoesNotReadTheStore() {
        let store = FlakyStore(token: "x")
        let model = SettingsViewModel(store: store)
        #expect(store.readCount == 0)
        #expect(model.status == .unknown)
    }

    @Test func refreshClearsErrorAfterSuccessfulRead() {
        let store = FlakyStore(token: "x")
        store.failReads = true
        let model = SettingsViewModel(store: store)
        model.refresh()
        #expect(model.errorMessage != nil)
        store.failReads = false
        model.refresh()
        #expect(model.errorMessage == nil)
        #expect(model.hasToken)
    }

    @Test func failedReadIsNotPresentedAsNoToken() {
        let store = FlakyStore(token: "x")
        store.failReads = true
        let model = SettingsViewModel(store: store)
        model.refresh()
        #expect(model.status == .unknown)
        #expect(!model.hasToken)
        #expect(model.canRemove)
        model.remove()
        #expect(store.token == nil)
        #expect(model.status == .notStored)
        #expect(!model.canRemove)
    }

    @Test func failedReadKeepsEarlierStatus() {
        let store = FlakyStore(token: "x")
        let model = SettingsViewModel(store: store)
        model.refresh()
        #expect(model.status == .stored)
        store.failReads = true
        model.refresh()
        #expect(model.status == .unknown)
        #expect(model.canRemove)
    }

    @Test func removeDeletesToken() throws {
        let store = InMemoryTokenStore(token: "x")
        let model = SettingsViewModel(store: store)
        model.remove()
        #expect(try store.read() == nil)
        #expect(!model.hasToken)
    }

    @Test func saveFailureShowsErrorWithoutToken() {
        struct Failing: TokenStore {
            func save(_ token: String) throws { throw KeychainTokenStore.KeychainError(status: -1) }
            func read() throws -> String? { nil }
            func delete() throws {}
        }
        let model = SettingsViewModel(store: Failing())
        model.input = "ghp_secret"
        model.save()
        #expect(!model.hasToken)
        #expect(model.errorMessage?.contains("ghp_secret") == false)
        #expect(model.errorMessage != nil)
    }
}
