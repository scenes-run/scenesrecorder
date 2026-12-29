import AppKit
import SwiftUI

@main
@MainActor
enum ScenesRecorderApp {
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.first == PermissionCheck.argument { exit(PermissionCheck.exitCode(arguments.dropFirst().first)) }
        if arguments.first == "--selftest" {
            _ = NSApplication.shared
            Task {
                exit(await SelfTest.run(arguments: Array(arguments.dropFirst())))
            }
            RunLoop.main.run()
        }
        if arguments.first == "--previews", let folder = arguments.dropFirst().first {
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { exit(await Previews.run(folder: URL(fileURLWithPath: folder, isDirectory: true))) }
            NSApplication.shared.run()
        }
        if arguments.first == "--screenshots", let folder = arguments.dropFirst().first {
            NSApplication.shared.setActivationPolicy(.regular)
            Task { exit(await Screenshots.run(folder: URL(fileURLWithPath: folder, isDirectory: true))) }
            NSApplication.shared.run()
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var panel: NSPanel?
    private var model: AppModel?

    func applicationDidFinishLaunching(_: Notification) {
        Settings.useOldValues()
        let model = AppModel()
        self.model = model
        NSApp.mainMenu = makeMenu()

        let panel = RecorderPanel(model: model)
        panel.delegate = self
        if !panel.setFrameUsingName("ScenesRecorderPanel") {
            if let screen = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: screen.maxX - 420, y: screen.maxY - 720))
            }
        }
        panel.setFrameAutosaveName("ScenesRecorderPanel")
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        NSApp.activate()
        Task { await model.updater.check() }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        panel?.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let model, let session = model.session else { return .terminateNow }
        Task {
            await session.end()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationDidBecomeActive(_: Notification) {
        model?.refreshPermissions()
    }

    func windowDidBecomeKey(_: Notification) {
        guard let model else { return }
        Task { await model.refreshSetup() }
    }

    func windowShouldClose(_: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About ScenesRecorder", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settings = appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide ScenesRecorder", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit ScenesRecorder", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.windowsMenu = window
        return main
    }

    @objc private func openSettings() {
        model?.showSettings = true
        panel?.makeKeyAndOrderFront(nil)
    }
}

/// The recorder window floats over the recorded app and takes keys without
/// taking the focus from it.
final class RecorderPanel: NSPanel {
    convenience init(model: AppModel) {
        self.init(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        // Mission Control hides a floating window that is not managed.
        collectionBehavior = [.managed, .fullScreenAuxiliary, .moveToActiveSpace]
        backgroundColor = NSColor(Theme.stage)
        appearance = NSAppearance(named: .darkAqua)
        minSize = NSSize(width: 360, height: 300)
        contentView = NSHostingView(rootView: RootView(model: model))
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// A panel closes on Esc by default; here Esc belongs to the views.
    override func cancelOperation(_: Any?) {}
}

struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if let session = model.session {
                SessionView(model: model, session: session)
            } else {
                SetupView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.stage)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .sheet(isPresented: $model.showSettings) {
            SettingsView(model: model)
        }
    }
}
