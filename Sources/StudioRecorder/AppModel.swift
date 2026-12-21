import AppKit
import Foundation
import Observation
import StudioRecorderCore

/// The state of the app: the setup choices, then the running session.
@MainActor
@Observable
final class AppModel {
    enum Load<T> {
        case idle, loading, loaded(T), failed(String)

        var value: T? {
            if case .loaded(let value) = self { return value }
            return nil
        }
    }

    let store = TakeStore()

    var projects: Load<[StudioProject]> = .idle
    var bundle: Load<ProjectBundle> = .idle
    var projectID: String? = Settings.lastProjectID
    var scriptID: String? = Settings.lastScriptID
    /// A script opened from a file instead of Studio.
    var localScript: (name: String, text: String)?

    var sources: [CaptureSource] = []
    var source: CaptureSource?
    var thumbnails: [String: NSImage] = [:]
    var windowSize: WindowSize? = Settings.windowSize {
        didSet { Settings.windowSize = windowSize }
    }
    var videoHeight: VideoHeight = Settings.videoHeight {
        didSet { Settings.videoHeight = videoHeight }
    }

    var screenRecordingAllowed = Permissions.screenRecording
    var accessibilityAllowed = Permissions.accessibility
    var session: Session?
    var startError: String?
    var starting = false
    var showSettings = false
    var showTakes = false

    init() {
        HotkeyCenter.shared.handler = { [weak self] action in
            guard let session = self?.session else { return }
            switch action {
            case .next: session.next()
            case .redo: session.redo()
            }
        }
        HotkeyCenter.shared.reload()
    }

    // MARK: Studio

    func loadProjects() async {
        if case .loading = projects { return }
        projects = .loading
        do {
            let items = try await Bridge.current().projects()
            projects = .loaded(items)
            if projectID == nil || !items.contains(where: { $0.id == projectID }) {
                projectID = items.first { $0.kind == "custom" && $0.status == "in_progress" }?.id ?? items.first?.id
            }
            if let projectID { await selectProject(projectID) }
        } catch {
            projects = .failed(error.localizedDescription)
        }
    }

    func selectProject(_ id: String) async {
        projectID = id
        Settings.lastProjectID = id
        bundle = .loading
        do {
            let loaded = try await Bridge.current().project(id)
            guard projectID == id else { return }
            bundle = .loaded(loaded)
            if !loaded.scripts.contains(where: { $0.id == scriptID }) {
                scriptID = (loaded.scripts.first { $0.status == "approved" } ?? loaded.scripts.first)?.id
            }
            Settings.lastScriptID = scriptID
        } catch {
            guard projectID == id else { return }
            bundle = .failed(error.localizedDescription)
        }
    }

    func selectScript(_ id: String) {
        scriptID = id
        localScript = nil
        Settings.lastScriptID = id
    }

    var project: StudioProject? {
        guard let projectID else { return nil }
        return projects.value?.first { $0.id == projectID } ?? bundle.value?.project
    }

    var script: StudioScript? {
        bundle.value?.scripts.first { $0.id == scriptID }
    }

    /// The lines of the chosen script, timed by the voice-over clips.
    var lines: [LinePlan] {
        let text = localScript?.text ?? script?.text ?? ""
        let parsed = parseRecordingScript(text)
        return buildLinePlans(script: parsed, clips: bundle.value?.clips ?? [])
    }

    func openScriptFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md")!, .plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return }
        localScript = (url.deletingPathExtension().lastPathComponent, text)
    }

    // MARK: Sources

    func refreshPermissions() {
        let hadAccessibility = accessibilityAllowed
        screenRecordingAllowed = Permissions.screenRecording
        accessibilityAllowed = Permissions.accessibility
        if accessibilityAllowed != hadAccessibility { HotkeyCenter.shared.reload() }
    }

    func loadSources() async {
        refreshPermissions()
        guard screenRecordingAllowed else { return }
        guard let list = try? await CaptureSources.list() else { return }
        sources = list
        if let source, let fresh = list.first(where: { $0.id == source.id }) {
            self.source = fresh
        } else {
            source = CaptureSources.find(Settings.lastSource, in: list) ?? list.first
        }
        for item in list where thumbnails[item.id] == nil {
            Task {
                if let image = await CaptureSources.thumbnail(of: item) { thumbnails[item.id] = image }
            }
        }
    }

    func choose(_ source: CaptureSource) {
        self.source = source
        Settings.lastSource = source.memory
        Task {
            if let image = await CaptureSources.thumbnail(of: source) { thumbnails[source.id] = image }
        }
    }

    // MARK: Session

    var canStart: Bool {
        project != nil && source != nil && !lines.isEmpty && screenRecordingAllowed && !starting
    }

    func start() async {
        guard var source, let project else { return }
        starting = true
        startError = nil
        defer { starting = false }
        if let size = windowSize, let window = source.window, window.frame.size != size.size {
            do {
                try WindowSizer.resize(window, to: size.size)
                try? await Task.sleep(for: .milliseconds(250))
                source = await CaptureSources.refresh(source)
                self.source = source
            } catch {
                startError = error.localizedDescription
                return
            }
        }
        let title = localScript?.name ?? script?.label ?? "Script"
        let session = Session(
            project: project, scriptID: localScript == nil ? scriptID : nil, scriptTitle: title,
            lines: lines, source: source, store: store)
        do {
            try await session.prepare()
            self.session = session
            HotkeyCenter.shared.reload()
        } catch {
            startError = error.localizedDescription
        }
    }

    /// `STUDIORECORDER_AUTOSTART=1` starts a session at launch, and
    /// `=record` also starts the first take, `=flow` also stops it early:
    /// for checks by agents.
    func autostartIfAsked() async {
        guard let mode = ProcessInfo.processInfo.environment["STUDIORECORDER_AUTOSTART"], session == nil else { return }
        while case .loading = bundle { try? await Task.sleep(for: .milliseconds(100)) }
        await start()
        if mode == "record" || mode == "flow" {
            try? await Task.sleep(for: .seconds(1))
            session?.next()
        }
        if mode == "flow" {
            // An early stop: the take runs on to the end of the voice.
            try? await Task.sleep(for: .seconds(2))
            session?.next()
        }
    }

    func endSession() async {
        await session?.end()
        session = nil
        await loadSources()
    }
}
