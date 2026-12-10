import Foundation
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
        #expect(KeychainTokenStore().service == "dev.kylejs.prbar")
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
        #expect(model.hasToken)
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
