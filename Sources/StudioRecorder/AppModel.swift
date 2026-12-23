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
    let microphone = Microphone()

    var projects: Load<[StudioProject]> = .idle
    var bundle: Load<ProjectBundle> = .idle
    var projectID: String? = Settings.lastProjectID
    var scriptID: String? = Settings.lastScriptID
    /// A script opened from a file instead of Studio.
    var localScript: (name: String, text: String)?

    var sources: [CaptureSource] = []
    var source: CaptureSource?
    var thumbnails: [String: NSImage] = [:]
    /// The frame of the source now, in points: it follows a resize.
    var sourceFrame: CGRect?
    var frameError: String?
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
    var syncing = false
    var syncError: String?

    init() {
        HotkeyCenter.shared.handler = { [weak self] action in
            guard let self else { return }
            switch action {
            case .next: session?.next()
            case .redo: session?.redo()
            case .microphone: toggleMicrophone()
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

    /// Read the shots and their takes from Studio again (approvals, reviews),
    /// and give the new line states to the session.
    func syncStudio() async {
        guard let id = projectID, !syncing else { return }
        syncing = true
        syncError = nil
        defer { syncing = false }
        do {
            let loaded = try await Bridge.current().project(id)
            guard projectID == id else { return }
            bundle = .loaded(loaded)
            if let session, session.project.id == id {
                session.update(shotStates: lineStates(for: session.lines), readAt: loaded.readAt)
            }
        } catch {
            syncError = error.localizedDescription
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
        microphone.refresh()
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
        trackSourceFrame()
        for item in list where thumbnails[item.id] == nil {
            Task {
                if let image = await CaptureSources.thumbnail(of: item) { thumbnails[item.id] = image }
            }
        }
    }

    func choose(_ source: CaptureSource) {
        self.source = source
        Settings.lastSource = source.memory
        frameError = nil
        trackSourceFrame()
        Task {
            if let image = await CaptureSources.thumbnail(of: source) { thumbnails[source.id] = image }
        }
    }

    /// Read the frame of the source again; a new size gets a new thumbnail.
    func trackSourceFrame() {
        guard let source else {
            sourceFrame = nil
            return
        }
        let frame: CGRect
        switch source.kind {
        case .window(let window):
            guard let live = WindowSizer.liveFrame(of: window.windowID) else { return }
            frame = live
        case .display(let display):
            frame = display.frame
        }
        let resized = sourceFrame?.size != frame.size
        sourceFrame = frame
        if resized, sourceFrame != nil {
            Task {
                if let image = await CaptureSources.thumbnail(of: await CaptureSources.refresh(source)) {
                    thumbnails[source.id] = image
                }
            }
        }
    }

    /// Resize the source window now.
    func resizeSource(to size: WindowSize) {
        guard let window = source?.window else { return }
        frameError = nil
        do {
            try WindowSizer.resize(window, to: size.size)
        } catch {
            frameError = error.localizedDescription
        }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            trackSourceFrame()
            if frameError == nil, let frame = sourceFrame, frame.size != size.size {
                frameError = "The app keeps the window at \(Int(frame.width)) × \(Int(frame.height))."
            }
        }
    }

    /// The states of the lines: the shots of Studio and the takes of this Mac.
    var lineStates: [LineState] {
        lineStates(for: lines)
    }

    private func lineStates(for lines: [LinePlan]) -> [LineState] {
        StudioRecorderCore.lineStates(lines: lines, shots: bundle.value?.shots ?? [])
    }

    // MARK: Microphone

    /// Not during a take: its file has the tracks that it started with.
    func toggleMicrophone() {
        guard session?.isBusy != true else { return }
        Task {
            await microphone.toggle()
            session?.applyMicrophone()
        }
    }

    func chooseMicrophone(_ id: String?) {
        guard session?.isBusy != true else { return }
        microphone.choose(id)
        session?.applyMicrophone()
    }

    // MARK: Session

    var canStart: Bool {
        project != nil && source != nil && !lines.isEmpty && screenRecordingAllowed && !starting
    }

    func start() async {
        guard let source, let project else { return }
        starting = true
        startError = nil
        defer { starting = false }
        WindowSizer.raise(source.window)
        let title = localScript?.name ?? script?.label ?? "Script"
        let session = Session(
            project: project, scriptID: localScript == nil ? scriptID : nil, scriptTitle: title,
            lines: lines, shotStates: lineStates, shotsReadAt: bundle.value?.readAt, source: source, store: store,
            microphone: microphone)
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
