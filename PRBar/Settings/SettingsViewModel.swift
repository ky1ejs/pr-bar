import Foundation
import Observation

/// How the stored token was added. Kept in the injected `UserDefaults`,
/// which never hold the token itself.
enum TokenSource: String, Equatable {
    /// "Sign in with GitHub", which granted the `repo` scope.
    case signIn
    /// "Sign in with GitHub", where GitHub granted less than `repo`, so
    /// private repositories may be missing.
    case signInWithoutRepo
    /// A pasted personal access token.
    case pasted

    /// Debug builds share the installed app's `UserDefaults` (same bundle
    /// ID) but not its Keychain item, so they record their own source.
    #if DEBUG
    static let defaultsKey = "tokenSource.debug"
    #else
    static let defaultsKey = "tokenSource"
    #endif

    /// The source of a stored token. A token with no source recorded was
    /// pasted: before sign-in existed, pasting was the only way to add one.
    static func read(from defaults: UserDefaults) -> TokenSource {
        defaults.string(forKey: defaultsKey).flatMap(TokenSource.init(rawValue:)) ?? .pasted
    }

    var isSignIn: Bool { self != .pasted }
}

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
    /// "Sign in with GitHub". Owned here, so a pending sign-in outlives the
    /// settings view.
    let signIn: SignInModel
    /// "Check for Updates…", "Automatically check for updates" and the
    /// running version.
    let updates: UpdatesModel
    /// "Export Logs…".
    let logExport: LogExportModel
    /// How the stored token was added; nil when none is known to be stored.
    private(set) var tokenSource: TokenSource?

    @ObservationIgnored private let store: any TokenStore
    @ObservationIgnored private let defaults: UserDefaults
    /// Called after a token is saved or removed.
    @ObservationIgnored private let onTokenChange: () -> Void

    init(
        store: any TokenStore,
        launchAtLogin: LaunchAtLoginModel = LaunchAtLoginModel(),
        notifications: NotificationsModel? = nil,
        signIn: SignInModel = SignInModel(),
        updates: UpdatesModel = UpdatesModel(),
        logExport: LogExportModel = LogExportModel(),
        defaults: UserDefaults? = nil,
        onTokenChange: @escaping () -> Void = {}
    ) {
        let defaults = defaults ?? UserDefaults(suiteName: AppModel.nonLiveDefaultsSuite)!
        self.store = store
        self.defaults = defaults
        self.launchAtLogin = launchAtLogin
        self.notifications = notifications ?? NotificationsModel(
            center: InertNotificationCenter(),
            defaults: defaults
        )
        self.signIn = signIn
        self.updates = updates
        self.logExport = logExport
        self.onTokenChange = onTokenChange
        signIn.onGrant = { [weak self] grant in
            try self?.saveGrant(grant)
        }
    }

    /// How the stored token was added, read from defaults alone, so the
    /// popover can word its banner without reading the Keychain.
    var storedTokenSource: TokenSource { TokenSource.read(from: defaults) }

    /// "Sign in again": a new sign-in whose token replaces the stored one
    /// once GitHub grants it. The stored token stays until then. A sign-in
    /// already running is left alone, so its code keeps working.
    func signInAgain() {
        guard !signIn.isInProgress else { return }
        Log.auth.notice("Signing in again")
        signIn.start()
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
        updates.refresh()
        let read = Result { try store.read() }
        switch read {
        case .success(let token):
            status = token != nil ? .stored : .notStored
            tokenSource = token != nil ? TokenSource.read(from: defaults) : nil
            errorMessage = nil
        case .failure:
            status = .unknown
            tokenSource = nil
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
            updates.refresh()
        }
    }

    /// Saves the pasted token. Cancels a pending sign-in, whose token would
    /// otherwise replace this one.
    func save() {
        guard canSave else { return }
        do {
            try store.save(trimmedInput)
            signIn.cancel()
            input = ""
            Log.auth.notice("Saved a pasted token")
            tokenStored(from: .pasted)
        } catch {
            Log.auth.error("Couldn't save a pasted token: \(Log.kind(of: error), privacy: .public)")
            errorMessage = "Couldn't save the token to the Keychain."
        }
    }

    /// Removes the stored token and forgets how it was added: "Sign out" or
    /// "Remove". Cancels a pending sign-in too.
    func remove() {
        do {
            try store.delete()
            signIn.cancel()
            defaults.removeObject(forKey: TokenSource.defaultsKey)
            status = .notStored
            tokenSource = nil
            errorMessage = nil
            Log.auth.notice("Removed the token")
            onTokenChange()
        } catch {
            Log.auth.error("Couldn't remove the token: \(Log.kind(of: error), privacy: .public)")
            errorMessage = "Couldn't remove the token from the Keychain."
        }
    }

    /// Saves a token from "Sign in with GitHub" the way a pasted one is
    /// saved, with its refresh token when GitHub sent one. Throws when the
    /// Keychain refuses it.
    private func saveGrant(_ grant: AccessGrant) throws {
        do {
            try store.save(Credential(grant: grant).stored)
        } catch {
            Log.auth.error("Couldn't save the signed-in token: \(Log.kind(of: error), privacy: .public)")
            throw error
        }
        Log.auth.notice("Signed in: \(grant.logSummary, privacy: .public)")
        tokenStored(from: grant.grantsRequestedScope ? .signIn : .signInWithoutRepo)
    }

    /// Records a newly stored token and reports the change, which makes the
    /// pull request store reload.
    private func tokenStored(from source: TokenSource) {
        defaults.set(source.rawValue, forKey: TokenSource.defaultsKey)
        status = .stored
        tokenSource = source
        errorMessage = nil
        onTokenChange()
    }
}
