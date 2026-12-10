import Observation

/// State and actions behind the settings view. Never exposes the stored token.
@MainActor
@Observable
final class SettingsViewModel {
    /// What the user has typed in the token field.
    var input = ""
    /// Whether a token is stored.
    private(set) var hasToken = false
    /// A message for the user when the last action failed.
    private(set) var errorMessage: String?

    @ObservationIgnored private let store: any TokenStore

    init(store: any TokenStore) {
        self.store = store
        refresh()
    }

    /// The input without surrounding whitespace.
    var trimmedInput: String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// False for empty or whitespace-only input.
    var canSave: Bool {
        !trimmedInput.isEmpty
    }

    func refresh() {
        do {
            hasToken = try store.read() != nil
        } catch {
            hasToken = false
            errorMessage = "Couldn't read the Keychain."
        }
    }

    func save() {
        guard canSave else { return }
        do {
            try store.save(trimmedInput)
            input = ""
            hasToken = true
            errorMessage = nil
        } catch {
            errorMessage = "Couldn't save the token to the Keychain."
        }
    }

    func remove() {
        do {
            try store.delete()
            hasToken = false
            errorMessage = nil
        } catch {
            errorMessage = "Couldn't remove the token from the Keychain."
        }
    }
}
