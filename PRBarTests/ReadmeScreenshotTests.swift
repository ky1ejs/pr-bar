import AppKit
import SwiftUI
import Testing
@testable import PRBar

/// The pull requests in the README screenshot. Invented: no owner here had a
/// GitHub account when this was written, and every title is made up.
///
/// Rows show their age relative to now, and the popover reads the clock
/// itself, so each pull request is opened a fixed time before the render, in
/// the middle of the range that prints its age ("3h" for 3 hours 30
/// minutes). The rendered text is then the same whenever the script runs.
enum ReadmeScreenshotFixture {
    struct Row {
        let repository: String
        let number: Int
        let title: String
        let isDraft: Bool
        let age: TimeInterval
        let ci: CIStatus
        let review: ReviewState
        /// What the row prints as its age.
        let ageText: String
    }

    static let minute: TimeInterval = 60
    static let hour = 60 * minute
    static let day = 24 * hour

    static let reviewRequested: [Row] = [
        Row(repository: "harborlight-app/tideline", number: 412,
            title: "Stream large CSV exports instead of buffering them in memory",
            isDraft: false, age: 40 * minute + 30, ci: .pending, review: .reviewRequired, ageText: "40m"),
        Row(repository: "quillmark-dev/inkwell", number: 1093,
            title: "Fix an off-by-one in the pagination cursor",
            isDraft: false, age: 3 * hour + 30 * minute, ci: .success, review: .reviewRequired, ageText: "3h"),
        Row(repository: "fernbrook-io/ledger-api", number: 88,
            title: "Reject refunds larger than the original charge",
            isDraft: false, age: 2 * day + 12 * hour, ci: .failure, review: .reviewRequired, ageText: "2d"),
    ]

    static let authored: [Row] = [
        Row(repository: "emberline-hq/parcel-sync", number: 217,
            title: "Retry failed uploads with exponential backoff",
            isDraft: false, age: 1 * day + 12 * hour, ci: .success, review: .approved, ageText: "1d"),
        Row(repository: "emberline-hq/relay", number: 209,
            title: "Show sync conflicts in the activity panel",
            isDraft: false, age: 4 * day + 12 * hour, ci: .failure, review: .changesRequested, ageText: "4d"),
        Row(repository: "fernbrook-io/ledger-api", number: 91,
            title: "Move settings storage to SQLite",
            isDraft: true, age: 6 * hour + 30 * minute, ci: .pending, review: .none, ageText: "6h"),
    ]

    static func pullRequests(_ rows: [Row], now: Date) -> [PullRequest] {
        rows.map { row in
            PullRequest(
                id: "\(row.repository)#\(row.number)",
                number: row.number,
                title: row.title,
                url: URL(string: "https://github.com/\(row.repository)/pull/\(row.number)")!,
                repository: row.repository,
                authorLogin: "octo-author",
                isDraft: row.isDraft,
                createdAt: now.addingTimeInterval(-row.age),
                updatedAt: now.addingTimeInterval(-row.age / 2),
                ciStatus: row.ci,
                reviewState: row.review
            )
        }
    }
}

/// Renders the popover with the fixture above, off screen, at 2x, in light
/// and dark. Run by `scripts/render-screenshot.sh`, which sets
/// `PRBAR_SCREENSHOT_DIR` (as `TEST_RUNNER_PRBAR_SCREENSHOT_DIR`) so the PNGs
/// are written there. Without it, as in a normal test run, the images are
/// rendered and checked but not written.
@MainActor
struct ReadmeScreenshotTests {
    static let outputVariable = "PRBAR_SCREENSHOT_DIR"
    static let scale = 2
    /// Clear space around the card, so its rounded corners show.
    static let margin: CGFloat = 12

    private func loadedStore(now: Date) async -> PullRequestStore {
        let client = FakeClient()
        client.respond(.reviewRequested, with: ReadmeScreenshotFixture.pullRequests(ReadmeScreenshotFixture.reviewRequested, now: now))
        client.respond(.authored, with: ReadmeScreenshotFixture.pullRequests(ReadmeScreenshotFixture.authored, now: now))
        let store = PullRequestStore(tokenStore: InMemoryTokenStore(token: "ghp_screenshot"), makeClient: { _ in client })
        await store.refresh()
        return store
    }

    /// Hosts `view` in an off-screen window with `appearance`, lays it out
    /// until its size stops changing, and draws it into a bitmap at 2x.
    private func render<V: View>(_ view: V, appearance: NSAppearance.Name) async -> NSBitmapImageRep? {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = host
        var last = CGSize.zero
        var stable = 0
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            let now = host.fittingSize
            if now != host.frame.size { window.setContentSize(now) }
            stable = now == last ? stable + 1 : 0
            last = now
            if stable >= 5 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        let size = host.bounds.size
        guard size.width > 0, size.height > 0,
              let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width) * Self.scale,
                pixelsHigh: Int(size.height) * Self.scale,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
              )
        else { return nil }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.retagging(with: .sRGB) ?? rep
    }

    /// The popover's content on a plain rounded card in the window
    /// background colour. The real popover's translucent material, shadow and
    /// arrow are drawn by the system around its window, so they are not here.
    private func card(_ store: PullRequestStore, defaults: TestDefaults) -> some View {
        let settings = SettingsViewModel(store: InMemoryTokenStore(token: "ghp_screenshot"), defaults: defaults.defaults)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return PopoverView(store: store, settings: settings)
            .background(Color(nsColor: .windowBackgroundColor), in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
            .padding(Self.margin)
    }

    @Test func rendersThePopoverInLightAndDark() async throws {
        let directory = ProcessInfo.processInfo.environment[Self.outputVariable].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let now = Date()
        let store = await loadedStore(now: now)

        // The ages the fixture promises, at the time the rows are built.
        for row in ReadmeScreenshotFixture.reviewRequested + ReadmeScreenshotFixture.authored {
            let age = PullRequestRowModel.age(from: now.addingTimeInterval(-row.age), to: Date())
            #expect(age == row.ageText, "\(row.repository)#\(row.number)")
        }
        #expect(store.state(for: .reviewRequested).results?.pullRequests.count == 3)
        #expect(store.state(for: .authored).results?.pullRequests.count == 3)

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let defaults = TestDefaults("readme-screenshot-\(name)")
            let rep = try #require(await render(card(store, defaults: defaults), appearance: appearance))
            let width = Int(PopoverSizing.width + 2 * Self.margin) * Self.scale
            #expect(rep.pixelsWide == width)
            // Six rows, two headings, header and footer: well inside the limit.
            #expect(rep.pixelsHigh > 300 * Self.scale)
            #expect(rep.pixelsHigh < Int(PopoverSizing.maxHeight + 2 * Self.margin) * Self.scale)
            // The corners are clear and the card is not. The point checked
            // is in the list's left padding, so it is background, not text.
            #expect(rep.colorAt(x: 0, y: 0)?.alphaComponent == 0)
            let inside = try #require(rep.colorAt(x: Int(Self.margin + 6) * Self.scale, y: rep.pixelsHigh / 2))
            #expect(inside.alphaComponent == 1)
            // The card's background is light in light and dark in dark.
            let brightness = inside.usingColorSpace(.sRGB)?.brightnessComponent ?? -1
            #expect(name == "light" ? brightness > 0.8 : brightness < 0.3, "\(name): brightness \(brightness)")
            let png = try #require(rep.representation(using: .png, properties: [:]))
            print("readme screenshot: \(name): \(rep.pixelsWide) x \(rep.pixelsHigh) pixels, \(png.count) bytes")
            if let directory {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let file = directory.appendingPathComponent("popover-\(name).png")
                try png.write(to: file)
                print("readme screenshot: wrote \(file.path)")
            }
        }
    }
}
