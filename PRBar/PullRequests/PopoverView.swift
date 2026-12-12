import AppKit
import SwiftUI

/// The menu bar window: both sections of pull requests, or settings.
struct PopoverView: View {
    /// Both owned by the caller, so they are created once.
    let store: PullRequestStore
    let settings: SettingsViewModel
    @State private var showingSettings = false
    /// Header and footer heights, so the list knows how much room it has.
    @State private var top: CGFloat = 0
    @State private var bottom: CGFloat = 0
    private var chromeHeight: CGFloat { top + bottom }

    var body: some View {
        Group {
            if showingSettings {
                SizedScrollView(chrome: 0) {
                    SettingsView(model: settings) { showingSettings = false }
                        .padding()
                }
            } else {
                content
            }
        }
        .frame(width: PopoverSizing.width, alignment: .leading)
        .onAppear { popoverOpened() }
        // The window is kept between openings, so onAppear alone may not
        // run each time; it becomes key every time it opens.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            popoverOpened()
        }
    }

    private func popoverOpened() {
        settings.popoverOpened(settingsShowing: showingSettings)
        Task { await store.popoverOpened() }
    }

    private func openSettings() {
        // One Keychain read per open: the store reuses the settings read.
        let tokenRead = settings.refresh()
        showingSettings = true
        Task { await store.settingsOpened(tokenRead: tokenRead) }
    }

    /// Shows settings with a new sign-in running, whose code the user
    /// enters on GitHub.
    private func signInAgain() {
        openSettings()
        settings.signInAgain()
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                header
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                Divider()
            }
            .reportHeight { top = $0 }
            mainContent(for: store.tokenState)
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Spacer()
                    Button("Quit PR Bar") {
                        NSApplication.shared.terminate(nil)
                    }
                    .keyboardShortcut("q")
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .reportHeight { bottom = $0 }
        }
    }

    private var header: some View {
        HStack {
            Text("PR Bar")
                .font(.headline)
            Spacer()
            if store.isRefreshing {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                Task { await store.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help("Refresh")
            .accessibilityLabel("Refresh")
            Button(action: openSettings) {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }

    @ViewBuilder
    private func mainContent(for tokenState: PullRequestStore.TokenState) -> some View {
        switch tokenState {
        case .missing:
            MessageView(text: PopoverMessages.noToken, buttonTitle: "Open Settings", action: openSettings)
        case .unreadable:
            MessageView(text: PopoverMessages.tokenUnreadable, buttonTitle: "Open Settings", action: openSettings)
        case .unknown, .present:
            SizedScrollView(chrome: chromeHeight) {
                VStack(alignment: .leading, spacing: 16) {
                    if store.needsNewToken {
                        TokenRejectedBanner(
                            source: settings.storedTokenSource,
                            signInAgain: signInAgain,
                            openSettings: openSettings
                        )
                    }
                    ForEach(PullRequestStore.sections) { section in
                        SectionView(section: section, state: store.state(for: section))
                    }
                }
                .padding()
            }
        }
    }
}

private struct MessageView: View {
    let text: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(buttonTitle, action: action)
        }
        .padding()
    }
}

/// One banner for both sections when GitHub rejected the token and it
/// couldn't be renewed.
private struct TokenRejectedBanner: View {
    let source: TokenSource
    let signInAgain: () -> Void
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(source.isSignIn ? PopoverMessages.signInExpired : PopoverMessages.pastedTokenRejected)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if source.isSignIn {
                Button("Sign in again", action: signInAgain)
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Open Settings", action: openSettings)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct SectionView: View {
    let section: PullRequestSection
    let state: SectionState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(section.title)
                    .font(.subheadline.weight(.semibold))
                if let results = state.results {
                    Text("\(results.pullRequests.count)")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
            }

            // A rejected token is explained once, by the banner above the
            // sections.
            if case .failed(let error) = state.phase, error != .unauthorized {
                if state.results == nil {
                    note(PopoverMessages.error(error), systemImage: "exclamationmark.triangle")
                } else {
                    note(PopoverMessages.refreshFailed(error), systemImage: "exclamationmark.triangle")
                }
            }

            if let results = state.results {
                if results.isPartial {
                    note(PopoverMessages.partial(results.partialErrors), systemImage: "eye.slash")
                }
                if results.pullRequests.isEmpty {
                    Text(PopoverMessages.empty(section))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(results.pullRequests) { pullRequest in
                                PullRequestRow(model: PullRequestRowModel(pullRequest, now: context.date))
                            }
                        }
                    }
                }
            } else if state.phase == .loading || state.phase == .idle {
                Text("Loading…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func note(_ text: String, systemImage: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
        .font(.caption)
        .foregroundStyle(.orange)
    }
}

private struct PullRequestRow: View {
    let model: PullRequestRowModel
    @Environment(\.openURL) private var openURL
    @State private var hovering = false

    var body: some View {
        Button {
            openURL(model.url)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                badgeImage(model.ci)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        Text(model.reference)
                        if model.isDraft {
                            Text("Draft")
                                .padding(.horizontal, 4)
                                .overlay(Capsule().stroke(.secondary))
                        }
                        if let review = model.review {
                            Label(review.label, systemImage: review.symbol)
                                .foregroundStyle(review.tint.color)
                        }
                        Spacer(minLength: 0)
                        Text(model.age)
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(model.url.absoluteString)
    }

    private func badgeImage(_ badge: StatusBadge) -> some View {
        Image(systemName: badge.symbol)
            .foregroundStyle(badge.tint.color)
            .help(badge.label)
            .accessibilityLabel(badge.label)
    }
}

private extension StatusBadge.Tint {
    var color: Color {
        switch self {
        case .green: .green
        case .red: .red
        case .orange: .orange
        case .secondary: .secondary
        }
    }
}

#Preview {
    let store = PullRequestStore(tokenStore: InMemoryTokenStore(), makeClient: { _ in OfflineClient() })
    return PopoverView(store: store, settings: SettingsViewModel(store: InMemoryTokenStore()))
}
