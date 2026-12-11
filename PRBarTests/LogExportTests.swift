import Foundation
import OSLog
import Testing
@testable import PRBar

private struct FakeLogReader: LogReading {
    var lines: [LogLine] = []
    var fails = false

    func lines(since date: Date) throws -> [LogLine] {
        if fails { throw CocoaError(.fileReadUnknown) }
        return lines.filter { $0.date >= date }
    }
}

@MainActor
private final class FakeLogSaver: LogFileSaving {
    var saved: [(text: String, name: String)] = []
    var answer: String? = "saved.txt"
    var fails = false

    func save(_ text: String, suggestedName: String) throws -> String? {
        if fails { throw CocoaError(.fileWriteNoPermission) }
        guard let answer else { return nil }
        saved.append((text, suggestedName))
        return answer
    }
}

@MainActor
struct LogExportTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let version = AppVersion(marketing: "1.2.3", build: "45")

    private func model(_ reader: FakeLogReader, _ saver: FakeLogSaver) -> LogExportModel {
        let now = self.now
        return LogExportModel(reader: reader, saver: saver, version: version, now: { now })
    }

    @Test func exportsTheLastDayWithAHeader() throws {
        let reader = FakeLogReader(lines: [
            LogLine(date: now.addingTimeInterval(-2 * 86_400), category: "auth", level: "notice", message: "too old"),
            LogLine(date: now.addingTimeInterval(-60), category: "auth", level: "notice", message: "Renewed the token"),
            LogLine(date: now.addingTimeInterval(-30), category: "load", level: "error", message: "authored failed: HTTP 502"),
        ])
        let saver = FakeLogSaver()
        let export = model(reader, saver)

        export.export()

        let saved = try #require(saver.saved.first)
        #expect(saved.name.hasPrefix("PRBar-log-"))
        #expect(saved.name.hasSuffix(".txt"))
        #expect(saved.text.hasPrefix("PR Bar log\n"))
        #expect(saved.text.contains(version.displayText))
        #expect(saved.text.contains("Tokens are never logged"))
        #expect(!saved.text.contains("too old"))
        #expect(saved.text.contains("notice [auth] Renewed the token\n"))
        #expect(saved.text.contains("error [load] authored failed: HTTP 502\n"))
        #expect(export.message == "Saved saved.txt.")
        #expect(!export.failed)
    }

    @Test func cancellingTheSavePanelShowsNothing() {
        let saver = FakeLogSaver()
        saver.answer = nil
        let export = model(FakeLogReader(), saver)
        export.export()
        #expect(export.message == nil)
    }

    @Test func failuresAreShown() {
        let unreadable = model(FakeLogReader(fails: true), FakeLogSaver())
        unreadable.export()
        #expect(unreadable.failed)
        #expect(unreadable.message == "Couldn't read PR Bar's log.")

        let saver = FakeLogSaver()
        saver.fails = true
        let unwritable = model(FakeLogReader(), saver)
        unwritable.export()
        #expect(unwritable.failed)
        #expect(unwritable.message == "Couldn't save the log file.")
    }

    @Test func emptyLogSaysSo() {
        let text = LogExportModel.format([], version: version, exportedAt: now)
        #expect(text.hasSuffix("No messages.\n"))
    }

    /// The real log: a value left private never reaches the export.
    @Test func privateValuesStayOutOfTheExport() async throws {
        let marker = "export-test-\(UUID().uuidString)"
        let secret = "ghu_\(UUID().uuidString)"
        let since = Date().addingTimeInterval(-5)
        Log.app.notice("\(marker, privacy: .public) carries \(secret)")

        var line: LogLine?
        for _ in 0..<50 {
            line = try ProcessLogReader().lines(since: since).first { $0.message.contains(marker) }
            if line != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let found = try #require(line, "The test message never reached the log")
        #expect(found.category == "app")
        #expect(found.level == "notice")
        #expect(found.message == "\(marker) carries <private>")
        #expect(!found.message.contains(secret))
    }
}

struct LogRedactionTests {
    @Test func keepsOnlyPublicValues() {
        let message = LogRedaction.message(
            format: "%{public}s loaded %{public}ld of %ld for %{private}s and %s",
            arguments: [.text("involved"), .number("3"), .number("7"), .text("secret/repo"), .text("ghu_x")]
        )
        #expect(message == "involved loaded 3 of 7 for <private> and <private>")
    }

    @Test func numbersMarkedPrivateStayPrivate() {
        #expect(LogRedaction.message(format: "%{private}ld left", arguments: [.number("5")]) == "<private> left")
    }

    @Test func percentSignsAreText() {
        #expect(LogRedaction.message(format: "100%% of %{public}@", arguments: [.text("rows")]) == "100% of rows")
    }

    @Test func bytesAndMissingValuesStayPrivate() {
        #expect(LogRedaction.message(format: "%{public}s %{public}@", arguments: [.text(nil), .other]) == "<private> <private>")
    }

    @Test func misalignedArgumentsHideEveryValue() {
        let message = LogRedaction.message(format: "%{public}s and %{public}s", arguments: [.text("ghu_x")])
        #expect(message == "<private> and <private>")
    }
}

struct LogKindTests {
    @Test func kindsNameTheErrorNotItsMessage() {
        #expect(Log.kind(of: URLError(.notConnectedToInternet)) == "URLError -1009")
        #expect(Log.kind(of: GitHubError.graphQL(messages: ["Could not resolve to a Repository with the name 'secret/repo'"])) == "GraphQL errors (1)")
        #expect(!GitHubError.transport("https://example.com/secret").logKind.contains("secret"))
        #expect(!GitHubError.decoding("secret field").logKind.contains("secret"))
    }
}
