import AppKit
import Foundation
import Observation
@preconcurrency import ScreenCaptureKit
import ScenesRecorderCore

/// One recording session: a script, a source, one take per line. Between
/// lines the session waits on the next line until the shortcut starts it.
@MainActor
@Observable
final class Session {
    enum Phase: Equatable {
        /// Waiting on the current line: read it, then start.
        case ready
        case starting
        case recording(since: Date)
        /// Stopped early: the take runs to the end of the voice, then stops.
        case closing(since: Date, stopAt: Date)
        case saving
        case done
    }

    let project: ScenesProject
    let scriptID: String?
    let scriptTitle: String
    let lines: [LinePlan]
    private(set) var source: CaptureSource
    private(set) var index: Int
    private(set) var phase: Phase = .ready
    private(set) var error: String?
    /// Why the recorded area does not show the source window now.
    private(set) var sourceProblem: String?
    private var watchTask: Task<Void, Never>?

    private let engine: CaptureEngine
    private let microphone: Microphone
    private let store: TakeStore
    private var take: Take?
    /// The start of the running take; it stays set while the take stops.
    private var takeSince: Date?
    private var closeTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var ending = false
    /// Why the running take does not show only its window: it stays on this Mac.
    private var takeProblem: String?

    /// The state of each line from the shots of Scenes when the session started.
    private var shotStates: [LineState]
    private var shotsReadAt: Date?
    var skipCovered = Settings.skipCovered {
        didSet {
            Settings.skipCovered = skipCovered
            if skipCovered, phase == .ready, let line, state(of: line).isCovered, let open = nextOpen(from: index) {
                move(to: open)
            }
        }
    }

    init(
        project: ScenesProject, scriptID: String?, scriptTitle: String, lines: [LinePlan],
        shotStates: [LineState], shotsReadAt: Date?, source: CaptureSource, store: TakeStore,
        microphone: Microphone
    ) {
        self.project = project
        self.scriptID = scriptID
        self.scriptTitle = scriptTitle
        self.lines = lines
        self.shotStates = shotStates
        self.shotsReadAt = shotsReadAt
        self.source = source
        self.store = store
        self.microphone = microphone
        engine = CaptureEngine(microphone: microphone)
        let stored = min(max(scriptID.map(Settings.line(for:)) ?? 0, 0), max(lines.count - 1, 0))
        index = stored
        if skipCovered, let line, state(of: line).isCovered {
            index = nextOpen(from: stored) ?? nextOpen(from: 0) ?? stored
        }
        engine.onStreamStop = { [weak self] reason in
            self?.takeBroke(reason, restart: true)
        }
        engine.onTakeFailure = { [weak self] reason in
            self?.takeBroke(reason, restart: false)
        }
    }

    var line: LinePlan? { lines.indices.contains(index) ? lines[index] : nil }
    var outputSize: CGSize { engine.outputSize }

    var isBusy: Bool {
        switch phase {
        case .recording, .closing, .starting, .saving: true
        case .ready, .done: false
        }
    }

    /// The start of the current take, while it records.
    var takeStart: Date? {
        switch phase {
        case .recording(let since), .closing(let since, _): since
        default: nil
        }
    }

    func prepare() async throws {
        try await engine.prepare(source: source)
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkSource()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Look again at the source window: a take records its area on screen.
    private func checkSource() {
        if takeStart != nil, let window = source.window {
            checkTake(of: window)
            return
        }
        let problem = source.window.flatMap { WindowSizer.problem(with: $0) }
        if problem == nil, let old = sourceProblem, error == old { error = nil }
        sourceProblem = problem
    }

    /// A take that shows other apps never goes to Scenes on its own. When its
    /// window is gone, it stops at once.
    private func checkTake(of window: SCWindow) {
        sourceProblem = WindowSizer.problem(with: window, duringTake: true)
        guard let problem = sourceProblem else { return }
        takeProblem = takeProblem ?? problem
        if !WindowSizer.isOnScreen(window) {
            closeTask?.cancel()
            phase = .saving
            run { await self.stopTake() }
        }
    }

    /// Record another window or display, or apply a new video height.
    /// Only between takes.
    func changeSource(_ new: CaptureSource) {
        guard !isBusy, !ending else { return }
        phase = .starting
        run {
            do {
                if new.id == self.source.id {
                    try await self.engine.reframe(source: new)
                } else {
                    try await self.engine.prepare(source: new)
                    self.source = new
                }
                self.error = nil
            } catch {
                self.error = error.localizedDescription
                try? await self.engine.prepare(source: self.source)
            }
            WindowSizer.raise(self.source.window)
            self.phase = .ready
        }
    }

    /// Read the microphone that is chosen now, or none. A take that runs
    /// keeps its tracks; the next one gets the change.
    func applyMicrophone() {
        guard phase == .ready, !ending else { return }
        phase = .starting
        run {
            do {
                try await self.engine.reframe(source: self.source)
                self.error = nil
            } catch {
                self.error = error.localizedDescription
            }
            self.phase = .ready
        }
    }

    /// End the session. A take that runs is kept, never dropped.
    func end() async {
        watchTask?.cancel()
        ending = true
        closeTask?.cancel()
        await operation?.value
        if take != nil { await stopTake(hold: "Stopped before its end.") }
        await engine.teardown()
    }

    // MARK: Line states

    func update(shotStates: [LineState], readAt: Date?) {
        guard shotStates.count == lines.count else { return }
        self.shotStates = shotStates
        shotsReadAt = readAt
    }

    /// Approved or in review in Scenes, or with a take of this Mac that is
    /// on its way to Scenes.
    func state(of line: LinePlan) -> LineState {
        let base = shotStates.indices.contains(line.index) ? shotStates[line.index] : .open
        return store.state(of: line, project: project.id, base: base, readAt: shotsReadAt)
    }

    /// The first line from START on that still needs a take.
    func nextOpen(from start: Int) -> Int? {
        guard start < lines.count else { return nil }
        return lines[max(start, 0)...].first { !state(of: $0).isCovered }?.index
    }

    /// The lines that come after the current one.
    var upcoming: [LinePlan] {
        let after = lines.dropFirst(index + 1)
        return Array((skipCovered ? after.filter { !state(of: $0).isCovered } : Array(after)).prefix(8))
    }

    // MARK: Actions

    /// The main shortcut: start the take, or end it and wait on the next line.
    func next() {
        guard !ending else { return }
        switch phase {
        case .ready:
            phase = .starting
            run { await self.startTake() }
        case .recording(let since):
            guard let line else { return }
            let stopAt = since.addingTimeInterval(line.minimumS)
            if Date() >= stopAt.addingTimeInterval(-0.05) {
                phase = .saving
                run { await self.stopTake() }
            } else {
                phase = .closing(since: since, stopAt: stopAt)
                closeTask = Task {
                    try? await Task.sleep(for: .seconds(stopAt.timeIntervalSinceNow))
                    guard !Task.isCancelled, case .closing = phase else { return }
                    phase = .saving
                    run { await self.stopTake() }
                }
            }
        case .closing, .starting, .saving, .done:
            break
        }
    }

    /// The second shortcut: drop the running take, or go back one line.
    func redo() {
        guard !ending else { return }
        switch phase {
        case .recording, .closing:
            closeTask?.cancel()
            phase = .saving
            run { await self.discardTake() }
        case .ready:
            move(to: index - 1)
        case .done:
            move(to: lines.count - 1)
        case .starting, .saving:
            break
        }
    }

    /// Wait on another line. Only between takes.
    func move(to target: Int) {
        guard !isBusy, !ending, !lines.isEmpty else { return }
        index = min(max(target, 0), lines.count - 1)
        phase = .ready
        error = nil
        remember()
    }

    func restart() { move(to: 0) }

    /// Run one capture operation at a time; `end()` waits for it.
    private func run(_ work: @escaping @MainActor () async -> Void) {
        let previous = operation
        operation = Task {
            await previous?.value
            await work()
        }
    }

    // MARK: Takes

    private func startTake() async {
        guard let line, !ending else {
            phase = .ready
            return
        }
        error = nil
        if let window = source.window {
            WindowSizer.raise(window)
            try? await Task.sleep(for: .milliseconds(250))
            sourceProblem = WindowSizer.problem(with: window)
            if let problem = sourceProblem {
                phase = .ready
                error = problem
                return
            }
        }
        if microphone.isOn, microphone.active == nil {
            phase = .ready
            error = "No microphone is connected."
            return
        }
        takeProblem = nil
        let number = store.nextTakeNumber(project: project.id, line: line.code)
        let stamp = Session.stampFormatter.string(from: Date())
        let fileName = "\(project.slug)/\(line.code)-t\(String(format: "%02d", number))-\(stamp).mp4"
        let url = Folders.recordings.appendingPathComponent(fileName)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let take = Take(
            projectID: project.id, projectSlug: project.slug, scriptRevisionID: scriptID,
            line: line, takeNumber: number, fileName: fileName)
        do {
            try store.add(take, recipe: recipe(for: line, take: take, durationS: 0))
        } catch {
            phase = .ready
            self.error = error.localizedDescription
            return
        }
        self.take = take
        do {
            try await engine.reframe(source: source)
            guard self.take?.id == take.id else { return }
            try await engine.startTake(to: url)
            guard self.take?.id == take.id else { return }
            let since = Date()
            takeSince = since
            phase = .recording(since: since)
            do {
                try store.started(take.id, recipe: recipe(for: line, take: take, durationS: 0))
            } catch {
                takeProblem = error.localizedDescription
            }
        } catch {
            guard self.take?.id == take.id else { return }
            if FileManager.default.fileExists(atPath: url.path) {
                takeBroke(error.localizedDescription, restart: false)
                return
            }
            store.discard(take.id)
            self.take = nil
            phase = .ready
            self.error = error.localizedDescription
        }
    }

    /// Finish the running take and queue it; with HOLD, keep it on disk
    /// with that reason instead of an upload.
    private func stopTake(hold: String? = nil) async {
        guard let take, let line else { return }
        closeTask?.cancel()
        if let window = source.window {
            takeProblem = takeProblem ?? WindowSizer.problem(with: window, duringTake: true)
        }
        let expectsVoice = engine.takeMicrophone != nil
        let since = takeSince ?? take.createdAt
        var failure: String?
        do {
            try await engine.stopTake()
        } catch {
            failure = error.localizedDescription
        }
        // A capture failure can finish this take while the writer closes.
        guard self.take?.id == take.id else { return }
        let duration = Date().timeIntervalSince(since)
        let lostVoice = expectsVoice && engine.takeMicrophone == nil
        let interruption = hold ?? (ending ? "Stopped before its end." : nil)
        let problem = store.finish(
            take.id, durationS: duration, hasVoice: engine.takeMicrophone != nil,
            recipe: recipe(for: line, take: take, durationS: duration),
            hold: takeProblem ?? failure ?? engine.streamFailure ?? interruption
        )
        self.take = nil
        takeSince = nil
        if let problem {
            phase = .ready
            error = "\(line.code) did not upload. \(problem)"
        } else {
            advance()
            if lostVoice { error = "\(line.code) has no sound from the microphone." }
        }
    }

    private func discardTake() async {
        guard let take else { return }
        try? await engine.stopTake()
        store.discard(take.id)
        self.take = nil
        takeSince = nil
        phase = .ready
    }

    private func advance() {
        let target = skipCovered ? nextOpen(from: index + 1) : (index + 1 < lines.count ? index + 1 : nil)
        guard let target else {
            phase = .done
            if let scriptID { Settings.setLine(0, for: scriptID) }
            return
        }
        index = target
        phase = .ready
        remember()
    }

    private func remember() {
        if let scriptID { Settings.setLine(index, for: scriptID) }
    }

    /// The take broke (window closed, capture error): keep its file on disk
    /// for the person, and prepare the capture again.
    private func takeBroke(_ reason: String, restart: Bool) {
        if let take, let line {
            let duration = Date().timeIntervalSince(takeSince ?? take.createdAt)
            store.finish(
                take.id, durationS: duration, hasVoice: engine.takeMicrophone != nil,
                recipe: recipe(for: line, take: take, durationS: duration), hold: takeProblem ?? reason
            )
        }
        take = nil
        takeSince = nil
        closeTask?.cancel()
        if !ending { phase = .ready }
        error = reason
        guard restart, !ending else { return }
        run {
            try? await Task.sleep(for: .milliseconds(300))
            try? await self.engine.prepare(source: await CaptureSources.refresh(self.source))
        }
    }

    private func recipe(for line: LinePlan, take: Take, durationS: Double) -> [String: Any] {
        var sourceInfo: [String: Any] = [:]
        switch source.kind {
        case .window(let window):
            sourceInfo = ["kind": "window", "app": source.bundleID ?? "", "title": window.title ?? ""]
        case .display:
            sourceInfo = ["kind": "display"]
        }
        var plan: [String: Any] = [
            "line_id": line.code,
            "line_index": line.index,
            "line_title": line.title,
            "take_number": take.takeNumber,
            "planned_s": rounded(line.plannedS),
            "minimum_s": rounded(line.minimumS),
            "recorded_s": rounded(durationS),
            "timeline_start_s": rounded(line.timelineStartS),
            "timed_by_voice": line.timedByVoice,
            "sentences": line.sentences.map {
                ["text": $0.text, "start_s": rounded($0.startS), "duration_s": rounded($0.durationS)]
            },
        ]
        if let scriptID { plan["script_revision_id"] = scriptID }
        // The audio tracks in file order: `track` is N in ffmpeg `0:a:N`.
        var audio: [[String: Any]] = [["track": 0, "source": "system"]]
        if let voice = engine.takeMicrophone {
            audio.append(["track": 1, "source": "microphone", "device": voice.name])
        }
        return [
            "line": ["timeline_start_s": line.timelineStartS],
            "recipe": [
                "schema": "studiorecorder.recipe/v1",
                "kind": "capture",
                "provider": "studiorecorder",
                "tool": ["name": "ScenesRecorder", "version": Bundle.main.appVersion],
                "plan": plan,
                "settings": [
                    "source": sourceInfo,
                    "width": Int(engine.outputSize.width),
                    "height": Int(engine.outputSize.height),
                    "fps": Settings.frameRate,
                    "codec": Settings.codec.rawValue,
                    "audio": audio,
                    "area": engine.region.map { region -> [String: Any] in
                        var area: [String: Any] = ["display": Int(region.displayID)]
                        if let rect = region.rect {
                            area["rect"] = [rect.minX, rect.minY, rect.width, rect.height]
                        }
                        return area
                    } ?? NSNull(),
                ],
            ] as [String: Any],
        ]
    }

    private func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
