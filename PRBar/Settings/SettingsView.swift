import SwiftUI

struct SettingsView: View {
    @Bindable var model: SettingsViewModel
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Settings")
                    .font(.headline)
                Spacer()
                Button("Done", action: onClose)
            }

            Text("GitHub token")
                .font(.subheadline)
            SecureField("Personal access token", text: $model.input)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.save() }

            switch model.status {
            case .stored:
                Label("A token is stored", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .notStored:
                Label("No token stored", systemImage: "xmark.circle")
                    .foregroundStyle(.secondary)
            case .unknown:
                Label("Token status unknown", systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            }

            if let message = model.errorMessage {
                Text(message)
                    .foregroundStyle(.red)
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

            HStack {
                Button("Save") { model.save() }
                    .disabled(!model.canSave)
                Button("Remove", role: .destructive) { model.remove() }
                    .disabled(!model.canRemove)
            }
        }
    }
}

enum SettingsMessages {
    static let notificationsDenied = "Notifications for PR Bar are turned off in System Settings. Allow them under Notifications to get alerts."
}

#Preview {
    SettingsView(model: SettingsViewModel(store: InMemoryTokenStore()), onClose: {})
        .padding()
        .frame(width: 320)
}
