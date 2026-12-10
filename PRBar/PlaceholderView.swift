import SwiftUI

/// Shown in the menu bar window until pull requests are loaded.
struct PlaceholderView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PR Bar")
                .font(.headline)
            Text("Your open pull requests will appear here.")
                .foregroundStyle(.secondary)
            Divider()
            Button("Quit PR Bar") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding()
        .frame(width: 320, alignment: .leading)
    }
}

#Preview {
    PlaceholderView()
}
