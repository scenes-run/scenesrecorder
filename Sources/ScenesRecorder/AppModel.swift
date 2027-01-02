import AppKit
import Foundation
import Observation
import ScenesRecorderCore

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
    let updater = Updater()

    private var connection: ScenesSession?
    var account: ScenesAccount?
    var connecting = false
    /// The sign-in that waits for the browser.
    private(set) var browserLogin: Task<ScenesCredentials, Error>?
    var loginError: String?
    var restoreFailed = false

    var projects: Load<[ScenesProject]> = .idle
    var bundle: Load<ProjectBundle> = .idle
    var projectID: String? = Settings.lastProjectID
    var scriptID: String? = Settings.lastScriptID
    /// A script opened from a file instead of Scenes.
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

    var screenRecordingAllowed = Permission.screenRecording.isAllowed
    /// A permission that an action of the person needs.
    private var neededPermission: Permission?
    /// The permission that the person just gave: its steps show until Continue.
    private var givenPermission: Permission?
    /// The size to set when the person gives access to the window.
    private var neededSize: WindowSize?
    var session: Session?
    var startError: String?
    var starting = false
    var showSettings = false
    var showTakes = false
    var showSource = false
    var syncing = false
    var syncError: String?

    /// The last results of `lines` and `lineStates`, which the views read on each
    /// redraw, with the values that they come from.
    @ObservationIgnored private var lastLines: (text: String, clips: [VoiceClip], lines: [LinePlan])?
    @ObservationIgnored private var lastStates: (lines: [LinePlan], shots: [ShotInfo], states: [LineState])?

    init() {
        store.authorizationEnded = { [weak self] in self?.authorizationEnded() }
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

    // MARK: Scenes

    func connect(interactive: Bool = false) async {
        guard !connecting, account == nil, session == nil else { return }
        connecting = true
        loginError = nil
        restoreFailed = false
        defer { connecting = false }
        do {
            let credentials: ScenesCredentials
            if interactive {
                guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0 is RecorderPanel }) else {
                    throw ScenesError("Open the recorder window to sign in.")
                }
                let login = Task { try await BrowserLogin(window: window).signIn() }
                browserLogin = login
                defer { browserLogin = nil }
                credentials = try await login.value
                NSApp.activate()
                try RecorderKeychain.save(credentials)
            } else {
                guard let saved = try RecorderKeychain.read() else { return }
                credentials = saved
            }
            let auth = ScenesSession(credentials, save: RecorderKeychain.save)
            connection = auth
            let client = ScenesClient(session: auth)
            let identity = try await client.account()
            account = identity
            if identity.canUpload { store.connect(client, owner: identity.owner) }
        } catch is CancellationError {
            return
        } catch {
            if (error as? ScenesError)?.status == 401 {
                authorizationEnded()
            } else {
                restoreFailed = connection != nil || !interactive
                loginError = error.localizedDescription
            }
        }
    }

    func cancelSignIn() { browserLogin?.cancel() }

    /// Replace a connection that cannot upload.
    func signInAgain() async {
        await signOut()
        await connect(interactive: true)
    }

    func signOut() async {
        guard session == nil, !starting, !connecting else { return }
        connecting = true
        let auth = connection
        resetAccount()
        loginError = nil
        defer { connecting = false }
        do {
            if let auth { try await auth.disconnect() }
            else { try RecorderKeychain.save(nil) }
        } catch {
            loginError = "Could not finish sign-out. Check the connection in Scenes.run Settings → Agents."
        }
    }

    private func resetAccount() {
        connection = nil
        account = nil
        store.disconnect()
        restoreFailed = false
        projects = .idle
        bundle = .idle
        projectID = nil
        scriptID = nil
        localScript = nil
        syncError = nil
        startError = nil
        showTakes = false
        showSettings = false
    }

    private func authorizationEnded() {
        loginError = ScenesError.signedOut.message
        if session == nil && !starting {
            resetAccount()
        } else {
            syncError = "Uploads paused. Return to setup to sign in again."
        }
    }

    /// The demo project in place of an account, for `Screenshots`.
    func showDemo(projects items: [ScenesProject] = [Demo.bundle.project]) {
        account = Demo.account
        projects = .loaded(items)
        bundle = .loaded(Demo.bundle)
        projectID = Demo.bundle.project.id
        scriptID = Demo.bundle.scripts.first?.id
        store.showDemo()
    }

    func loadProjects() async {
        guard let connection, account?.canUpload == true else { return }
        if case .loading = projects { return }
        projects = .loading
        do {
            let items = try await ScenesClient(session: connection).projects()
            guard self.connection === connection else { return }
            projects = .loaded(items)
            if projectID == nil || !items.contains(where: { $0.id == projectID }) {
                projectID = items.first { $0.kind == "custom" && $0.status == "in_progress" }?.id ?? items.first?.id
            }
            if let projectID { await selectProject(projectID) }
        } catch {
            guard self.connection === connection else { return }
            if (error as? ScenesError)?.status == 401 { authorizationEnded() }
            else { projects = .failed(error.localizedDescription) }
        }
    }

    func selectProject(_ id: String) async {
        guard let connection else { return }
        projectID = id
        Settings.lastProjectID = id
        bundle = .loading
        do {
            let loaded = try await ScenesClient(session: connection).project(id)
            guard self.connection === connection, projectID == id else { return }
            show(loaded)
        } catch {
            guard self.connection === connection, projectID == id else { return }
            if (error as? ScenesError)?.status == 401 { authorizationEnded() }
            else { bundle = .failed(error.localizedDescription) }
        }
    }

    private func show(_ loaded: ProjectBundle) {
        bundle = .loaded(loaded)
        if !loaded.scripts.contains(where: { $0.id == scriptID }) {
            scriptID = (loaded.scripts.first { $0.status == "approved" } ?? loaded.scripts.first)?.id
        }
        Settings.lastScriptID = scriptID
    }

    /// Read the projects and the scripts again when the person comes back to the
    /// setup: they can have new, rejected, or discarded ones in Scenes.
    func refreshSetup() async {
        guard let connection, let id = projectID, session == nil, !starting,
              case .loaded = projects, let read = bundle.value?.readAt, read.timeIntervalSinceNow < -20
        else { return }
        let client = ScenesClient(session: connection)
        async let items = client.projects()
        async let loaded = client.project(id)
        guard let (items, loaded) = try? await (items, loaded),
              self.connection === connection, session == nil, !starting else { return }
        projects = .loaded(items)
        if projectID == id, case .loaded = bundle { show(loaded) }
    }

    /// Read the shots and their takes from Scenes again (approvals, reviews),
    /// and give the new line states to the session.
    func syncScenes() async {
        guard let connection, let id = projectID, !syncing else { return }
        syncing = true
        syncError = nil
        defer { syncing = false }
        do {
            let loaded = try await ScenesClient(session: connection).project(id)
            guard self.connection === connection, projectID == id else { return }
            bundle = .loaded(loaded)
            if let session, session.project.id == id {
                session.update(shotStates: lineStates(for: session.lines), readAt: loaded.readAt)
            }
        } catch {
            guard self.connection === connection else { return }
            syncError = error.localizedDescription
            if (error as? ScenesError)?.status == 401 { authorizationEnded() }
        }
    }

    func selectScript(_ id: String) {
        scriptID = id
        localScript = nil
        Settings.lastScriptID = id
    }

    var project: ScenesProject? {
        guard let projectID else { return nil }
        return projects.value?.first { $0.id == projectID } ?? bundle.value?.project
    }

    var script: ScenesScript? {
        bundle.value?.scripts.first { $0.id == scriptID }
    }

    /// The lines of the chosen script, timed by the voice-over clips.
    var lines: [LinePlan] {
        let text = localScript?.text ?? script?.text ?? ""
        let clips = bundle.value?.clips ?? []
        if let lastLines, lastLines.text == text, lastLines.clips == clips { return lastLines.lines }
        let lines = buildLinePlans(script: parseRecordingScript(text), clips: clips)
        lastLines = (text, clips, lines)
        return lines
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

    /// The permission to give before the setup.
    var pendingPermission: Permission? {
        if let givenPermission { return givenPermission }
        if !screenRecordingAllowed { return .screenRecording }
        return neededPermission
    }

    /// Show the steps for PERMISSION. A session keeps its view, so there the
    /// request goes to macOS directly.
    func need(_ permission: Permission) {
        showSettings = false
        if session == nil { neededPermission = permission } else { permission.request() }
    }

    func finishPermission() {
        givenPermission = nil
        if let size = neededSize { resizeSource(to: size) }
    }

    func skipPendingPermission() {
        neededPermission = nil
        neededSize = nil
    }

    func refreshPermissions() {
        let shown = account?.canUpload == true && session == nil ? pendingPermission : nil
        screenRecordingAllowed = Permission.screenRecording.isAllowed
        microphone.refresh()
        if let permission = neededPermission, permission.isAllowed {
            neededPermission = nil
            if permission == .microphone, !microphone.isOn { toggleMicrophone() }
        }
        if let shown, shown.isAllowed { givenPermission = shown }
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
        neededSize = nil
        if let app = window.owningApplication, !app.bundleIdentifier.isEmpty {
            let target = TargetApp(name: app.applicationName, bundleID: app.bundleIdentifier)
            guard Permission.resize(target).isAllowed else {
                neededSize = size
                return need(.resize(target))
            }
        }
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

    /// The states of the lines: the shots of Scenes and the takes of this Mac.
    var lineStates: [LineState] {
        lineStates(for: lines)
    }

    private func lineStates(for lines: [LinePlan]) -> [LineState] {
        let shots = bundle.value?.shots ?? []
        if let lastStates, lastStates.lines == lines, lastStates.shots == shots { return lastStates.states }
        let states = ScenesRecorderCore.lineStates(lines: lines, shots: shots)
        lastStates = (lines, shots, states)
        return states
    }

    // MARK: Microphone

    /// Not during a take: its file has the tracks that it started with.
    func toggleMicrophone() {
        guard session?.isBusy != true else { return }
        Task {
            guard await microphone.toggle() else { return need(.microphone) }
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
        account?.canUpload == true && loginError == nil && project != nil && source != nil
            && !lines.isEmpty && screenRecordingAllowed && !starting && !updater.isUpdating
    }

    func start() async {
        guard canStart, let source, let project else { return }
        starting = true
        startError = nil
        defer {
            starting = false
            if session == nil && loginError != nil { resetAccount() }
        }
        WindowSizer.raise(source.window)
        let title = localScript?.name ?? script?.label ?? "Script"
        let session = Session(
            project: project, scriptID: localScript == nil ? scriptID : nil, scriptTitle: title,
            lines: lines, shotStates: lineStates, shotsReadAt: bundle.value?.readAt, source: source, store: store,
            microphone: microphone)
        do {
            try await session.prepare()
            self.session = session
        } catch {
            startError = error.localizedDescription
        }
    }

    /// `SCENESRECORDER_AUTOSTART=1` starts a session at launch, and
    /// `=record` also starts the first take, `=flow` also stops it early.
    /// `=update` installs a new release instead: for checks by agents.
    func autostartIfAsked() async {
        guard let mode = ProcessInfo.processInfo.environment["SCENESRECORDER_AUTOSTART"], mode != "update",
              session == nil else { return }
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
        if loginError != nil { resetAccount() }
        await loadSources()
    }
}
