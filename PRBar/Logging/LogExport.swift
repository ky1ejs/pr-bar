import AppKit
import Foundation
import Observation
import OSLog
import UniformTypeIdentifiers

/// One message from PR Bar's log.
struct LogLine: Equatable, Sendable {
    let date: Date
    let category: String
    let level: String
    let message: String
}

/// Reads PR Bar's own log messages.
protocol LogReading: Sendable {
    /// Messages from PR Bar's subsystem logged at or after `date`, oldest
    /// first.
    func lines(since date: Date) throws -> [LogLine]
}

/// Reads this process's messages from unified logging. An app can read only
/// its own process's log without admin rights, so the log starts when PR
/// Bar last launched.
///
/// A process reading its own log gets private values in full, so each
/// message is rebuilt from its format string and arguments, with every
/// value that wasn't logged as public replaced by `<private>`
/// (`LogRedaction`). `composedMessage` is never used.
struct ProcessLogReader: LogReading {
    func lines(since date: Date) throws -> [LogLine] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@", Log.subsystem)
        return try store.getEntries(at: store.position(date: date), matching: predicate)
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.date >= date }
            .map { entry in
                LogLine(
                    date: entry.date,
                    category: entry.category,
                    level: Self.name(entry.level),
                    message: LogRedaction.message(format: entry.formatString, arguments: Self.arguments(entry.components))
                )
            }
    }

    /// One argument per placeholder. A component with no placeholder holds
    /// only the text after the last one.
    private static func arguments(_ components: [OSLogMessageComponent]) -> [LogRedaction.Argument] {
        components.filter { !$0.placeholder.isEmpty }.map { component -> LogRedaction.Argument in
            switch component.argumentCategory {
            case .string: .text(component.argumentStringValue)
            case .int64: .number(String(component.argumentInt64Value))
            case .uInt64: .number(String(component.argumentUInt64Value))
            case .double: .number(String(component.argumentDoubleValue))
            case .data, .undefined: .other
            @unknown default: .other
            }
        }
    }

    private static func name(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        case .undefined: "default"
        @unknown default: "level \(level.rawValue)"
        }
    }
}

/// Asks where to save the exported log and writes it.
@MainActor
protocol LogFileSaving {
    /// Shows a save panel. Returns the file's name once saved, nil when the
    /// user cancelled. Throws when the file couldn't be written.
    func save(_ text: String, suggestedName: String) throws -> String?
}

/// The real one: an `NSSavePanel`.
struct SavePanelLogSaver: LogFileSaving {
    func save(_ text: String, suggestedName: String) throws -> String? {
        // PR Bar has no Dock icon; bring it forward so the panel shows on top.
        NSApplication.shared.activate()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.lastPathComponent
    }
}

/// Saves nothing. Used while hosting tests, in DEBUG fake data mode and as
/// the default.
struct InertLogSaver: LogFileSaving {
    func save(_ text: String, suggestedName: String) throws -> String? { nil }
}

/// "Export Logs…" in settings: the last day of PR Bar's log as a text file.
@MainActor
@Observable
final class LogExportModel {
    /// How far back the export goes.
    static let window: TimeInterval = 24 * 60 * 60

    /// What happened to the last export, for settings to show.
    private(set) var message: String?
    /// Whether `message` reports a failure.
    private(set) var failed = false

    @ObservationIgnored private let reader: any LogReading
    @ObservationIgnored private let saver: any LogFileSaving
    @ObservationIgnored private let version: AppVersion
    @ObservationIgnored private let now: () -> Date

    init(
        reader: any LogReading = ProcessLogReader(),
        saver: any LogFileSaving = InertLogSaver(),
        version: AppVersion = .current,
        now: @escaping () -> Date = { Date() }
    ) {
        self.reader = reader
        self.saver = saver
        self.version = version
        self.now = now
    }

    func export() {
        let exportedAt = now()
        let lines: [LogLine]
        do {
            lines = try reader.lines(since: exportedAt.addingTimeInterval(-Self.window))
        } catch {
            Log.app.error("Couldn't read the log: \(Log.kind(of: error), privacy: .public)")
            report("Couldn't read PR Bar's log.", failed: true)
            return
        }
        let text = Self.format(lines, version: version, exportedAt: exportedAt)
        do {
            guard let name = try saver.save(text, suggestedName: Self.fileName(exportedAt)) else {
                message = nil
                return
            }
            Log.app.notice("Exported \(lines.count, privacy: .public) log messages")
            report("Saved \(name).", failed: false)
        } catch {
            Log.app.error("Couldn't write the exported log: \(Log.kind(of: error), privacy: .public)")
            report("Couldn't save the log file.", failed: true)
        }
    }

    private func report(_ text: String, failed: Bool) {
        message = text
        self.failed = failed
    }

    /// "PRBar-log-2026-12-11-0814.txt", in the user's time zone.
    static func fileName(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return "PRBar-log-\(formatter.string(from: date)).txt"
    }

    /// A header, then one line per message: an ISO 8601 time in UTC, the
    /// level, the category and the message.
    static func format(_ lines: [LogLine], version: AppVersion, exportedAt: Date) -> String {
        let time = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var text = """
            PR Bar log
            \(version.displayText), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
            Exported \(exportedAt.formatted(time)). Covers the last 24 hours, back to when PR Bar last launched.
            Tokens are never logged. Values not logged as public show as <private>.


            """
        if lines.isEmpty {
            text += "No messages.\n"
        }
        for line in lines {
            text += "\(line.date.formatted(time)) \(line.level) [\(line.category)] \(line.message)\n"
        }
        return text
    }
}
