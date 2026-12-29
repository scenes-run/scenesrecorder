import AppKit
import ApplicationServices
@preconcurrency import ScreenCaptureKit

@_silgen_name("_AXUIElementGetWindow")
private func axWindowID(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

enum Permissions {
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var accessibility: Bool { AXIsProcessTrusted() }

    static func requestScreenRecording() {
        let first = Settings.isFirstRequest("screenRecording")
        if !CGRequestScreenCaptureAccess(), !first {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
    }

    static func requestAccessibility() {
        let key = "AXTrustedCheckOptionPrompt"
        let first = Settings.isFirstRequest("accessibility")
        if !AXIsProcessTrustedWithOptions([key: true] as CFDictionary), !first {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }

    private static func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}

enum WindowSizerError: LocalizedError {
    case noAccess, notFound, refused

    var errorDescription: String? {
        switch self {
        case .noAccess: "Resizing a window needs Accessibility access."
        case .notFound: "The window is gone."
        case .refused: "The app refused the new size."
        }
    }
}

/// Resizes the window of another app with the Accessibility API.
enum WindowSizer {
    /// The sizes that fit on the screen of WINDOW.
    static func fittingSizes(for window: SCWindow) -> [WindowSize] {
        let visible = screen(of: window)?.visibleFrame.size ?? CGSize(width: 1920, height: 1080)
        return WindowSize.presets.filter {
            CGFloat($0.width) <= visible.width && CGFloat($0.height) <= visible.height
        }
    }

    /// The frame of a window now (top-left coordinates), from the window server.
    static func liveFrame(of id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? [String: CGFloat]
        else { return nil }
        return CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
    }

    static func isOnScreen(_ window: SCWindow) -> Bool {
        let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], window.windowID) as? [[String: Any]]
        return info?.first?[kCGWindowIsOnscreen as String] as? Bool == true
    }

    /// Why the area of window ID does not show that window, or nil when it
    /// does. A take records the area, so it would record what is there.
    /// During a take, the recorded app can open its own windows on top.
    static func problem(with window: SCWindow, duringTake: Bool = false) -> String? {
        let id = window.windowID
        let name = window.title.flatMap { $0.isEmpty ? nil : $0 } ?? "The window"
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              info[kCGWindowIsOnscreen as String] as? Bool == true,
              let frame = bounds(of: info)
        else { return "\(name) is not on screen." }
        let pid = info[kCGWindowOwnerPID as String] as? pid_t
        let own = ProcessInfo.processInfo.processIdentifier
        let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], id)
            as? [[String: Any]] ?? []
        for other in above {
            guard other[kCGWindowLayer as String] as? Int == 0,
                  let owner = other[kCGWindowOwnerPID as String] as? pid_t, owner != own,
                  (other[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let rect = bounds(of: other)
            else { continue }
            let title = other[kCGWindowName as String] as? String ?? ""
            // Pop-ups of the recorded app have no title; its other windows do.
            guard owner != pid || (!duringTake && !title.isEmpty) else { continue }
            if rect.intersection(frame).area > frame.area * 0.02 {
                let app = other[kCGWindowOwnerName as String] as? String ?? "Another window"
                return "\(owner == pid && !title.isEmpty ? title : app) covers \(name)."
            }
        }
        return nil
    }

    private static func bounds(of info: [String: Any]) -> CGRect? {
        guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        return CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
    }

    /// Bring WINDOW to the front: other windows on its area would be recorded.
    static func raise(_ window: SCWindow?) {
        guard let window, let pid = window.owningApplication?.processID else { return }
        if let element = element(for: window, pid: pid) {
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    static func resize(_ window: SCWindow, to size: CGSize) throws {
        guard Permissions.accessibility else { throw WindowSizerError.noAccess }
        guard let pid = window.owningApplication?.processID, let element = element(for: window, pid: pid) else {
            throw WindowSizerError.notFound
        }
        // Keep the window on its screen: move it first when the new size
        // would go past the edge of the visible area.
        if let visible = screen(of: window)?.visibleFrame, let primary = NSScreen.screens.first {
            // AX uses top-left coordinates from the top of the primary screen.
            let top = primary.frame.maxY - visible.maxY
            var origin = (liveFrame(of: window.windowID) ?? window.frame).origin
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, top), top + visible.height - size.height)
            var point = origin
            if let value = AXValueCreate(.cgPoint, &point) {
                AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
            }
        }
        var target = size
        guard let value = AXValueCreate(.cgSize, &target),
              AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
        else { throw WindowSizerError.refused }
    }

    private static func element(for window: SCWindow, pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement]
        else { return nil }
        if let match = windows.first(where: { element in
            var id: CGWindowID = 0
            return axWindowID(element, &id) == .success && id == window.windowID
        }) {
            return match
        }
        return windows.first { title(of: $0) == window.title } ?? windows.first
    }

    private static func title(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
        return value as? String
    }

    /// The pixel scale of the screen that shows most of FRAME (top-left based).
    static func scale(at frame: CGRect) -> CGFloat {
        screen(of: frame)?.backingScaleFactor ?? 2
    }

    private static func screen(of window: SCWindow) -> NSScreen? {
        screen(of: liveFrame(of: window.windowID) ?? window.frame)
    }

    private static func screen(of frame: CGRect) -> NSScreen? {
        guard let primary = NSScreen.screens.first else { return nil }
        // Window frames are top-left based; NSScreen frames bottom-left.
        let flipped = CGRect(
            x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        return NSScreen.screens.max { a, b in
            a.frame.intersection(flipped).area < b.frame.intersection(flipped).area
        }
    }
}
