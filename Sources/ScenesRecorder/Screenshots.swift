import AppKit
@preconcurrency import ScreenCaptureKit
import ScenesRecorderCore
import SwiftUI

/// `ScenesRecorder --screenshots DIR` makes the pictures of the README: the
/// real views with the demo project, on a demo window. Run it with
/// `scripts/screenshots.sh`, from a terminal that has Screen Recording access.
@MainActor
enum Screenshots {
    private static let size = NSSize(width: 400, height: 590)

    static func run(folder: URL) async -> Int32 {
        guard Folders.sandbox != nil else { return fail("Set SCENESRECORDER_SANDBOX.") }
        // The same pictures on each Mac: these win over the saved settings.
        UserDefaults.standard.setVolatileDomain([
            "skipsAccessibility": true, "skipCovered": true, "microphone": false, "textScale": 1.0,
            "videoHeight": 1080, "frameRate": 60, "codec": "h264", "line.demo": 0,
        ], forName: UserDefaults.argumentDomain)
        do {
            let source = try await demoSource()

            var (model, panel) = try await open(source, takes: [])
            try await capture(panel, to: folder, "setup")

            await model.start()
            guard let session = model.session, let line = session.line else { return fail(model.startError ?? "No session.") }
            session.next()
            try await wait { session.takeStart != nil }
            try await Task.sleep(for: .seconds(line.plannedS * 0.64))
            try await capture(panel, to: folder, "recording")
            await model.endSession()
            panel.close()

            // Every line but the last has its take: one more ends the script.
            (model, panel) = try await open(source, takes: uploadedTakes())
            await model.start()
            guard let last = model.session else { return fail(model.startError ?? "No session.") }
            last.next()
            try await wait { last.takeStart != nil }
            last.next()
            try await wait { last.phase == .done }
            try await capture(panel, to: folder, "done")
            await model.endSession()
            return 0
        } catch {
            return fail(error.localizedDescription)
        }
    }

    private static func fail(_ message: String) -> Int32 {
        print("FAIL \(message)")
        return 1
    }

    /// The recorder on the demo project. TAKES are its records on this Mac.
    private static func open(_ source: CaptureSource, takes: [Take]) async throws -> (AppModel, RecorderPanel) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(takes).write(to: Folders.support.appendingPathComponent("takes.json"))
        let model = AppModel()
        model.showDemo()
        let panel = RecorderPanel(model: model)
        panel.setContentSize(size)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // The setup view reads the windows of this Mac first.
        try await wait { !model.sources.isEmpty }
        model.choose(source)
        try await wait { model.thumbnails[source.id] != nil }
        return (model, panel)
    }

    private static func uploadedTakes() -> [Take] {
        let bundle = Demo.bundle
        let lines = buildLinePlans(script: parseRecordingScript(bundle.scripts[0].text), clips: bundle.clips)
        return lines.dropFirst(bundle.shots.count).dropLast().map { line in
            var take = Take(
                projectID: bundle.project.id, projectSlug: bundle.project.slug, scriptRevisionID: nil,
                line: line, takeNumber: 1, fileName: "\(line.code).mp4")
            take.owner = Demo.account.owner
            take.status = .uploaded
            take.uploadedAt = Date()
            take.durationS = line.plannedS + 0.4
            return take
        }
    }

    private static func demoSource() async throws -> CaptureSource {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Harbor"
        window.level = .floating
        window.contentView = NSHostingView(rootView: DemoWindow().ignoresSafeArea())
        window.center()
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(500))
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let found = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
        else { throw CaptureError.stopped("No demo window.") }
        return CaptureSource(
            kind: .window(found), title: "Harbor", subtitle: "Overview",
            icon: ImageRenderer(content: DemoIcon().frame(width: 64, height: 64)).nsImage, bundleID: nil)
    }

    private static func capture(_ panel: NSPanel, to folder: URL, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(name == "recording" ? 0 : 700))
        let file = folder.appendingPathComponent("\(name).png").path
        guard await Process.status(of: "/usr/sbin/screencapture", ["-x", "-o", "-l", "\(panel.windowNumber)", file]) == 0
        else { throw CaptureError.stopped("No picture of the window.") }
        print(file)
    }

    private static func wait(until ready: () -> Bool) async throws {
        for _ in 0..<150 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CaptureError.stopped("The app did not get ready.")
    }
}

private struct DemoIcon: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(LinearGradient(colors: [.teal, .blue], startPoint: .top, endPoint: .bottom))
            .overlay { Image(systemName: "sailboat.fill").font(.system(size: 34)).foregroundStyle(.white) }
    }
}

/// The recorded app of the pictures: a page of an invented product.
private struct DemoWindow: View {
    private let bars: [CGFloat] = [0.32, 0.45, 0.38, 0.55, 0.5, 0.68, 0.6, 0.74, 0.7, 0.86, 0.8, 0.95]
    private let ink = Color(red: 0.11, green: 0.16, blue: 0.24)

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    DemoIcon().frame(width: 64, height: 64).scaleEffect(0.6).frame(width: 40, height: 40)
                    Text("Harbor").font(.system(size: 24, weight: .bold))
                }
                ForEach(["Overview", "Releases", "Traffic", "Team"], id: \.self) { item in
                    Text(item)
                        .font(.system(size: 19, weight: .medium))
                        .opacity(item == "Overview" ? 1 : 0.6)
                        .padding(.horizontal, 14)
                        .frame(width: 200, height: 44, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(item == "Overview" ? 0.14 : 0)))
                }
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(.top, 60)
            .padding(.horizontal, 24)
            .background(ink)
            VStack(alignment: .leading, spacing: 26) {
                HStack {
                    Text("Overview").font(.system(size: 38, weight: .bold))
                    Spacer()
                    Text("Release")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .frame(height: 46)
                        .background(Capsule().fill(.teal))
                }
                HStack(spacing: 22) {
                    card("Releases", "128")
                    card("Uptime", "99.99%")
                    card("Rollout", "10%")
                }
                HStack(alignment: .bottom, spacing: 18) {
                    ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                        RoundedRectangle(cornerRadius: 8)
                            .fill(index > 8 ? Color.teal : Color.teal.opacity(0.3))
                            .frame(height: bar * 270)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(26)
                .background(RoundedRectangle(cornerRadius: 18).fill(.white))
            }
            .foregroundStyle(ink)
            .padding(36)
            .background(Color(red: 0.94, green: 0.96, blue: 0.97))
        }
        .environment(\.colorScheme, .light)
    }

    private func card(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 17, weight: .medium)).opacity(0.6)
            Text(value).font(.system(size: 34, weight: .bold))
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18).fill(.white))
    }
}
