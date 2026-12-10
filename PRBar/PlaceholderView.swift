import SwiftUI

/// Shown in the menu bar window until pull requests are loaded.
struct PlaceholderView: View {
    @State private var settings: SettingsViewModel
    @State private var showingSettings = false

    init(store: any TokenStore = KeychainTokenStore()) {
        _settings = State(initialValue: SettingsViewModel(store: store))
    }

    var body: some View {
        Group {
            if showingSettings {
                SettingsView(model: settings) { showingSettings = false }
            } else {
                content
            }
        }
        .padding()
        .frame(width: 320, alignment: .leading)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("PR Bar")
                    .font(.headline)
                Spacer()
                Button {
                    settings.refresh()
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Settings")
                .accessibilityLabel("Settings")
            }
            Text("Your open pull requests will appear here.")
                .foregroundStyle(.secondary)
            Divider()
            Button("Quit PR Bar") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}

#Preview {
    PlaceholderView(store: InMemoryTokenStore())
}
