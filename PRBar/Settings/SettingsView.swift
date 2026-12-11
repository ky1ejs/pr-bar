import SwiftUI

struct SettingsView: View {
    @Bindable var model: SettingsViewModel
    var onClose: () -> Void
    @State private var showingTokenField = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Settings")
                    .font(.headline)
                Spacer()
                Button("Done", action: onClose)
            }

            Text("GitHub account")
                .font(.subheadline)
            account

            if let message = model.errorMessage {
                Text(message)
                    .foregroundStyle(.red)
            }

            DisclosureGroup(SettingsMessages.useTokenInstead, isExpanded: $showingTokenField) {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("Personal access token", text: $model.input)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.save() }
                    Button("Save") { model.save() }
                        .disabled(!model.canSave)
                }
                .padding(.top, 4)
            }

            Divider()

            Toggle("Launch at login", isOn: Binding(
                get: { model.launchAtLogin.isOn },
                set: { model.launchAtLogin.setEnabled($0) }
            ))
            if model.launchAtLogin.needsApproval {
                Text("Allow PR Bar in System Settings to finish turning this on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Open System Settings") { model.launchAtLogin.openSystemSettings() }
            }
            if let message = model.launchAtLogin.errorMessage {
                Text(message)
                    .foregroundStyle(.red)
            }

            Toggle("Notify about review requests and failed checks", isOn: Binding(
                get: { model.notifications.isEnabled },
                set: { model.notifications.setEnabled($0) }
            ))
            if model.notifications.isEnabled && model.notifications.isDenied {
                Text(SettingsMessages.notificationsDenied)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            updates
        }
    }

    /// Sparkle's update controls and the running version.
    @ViewBuilder
    private var updates: some View {
        Toggle("Automatically check for updates", isOn: Binding(
            get: { model.updates.automaticallyChecks },
            set: { model.updates.setAutomaticallyChecks($0) }
        ))
        HStack {
            Text(model.updates.version.displayText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Spacer()
            Button("Check for Updates…") { model.updates.checkForUpdates() }
                .disabled(!model.updates.canCheckForUpdates)
        }
        HStack {
            Text(SettingsMessages.exportLogs)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Export Logs…") { model.logExport.export() }
        }
        if let message = model.logExport.message {
            Text(message)
                .font(.caption)
                .foregroundStyle(model.logExport.failed ? .red : .secondary)
        }
    }

    @ViewBuilder
    private var account: some View {
        switch model.status {
        case .stored:
            // "Sign in again" runs here while a token is still stored.
            if model.signIn.phase == .idle {
                signedIn
            } else {
                SignInView(model: model.signIn)
            }
        case .notStored:
            SignInView(model: model.signIn)
        case .unknown:
            Label("Token status unknown", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
            Button("Remove token", role: .destructive) { model.remove() }
                .disabled(!model.canRemove)
        }
    }

    @ViewBuilder
    private var signedIn: some View {
        let source = model.tokenSource ?? .pasted
        Label(
            source.isSignIn ? SettingsMessages.signedIn : SettingsMessages.pastedTokenStored,
            systemImage: "checkmark.circle.fill"
        )
        .foregroundStyle(.green)
        if source == .signInWithoutRepo {
            Text(SettingsMessages.missingRepoScope)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            if source.isSignIn {
                Button("Sign in again") { model.signInAgain() }
            }
            Button(source.isSignIn ? "Sign out" : "Remove token", role: .destructive) { model.remove() }
        }
    }
}

/// "Sign in with GitHub" while no token is stored, or "Sign in again" while
/// one is: the button, the code while GitHub waits for the user, or why the
/// last sign-in failed.
private struct SignInView: View {
    let model: SignInModel

    var body: some View {
        switch model.phase {
        case .idle:
            Button("Sign in with GitHub") { model.start() }
                .buttonStyle(.borderedProminent)
        case .requestingCode:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking GitHub for a code…")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancel() }
            }
        case .waiting(let userCode, _, let expiresAt):
            // The model only shows a code whose page is on github.com.
            waiting(userCode: userCode, expiresAt: expiresAt)
        case .failed(let message):
            Text(message)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Start again") { model.start() }
                Button("Cancel") { model.cancel() }
            }
        }
    }

    private func waiting(userCode: String, expiresAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Enter this code on GitHub:")
                .foregroundStyle(.secondary)
            HStack {
                Text(userCode)
                    .font(.system(size: 28, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button(model.codeCopied ? "Copied" : "Copy") { model.copyCode() }
            }
            Button("Open github.com") { model.openVerificationPage() }
                .buttonStyle(.borderedProminent)
            HStack {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Code expires in \(SignInModel.timeLeft(until: expiresAt, now: context.date))")
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancel() }
            }
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Waiting for you to authorize PR Bar on GitHub…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

enum SettingsMessages {
    static let signedIn = "Signed in with GitHub"
    static let pastedTokenStored = "Using a personal access token"
    static let missingRepoScope = "GitHub didn't grant access to private repositories, so pull requests in them may be missing. Sign out and sign in again to grant it."
    static let useTokenInstead = "Use a personal access token instead"
    static let exportLogs = "Save the last day of PR Bar's log to send with a bug report. It never holds tokens, pull request titles or repository names."
    static let notificationsDenied = "Notifications for PR Bar are turned off in System Settings. Allow them under Notifications to get alerts."
}

#Preview {
    SettingsView(model: SettingsViewModel(store: InMemoryTokenStore()), onClose: {})
        .padding()
        .frame(width: 320)
}
