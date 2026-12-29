import AVFoundation
import AppKit

/// A macOS permission that the person gives in System Settings.
enum Permission: String {
    case screenRecording, accessibility, microphone

    var isAllowed: Bool {
        switch self {
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .accessibility: AXIsProcessTrusted()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    /// macOS shows its own prompt for the first request only.
    var wasRequested: Bool {
        self == .microphone || Settings.wasRequested(rawValue)
    }

    /// Show the prompt of macOS the first time, then System Settings.
    @MainActor
    func request() {
        guard !wasRequested else { return openSettings() }
        Settings.setRequested(rawValue)
        switch self {
        case .screenRecording:
            CGRequestScreenCaptureAccess()
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .microphone:
            break
        }
    }

    @MainActor
    func openSettings() {
        let pane = switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        case .microphone: "Privacy_Microphone"
        }
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

/// macOS gives Screen Recording to an app only when it starts. A new process of
/// the app sees a grant that the running one does not.
enum ScreenRecordingCheck {
    static let argument = "--screen-recording-allowed"

    /// The exit code of the new process.
    static var exitCode: Int32 { CGPreflightScreenCaptureAccess() ? 0 : 1 }

    static func allowedAfterReopen() async -> Bool {
        guard let app = Bundle.main.executableURL else { return false }
        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = app
            process.arguments = [argument]
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }
}

extension NSApplication {
    /// Quit, then open the app again when this process has ended.
    func reopen() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"",
            "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath,
        ]
        do {
            try process.run()
            terminate(nil)
        } catch {
            NSSound.beep()
        }
    }
}
