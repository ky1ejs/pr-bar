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

            HStack {
                Button("Save") { model.save() }
                    .disabled(!model.canSave)
                Button("Remove", role: .destructive) { model.remove() }
                    .disabled(!model.canRemove)
            }
        }
    }
}

#Preview {
    SettingsView(model: SettingsViewModel(store: InMemoryTokenStore()), onClose: {})
        .padding()
        .frame(width: 320)
}
