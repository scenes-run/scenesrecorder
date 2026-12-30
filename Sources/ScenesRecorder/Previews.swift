import AppKit
import ScenesRecorderCore
import SwiftUI

/// `ScenesRecorder --previews DIR` draws the permission steps, the settings
/// and the project list, and checks the keys of the list. It works off screen, without focus:
/// the person can use the Mac at the same time.
@MainActor
enum Previews {
    private static let size = NSSize(width: 400, height: 590)

    static func run(folder: URL) async -> Int32 {
        guard Folders.sandbox != nil else { return fail("Set SCENESRECORDER_SANDBOX.") }
        UserDefaults.standard.setVolatileDomain(
            ["microphone": false], forName: UserDefaults.argumentDomain)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let model = AppModel()
            model.showDemo(projects: Demo.projects)
            model.screenRecordingAllowed = true

            let app = TargetApp(name: "TextEdit", bundleID: "com.apple.TextEdit")
            let guides: [(String, Permission, PermissionGuide.Grant)] = [
                ("screen", .screenRecording, .none), ("screen-reopen", .screenRecording, .afterReopen),
                ("resize", .resize(app), .none), ("resize-other-apps", .resize(app), .otherApps),
                ("resize-given", .resize(app), .full), ("microphone", .microphone, .none),
            ]
            for (name, permission, grant) in guides {
                let window = PreviewWindow(PermissionGuide(model: model, permission: permission, preview: grant))
                try await window.draw(to: folder, name)
            }

            try await PreviewWindow(SettingsView(model: model)).draw(to: folder, "settings")

            var chosen: [String] = []
            let list = PreviewWindow(ProjectListPreview { chosen.append($0) })
            try await list.draw(to: folder, "projects")
            for _ in 0..<10 { await list.press("\u{F701}", 125) }
            try await list.draw(to: folder, "projects-down")
            for key in ["c", "a", "f", "e"] { await list.press(key, 0) }
            try await list.draw(to: folder, "projects-search")
            await list.press("\r", 36)
            guard chosen == ["Harbor Café Édition"] else { return fail("Return chose \(chosen).") }
            for key in ["z", "z"] { await list.press(key, 0) }
            try await list.draw(to: folder, "projects-none")
            await list.press("\u{1B}", 53)
            try await list.draw(to: folder, "projects-closed")
            return 0
        } catch {
            return fail(error.localizedDescription)
        }
    }

    private static func fail(_ message: String) -> Int32 {
        print("FAIL \(message)")
        return 1
    }

    /// An off-screen window that views see as the key window.
    private final class PreviewWindow: NSWindow {
        convenience init(_ view: some View) {
            self.init(
                contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: Previews.size),
                styleMask: .borderless, backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            appearance = NSAppearance(named: .darkAqua)
            contentView = NSHostingView(rootView: view
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.stage)
                .preferredColorScheme(.dark))
            orderBack(nil)
        }

        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
        override func constrainFrameRect(_ frame: NSRect, to _: NSScreen?) -> NSRect { frame }

        func draw(to folder: URL, _ name: String) async throws {
            try await Task.sleep(for: .milliseconds(500))
            guard let view = contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { throw CaptureError.stopped("No picture of \(name).") }
            view.cacheDisplay(in: view.bounds, to: image)
            let file = folder.appendingPathComponent("\(name).png")
            try image.representation(using: .png, properties: [:])?.write(to: file)
            print(file.path)
        }

        func press(_ key: String, _ code: UInt16) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                    isARepeat: false, keyCode: code)
                {
                    sendEvent(event)
                }
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }
}

/// The list opens again after a choice, and stays closed after Esc.
private struct ProjectListPreview: View {
    let choose: (String) -> Void
    @State private var open = true
    @State private var selected = Demo.bundle.project

    var body: some View {
        VStack { ProjectField(title: selected.title) { open = true } }
            .padding(.horizontal, 16)
            .padding(.top, 62)
            .frame(maxHeight: .infinity, alignment: .top)
            .projectList(Demo.projects, selected: selected.id, isPresented: $open) { id in
                choose(id)
                selected = Demo.projects.first { $0.id == id } ?? selected
                Task { open = true }
            }
    }
}
