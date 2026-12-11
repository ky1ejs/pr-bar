import Foundation
import Observation

/// Runs "Sign in with GitHub": asks for a code, shows it, and polls until
/// GitHub returns a token, the user cancels, or the flow fails.
///
/// The settings view model owns it, and the app creates that once, so the
/// sign-in outlives the settings view and the popover: closing either
/// leaves polling running. Only `cancel()`, `start()` again, or the flow
/// ending stops it.
@MainActor
@Observable
final class SignInModel {
    enum Phase: Equatable {
        /// Nothing running.
        case idle
        /// Asking GitHub for a code.
        case requestingCode
        /// Showing the code while polling for the token. `verificationURL`
        /// is always an `https` page on github.com.
        case waiting(userCode: String, verificationURL: URL, expiresAt: Date)
        /// The flow ended without a token. Shown with a way to start again.
        case failed(message: String)
    }

    private(set) var phase: Phase = .idle
    /// True after the code was copied, until the next sign-in starts.
    private(set) var codeCopied = false

    @ObservationIgnored let flow: any DeviceFlowing
    @ObservationIgnored let urlOpener: any URLOpener
    @ObservationIgnored let pasteboard: any PasteboardWriter
    /// Called on the main actor with the granted token. Saves it; a throw
    /// ends the sign-in with `saveFailedMessage`. The settings view model
    /// sets it.
    @ObservationIgnored var onGrant: (AccessGrant) throws -> Void = { _ in }

    /// The running sign-in, so tests can wait for it to end. Nothing waits
    /// on it in the app.
    @ObservationIgnored private(set) var running: Task<Void, Never>?
    /// The sign-in that `start()` or `cancel()` stopped last, so tests can
    /// wait for it to end.
    @ObservationIgnored private(set) var replaced: Task<Void, Never>?
    /// Bumped by each start and cancel, so an ended or replaced sign-in
    /// changes nothing.
    @ObservationIgnored private var generation = 0

    static let saveFailedMessage = "Signed in, but couldn't save the token to the Keychain."

    init(
        flow: any DeviceFlowing = InertDeviceFlow(),
        urlOpener: any URLOpener = InertURLOpener(),
        pasteboard: any PasteboardWriter = InertPasteboard()
    ) {
        self.flow = flow
        self.urlOpener = urlOpener
        self.pasteboard = pasteboard
    }

    /// Whether a sign-in is asking for a code or polling.
    var isInProgress: Bool {
        switch phase {
        case .requestingCode, .waiting: true
        case .idle, .failed: false
        }
    }

    /// Starts a sign-in, cancelling any that is running.
    func start() {
        stop()
        let generation = self.generation
        let flow = self.flow
        phase = .requestingCode
        codeCopied = false
        running = Task {
            do throws(DeviceFlowError) {
                let authorization = try await flow.requestCode()
                guard generation == self.generation else { return }
                // Only a github.com page may reach the opener, whichever
                // flow produced the code.
                guard DeviceFlow.isGitHubVerificationURL(authorization.verificationURL) else {
                    throw .untrustedVerificationURL
                }
                phase = .waiting(
                    userCode: authorization.userCode,
                    verificationURL: authorization.verificationURL,
                    expiresAt: authorization.expiresAt
                )
                let grant = try await flow.pollForToken(authorization)
                guard generation == self.generation else { return }
                finish(with: grant)
            } catch {
                guard generation == self.generation else { return }
                running = nil
                if error == .cancelled {
                    Log.auth.notice("Sign-in cancelled")
                } else {
                    Log.auth.error("Sign-in failed: \(error.logKind, privacy: .public)")
                }
                phase = error == .cancelled ? .idle : .failed(message: error.localizedDescription)
            }
        }
    }

    /// Stops the running sign-in, if any, and forgets any failure.
    func cancel() {
        stop()
        phase = .idle
    }

    /// Copies the user code to the clipboard.
    func copyCode() {
        guard case .waiting(let userCode, _, _) = phase else { return }
        pasteboard.copy(userCode)
        codeCopied = true
    }

    /// Opens the page where the user enters the code.
    func openVerificationPage() {
        guard case .waiting(_, let url, _) = phase else { return }
        urlOpener.open(url)
    }

    private func finish(with grant: AccessGrant) {
        running = nil
        do {
            try onGrant(grant)
            phase = .idle
        } catch {
            phase = .failed(message: Self.saveFailedMessage)
        }
    }

    private func stop() {
        generation += 1
        if let running {
            running.cancel()
            replaced = running
        }
        running = nil
    }

    /// The time left before `expiresAt`, as minutes and seconds, never
    /// below zero: "14:05".
    static func timeLeft(until expiresAt: Date, now: Date) -> String {
        let seconds = max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
