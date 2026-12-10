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

            Label(
                model.hasToken ? "A token is stored" : "No token stored",
                systemImage: model.hasToken ? "checkmark.circle.fill" : "xmark.circle"
            )
            .foregroundStyle(model.hasToken ? .green : .secondary)

            if let message = model.errorMessage {
                Text(message)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Save") { model.save() }
                    .disabled(!model.canSave)
                Button("Remove", role: .destructive) { model.remove() }
                    .disabled(!model.hasToken)
            }
        }
    }
}

#Preview {
    SettingsView(model: SettingsViewModel(store: InMemoryTokenStore()), onClose: {})
        .padding()
        .frame(width: 320)
}
