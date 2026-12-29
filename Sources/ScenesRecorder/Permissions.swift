import AVFoundation
import AppKit

/// Another app, whose window the recorder can resize.
struct TargetApp: Hashable {
    let name: String
    let bundleID: String

    var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
    var icon: NSImage? { url.map { NSWorkspace.shared.icon(forFile: $0.path) } }
}

/// A macOS permission that the person gives in System Settings.
enum Permission: Hashable {
    case screenRecording, microphone
    /// Accessibility, asked only when the person resizes a window of the app.
    case resize(TargetApp)

    var isAllowed: Bool {
        switch self {
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .resize(let app): Self.canControl(app.bundleID)
        }
    }

    /// Since macOS 27.3 a person gives Accessibility for each app to control.
    /// `AXIsProcessTrusted` is then true when one app is in the list.
    static let hasAppChoice = if #available(macOS 27.3, *) { true } else { false }

    /// True when the app can control the windows of the app BUNDLE.
    static func canControl(_ bundle: String?) -> Bool {
        guard #available(macOS 27.3, *) else { return AXIsProcessTrusted() }
        let target = bundle.map { $0 as CFString } ?? kAXTrustedCheckTargetAllApplications
        return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier: target] as CFDictionary)
    }

    /// Open the page of the permission in System Settings. The request puts the
    /// app in its list: the prompt of macOS alone does not always open the page.
    @MainActor
    func request() {
        switch self {
        case .screenRecording:
            CGRequestScreenCaptureAccess()
        case .resize:
            // Before macOS 27.3 each request shows a prompt over the page.
            if Self.hasAppChoice || !Settings.requestedAccessibility {
                Settings.requestedAccessibility = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        case .microphone:
            break
        }
        let pane = switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .resize: "Privacy_Accessibility"
        case .microphone: "Privacy_Microphone"
        }
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

/// macOS gives some permissions to an app only when it starts. A new process of
/// the app sees a grant that the running one does not.
enum PermissionCheck {
    static let argument = "--permission-allowed"

    /// The exit code of the new process. APP is the bundle ID of the app to
    /// resize, or nil for Screen Recording.
    static func exitCode(_ app: String?) -> Int32 {
        (app.map { Permission.canControl($0) } ?? Permission.screenRecording.isAllowed) ? 0 : 1
    }

    static func allowedAfterReopen(_ permission: Permission) async -> Bool {
        guard let path = Bundle.main.executablePath else { return false }
        return switch permission {
        case .screenRecording: await Process.status(of: path, [argument]) == 0
        case .resize(let app): await Process.status(of: path, [argument, app.bundleID]) == 0
        case .microphone: false
        }
    }
}

extension NSApplication {
    /// Quit, then open APP when this process has ended.
    func reopen(_ app: URL = Bundle.main.bundleURL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"",
            "sh", String(ProcessInfo.processInfo.processIdentifier), app.path,
        ]
        do {
            try process.run()
            terminate(nil)
        } catch {
            NSSound.beep()
        }
    }
}
