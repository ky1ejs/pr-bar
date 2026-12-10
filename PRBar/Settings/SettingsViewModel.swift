import Foundation
import Observation

/// State and actions behind the settings view. Never shows the stored token.
@MainActor
@Observable
final class SettingsViewModel {
    /// What the user has typed in the token field.
    var input = ""
    /// What is known about the stored token.
    enum TokenStatus: Equatable {
        /// Not read yet, or the last read failed.
        case unknown
        case stored
        case notStored
    }

    private(set) var status: TokenStatus = .unknown
    /// A message for the user when the last action failed.
    private(set) var errorMessage: String?

    /// The "Launch at login" toggle's state.
    let launchAtLogin: LaunchAtLoginModel
    /// The "Notifications" toggle's state.
    let notifications: NotificationsModel

    @ObservationIgnored private let store: any TokenStore
    /// Called after a token is saved or removed.
    @ObservationIgnored private let onTokenChange: () -> Void

    init(
        store: any TokenStore,
        launchAtLogin: LaunchAtLoginModel = LaunchAtLoginModel(),
        notifications: NotificationsModel? = nil,
        onTokenChange: @escaping () -> Void = {}
    ) {
        self.store = store
        self.launchAtLogin = launchAtLogin
        self.notifications = notifications ?? NotificationsModel(
            center: InertNotificationCenter(),
            defaults: UserDefaults(suiteName: AppModel.nonLiveDefaultsSuite)!
        )
        self.onTokenChange = onTokenChange
    }

    /// Whether a token is known to be stored.
    var hasToken: Bool { status == .stored }

    /// False only when no token is stored. Stays true when the status is
    /// unknown, so the user can still remove a token the app couldn't read.
    var canRemove: Bool { status != .notStored }

    /// The input without surrounding whitespace.
    var trimmedInput: String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// False for empty or whitespace-only input.
    var canSave: Bool {
        !trimmedInput.isEmpty
    }

    /// Reads the store. Nothing reads it before the first call, so creating
    /// the model never touches the Keychain. Returns what it read, so the
    /// pull request store can reuse it instead of reading again.
    @discardableResult
    func refresh() -> Result<String?, any Error> {
        launchAtLogin.refresh()
        notifications.refreshAuthorization()
        let read = Result { try store.read() }
        switch read {
        case .success(let token):
            status = token != nil ? .stored : .notStored
            errorMessage = nil
        case .failure:
            status = .unknown
            errorMessage = "Couldn't read the Keychain."
        }
        return read
    }

    /// Called each time the popover opens. While settings is showing, the
    /// window is kept, so this is what re-reads the login item and
    /// notification statuses after the user came back from System Settings.
    func popoverOpened(settingsShowing: Bool) {
        if settingsShowing {
            launchAtLogin.refresh()
            notifications.refreshAuthorization()
        }
    }

    func save() {
        guard canSave else { return }
        do {
            try store.save(trimmedInput)
            input = ""
            status = .stored
            errorMessage = nil
            onTokenChange()
        } catch {
            errorMessage = "Couldn't save the token to the Keychain."
        }
    }

    func remove() {
        do {
            try store.delete()
            status = .notStored
            errorMessage = nil
            onTokenChange()
        } catch {
            errorMessage = "Couldn't remove the token from the Keychain."
        }
    }
}
