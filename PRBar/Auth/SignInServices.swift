import AppKit

/// The two steps of the device flow, so the sign-in model can be tested
/// with a fake. `DeviceFlow` is the real one, built only for a live launch.
protocol DeviceFlowing: Sendable {
    func requestCode() async throws(DeviceFlowError) -> DeviceAuthorization
    func pollForToken(_ authorization: DeviceAuthorization) async throws(DeviceFlowError) -> AccessGrant
}

extension DeviceFlow: DeviceFlowing {}

/// A device flow that never reaches GitHub: asking for a code fails at once.
/// Used while hosting tests, in DEBUG fake data mode and as the default.
struct InertDeviceFlow: DeviceFlowing {
    static let message = "sign-in is off in this mode"

    func requestCode() async throws(DeviceFlowError) -> DeviceAuthorization {
        throw .transport(Self.message)
    }

    func pollForToken(_ authorization: DeviceAuthorization) async throws(DeviceFlowError) -> AccessGrant {
        throw .transport(Self.message)
    }
}

/// Opens a URL in the default browser.
@MainActor
protocol URLOpener {
    func open(_ url: URL)
}

/// The real opener: `NSWorkspace`.
struct WorkspaceURLOpener: URLOpener {
    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

/// Opens nothing. Used while hosting tests, in DEBUG fake data mode and as
/// the default.
struct InertURLOpener: URLOpener {
    func open(_ url: URL) {}
}

/// Puts text on the clipboard.
@MainActor
protocol PasteboardWriter {
    func copy(_ text: String)
}

/// The real clipboard: the general `NSPasteboard`.
struct GeneralPasteboard: PasteboardWriter {
    func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// Copies nothing. Used while hosting tests, in DEBUG fake data mode and as
/// the default.
struct InertPasteboard: PasteboardWriter {
    func copy(_ text: String) {}
}
