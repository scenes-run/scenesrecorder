import AVFoundation
import AppKit

/// A macOS permission that the person gives in System Settings.
enum Permission: String {
    case screenRecording, accessibility, microphone

    var isAllowed: Bool {
        switch self {
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .accessibility: Self.canControlAllApps
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    /// Since macOS 27.3 a person can give Accessibility for some apps only, and
    /// `AXIsProcessTrusted` is then true. The shortcuts need it for all apps.
    static let hasAppChoice = if #available(macOS 27.3, *) { true } else { false }

    private static var canControlAllApps: Bool {
        guard #available(macOS 27.3, *) else { return AXIsProcessTrusted() }
        return isTrusted(for: kAXTrustedCheckTargetAllApplications)
    }

    /// True when the app can control the app BUNDLE, for example its windows.
    static func canControl(_ bundle: String?) -> Bool {
        guard #available(macOS 27.3, *), let bundle else { return canControlAllApps }
        return isTrusted(for: bundle as CFString)
    }

    @available(macOS 27.3, *)
    private static func isTrusted(for target: CFString) -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier: target] as CFDictionary)
    }

    /// Open the page of the permission in System Settings. The request puts the
    /// app in its list: the prompt of macOS alone does not always open the page.
    @MainActor
    func request() {
        switch self {
        case .screenRecording:
            CGRequestScreenCaptureAccess()
        case .accessibility:
            // Before macOS 27.3 each request shows a prompt over the page.
            if Self.hasAppChoice || !Settings.wasRequested(rawValue) {
                Settings.setRequested(rawValue)
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        case .microphone:
            break
        }
        openSettings()
    }

    @MainActor
    private func openSettings() {
        let pane = switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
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

    /// The exit code of the new process, for the permission NAME.
    static func exitCode(_ name: String?) -> Int32 {
        name.flatMap(Permission.init)?.isAllowed == true ? 0 : 1
    }

    static func allowedAfterReopen(_ permission: Permission) async -> Bool {
        guard let app = Bundle.main.executablePath else { return false }
        return await Process.status(of: app, [argument, permission.rawValue]) == 0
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
