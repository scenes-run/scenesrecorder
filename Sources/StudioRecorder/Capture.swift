import AppKit
import AVFoundation
@preconcurrency import ScreenCaptureKit

/// What a session records: one window, or one display without this app.
struct CaptureSource: Identifiable, Hashable {
    enum Kind: Hashable {
        case window(SCWindow)
        case display(SCDisplay)
    }

    let kind: Kind
    let title: String
    let subtitle: String
    let icon: NSImage?
    let bundleID: String?

    var id: String {
        switch kind {
        case .window(let window): "w\(window.windowID)"
        case .display(let display): "d\(display.displayID)"
        }
    }

    var window: SCWindow? {
        if case .window(let window) = kind { return window }
        return nil
    }

    /// The size of the source in points.
    var pointSize: CGSize {
        switch kind {
        case .window(let window): window.frame.size
        case .display(let display): display.frame.size
        }
    }

    var memory: SourceMemory {
        switch kind {
        case .window(let window):
            SourceMemory(bundleID: bundleID, title: window.title, displayID: nil)
        case .display(let display):
            SourceMemory(bundleID: nil, title: nil, displayID: display.displayID)
        }
    }

    static func == (lhs: CaptureSource, rhs: CaptureSource) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum CaptureSources {
    /// The windows that a person would record, then the displays.
    static func list() async throws -> [CaptureSource] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownBundle = Bundle.main.bundleIdentifier
        let windows = content.windows
            .filter { window in
                window.windowLayer == 0 && window.isOnScreen
                    && window.frame.width >= 200 && window.frame.height >= 150
                    && window.owningApplication?.bundleIdentifier != ownBundle
                    && window.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
            }
            .map { window -> CaptureSource in
                let app = window.owningApplication
                let running = app.flatMap { NSRunningApplication(processIdentifier: $0.processID) }
                let appName = app?.applicationName ?? "Window"
                let title = (window.title ?? "").isEmpty ? appName : window.title!
                return CaptureSource(
                    kind: .window(window), title: title,
                    subtitle: title == appName ? "" : appName,
                    icon: running?.icon, bundleID: app?.bundleIdentifier)
            }
        let displays = content.displays.enumerated().map { index, display in
            CaptureSource(
                kind: .display(display),
                title: content.displays.count > 1 ? "Display \(index + 1)" : "Entire screen",
                subtitle: "\(Int(display.frame.width)) × \(Int(display.frame.height))",
                icon: nil, bundleID: nil)
        }
        return windows + displays
    }

    /// The source in LIST that MEMORY names, if it is still there.
    static func find(_ memory: SourceMemory?, in list: [CaptureSource]) -> CaptureSource? {
        guard let memory else { return nil }
        if let displayID = memory.displayID {
            return list.first { if case .display(let d) = $0.kind { d.displayID == displayID } else { false } }
        }
        let sameApp = list.filter { $0.bundleID != nil && $0.bundleID == memory.bundleID }
        return sameApp.first { $0.window?.title == memory.title } ?? sameApp.first
    }

    static func thumbnail(of source: CaptureSource, width: CGFloat = 480) async -> NSImage? {
        let filter = try? await contentFilter(for: source)
        guard let filter else { return nil }
        let size = source.pointSize
        let config = SCStreamConfiguration()
        config.width = Int(width)
        config.height = max(1, Int(width * size.height / max(size.width, 1)))
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: config.width, height: config.height))
    }

    /// The filter for thumbnails: the window alone.
    static func contentFilter(for source: CaptureSource) async throws -> SCContentFilter {
        if case .window(let window) = source.kind { return SCContentFilter(desktopIndependentWindow: window) }
        return try await region(for: source).filter
    }

    /// What a take records: the display without this app, cut to the window
    /// for a window source. A display filter gives the audio of all apps
    /// (a window filter gives only the audio of its app), and it shows the
    /// menus and pop-ups of the recorded app.
    static func region(for source: CaptureSource) async throws -> CaptureRegion {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        switch source.kind {
        case .display(let display):
            let current = content.displays.first { $0.displayID == display.displayID } ?? display
            let filter = SCContentFilter(display: current, excludingApplications: own, exceptingWindows: [])
            return CaptureRegion(filter: filter, displayID: current.displayID, rect: nil, pointSize: current.frame.size)
        case .window(let window):
            let frame = WindowSizer.liveFrame(of: window.windowID) ?? window.frame
            guard let display = content.displays.max(by: {
                $0.frame.intersection(frame).area < $1.frame.intersection(frame).area
            }) else { throw CaptureError.stopped("No display shows the window.") }
            let local = frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                .intersection(CGRect(origin: .zero, size: display.frame.size)).integral
            guard !local.isEmpty else { throw CaptureError.stopped("The window is off screen.") }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            return CaptureRegion(filter: filter, displayID: display.displayID, rect: local, pointSize: local.size)
        }
    }

    /// A fresh copy of SOURCE (its frame changes after a resize).
    static func refresh(_ source: CaptureSource) async -> CaptureSource {
        guard let list = try? await list() else { return source }
        return list.first { $0.id == source.id } ?? source
    }
}

/// The part of a display that a take records.
struct CaptureRegion {
    let filter: SCContentFilter
    let displayID: CGDirectDisplayID
    /// The window area in display points; nil for the whole display.
    let rect: CGRect?
    let pointSize: CGSize
}

extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/// The pixel size of a take: the source at its native pixels, scaled down
/// to HEIGHT when it is larger. Both sides are even (encoder rule).
func outputSize(points: CGSize, scale: CGFloat, height: VideoHeight) -> CGSize {
    let native = CGSize(width: points.width * scale, height: points.height * scale)
    var target = native
    if height != .native, native.height > CGFloat(height.rawValue) {
        let factor = CGFloat(height.rawValue) / native.height
        target = CGSize(width: native.width * factor, height: CGFloat(height.rawValue))
    }
    let even = { (value: CGFloat) in CGFloat(max(2, Int(value.rounded()) & ~1)) }
    return CGSize(width: even(target.width), height: even(target.height))
}

enum CaptureError: LocalizedError {
    case notReady
    case stopped(String)

    var errorDescription: String? {
        switch self {
        case .notReady: "The capture is not ready."
        case .stopped(let reason): reason
        }
    }
}

/// One stream for the whole session; each take adds a recording output to
/// it, so a take starts at once.
@MainActor
final class CaptureEngine: NSObject {
    private var stream: SCStream?
    private var recording: SCRecordingOutput?
    private var startWaiter: CheckedContinuation<Void, Error>?
    private var finishWaiter: CheckedContinuation<Void, Error>?
    private var stopping: Task<Void, Error>?
    private(set) var region: CaptureRegion?
    private let delegateProxy = DelegateProxy()
    private(set) var outputSize: CGSize = .zero
    /// The stream stopped by itself, for example when the window closed.
    var onStreamStop: ((String) -> Void)?
    /// The running take failed; its file can be incomplete.
    var onTakeFailure: ((String) -> Void)?

    override init() {
        super.init()
        delegateProxy.owner = self
    }

    var isPrepared: Bool { stream != nil }

    func prepare(source: CaptureSource) async throws {
        await teardown()
        let region = try await CaptureSources.region(for: source)
        let stream = SCStream(filter: region.filter, configuration: makeConfiguration(region), delegate: delegateProxy)
        // A stream needs sample outputs to run; their samples are dropped.
        try stream.addStreamOutput(delegateProxy, type: .screen, sampleHandlerQueue: DelegateProxy.queue)
        try stream.addStreamOutput(delegateProxy, type: .audio, sampleHandlerQueue: DelegateProxy.queue)
        try await stream.startCapture()
        self.stream = stream
        self.region = region
    }

    /// Follow the window before a take: a new area or a new display.
    func reframe(source: CaptureSource) async throws {
        guard let stream, let region, !isRecording else { return }
        let fresh = try await CaptureSources.region(for: source)
        if fresh.displayID != region.displayID {
            try await prepare(source: source)
        } else if fresh.rect != region.rect || size(of: fresh) != outputSize {
            try await stream.updateConfiguration(makeConfiguration(fresh))
            self.region = fresh
        }
    }

    private func size(of region: CaptureRegion) -> CGSize {
        StudioRecorder.outputSize(
            points: region.pointSize, scale: CGFloat(region.filter.pointPixelScale), height: Settings.videoHeight)
    }

    private func makeConfiguration(_ region: CaptureRegion) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let size = size(of: region)
        if let rect = region.rect { config.sourceRect = rect }
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.captureResolution = .best
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Settings.frameRate))
        config.showsCursor = true
        config.queueDepth = 6
        // System audio goes into the take; this app plays nothing.
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        outputSize = size
        return config
    }

    /// Start a take into URL; returns when the first frame is written.
    func startTake(to url: URL) async throws {
        guard let stream else { throw CaptureError.notReady }
        guard recording == nil else { throw CaptureError.stopped("A take is already running.") }
        let config = SCRecordingOutputConfiguration()
        config.outputURL = url
        config.outputFileType = .mp4
        config.videoCodecType = Settings.codec == .hevc ? .hevc : .h264
        let output = SCRecordingOutput(configuration: config, delegate: delegateProxy)
        recording = output
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.resumeStart(output, with: CaptureError.stopped("The capture did not start."))
        }
        defer { timeout.cancel() }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                startWaiter = continuation
                do {
                    try stream.addRecordingOutput(output)
                } catch {
                    resumeStart(output, with: error)
                }
            }
        } catch {
            try? stream.removeRecordingOutput(output)
            if recording === output { recording = nil }
            throw error
        }
    }

    /// Finish the take; returns when the file is complete. A second call
    /// waits for the stop that runs.
    func stopTake() async throws {
        if let stopping { return try await stopping.value }
        guard let stream, let output = recording else { return }
        let task = Task { @MainActor in
            defer {
                self.stopping = nil
                if self.recording === output { self.recording = nil }
            }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.finishWaiter = continuation
                do {
                    try stream.removeRecordingOutput(output)
                } catch {
                    self.finishWaiter = nil
                    continuation.resume(throwing: error)
                }
            }
        }
        stopping = task
        try await task.value
    }

    var isRecording: Bool { recording != nil }

    func teardown() async {
        if isRecording || stopping != nil { try? await stopTake() }
        if let stream { try? await stream.stopCapture() }
        stream = nil
        region = nil
    }

    private func resumeStart(_ output: SCRecordingOutput, with error: Error?) {
        guard recording === output, let waiter = startWaiter else { return }
        startWaiter = nil
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }

    fileprivate func didStart(_ output: SCRecordingOutput) {
        resumeStart(output, with: nil)
    }

    fileprivate func didFinish(_ output: SCRecordingOutput) {
        guard recording === output, let waiter = finishWaiter else { return }
        finishWaiter = nil
        waiter.resume()
    }

    fileprivate func didFail(_ output: SCRecordingOutput, _ error: Error) {
        guard recording === output else { return }
        if startWaiter != nil {
            resumeStart(output, with: error)
        } else if let waiter = finishWaiter {
            finishWaiter = nil
            waiter.resume(throwing: error)
        } else {
            // The take failed while it recorded.
            recording = nil
            onTakeFailure?(error.localizedDescription)
        }
    }

    fileprivate func streamStopped(_ stream: SCStream, _ error: Error) {
        guard stream === self.stream else { return }
        self.stream = nil
        if let output = recording {
            if startWaiter != nil { resumeStart(output, with: error) }
            if let waiter = finishWaiter {
                finishWaiter = nil
                waiter.resume(throwing: error)
            }
            recording = nil
        }
        onStreamStop?(error.localizedDescription)
    }
}

/// The ScreenCaptureKit delegates, which run on other queues.
private final class DelegateProxy: NSObject, SCStreamDelegate, SCStreamOutput, SCRecordingOutputDelegate,
    @unchecked Sendable
{
    static let queue = DispatchQueue(label: "studiorecorder.frames", qos: .userInitiated)
    weak var owner: CaptureEngine?

    func stream(_: SCStream, didOutputSampleBuffer _: CMSampleBuffer, of _: SCStreamOutputType) {}

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let box = Unchecked((stream, error))
        Task { @MainActor in self.owner?.streamStopped(box.value.0, box.value.1) }
    }

    func recordingOutputDidStartRecording(_ output: SCRecordingOutput) {
        let box = Unchecked(output)
        Task { @MainActor in self.owner?.didStart(box.value) }
    }

    func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) {
        let box = Unchecked(output)
        Task { @MainActor in self.owner?.didFinish(box.value) }
    }

    func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) {
        let box = Unchecked((output, error))
        Task { @MainActor in self.owner?.didFail(box.value.0, box.value.1) }
    }
}

/// Carries a ScreenCaptureKit object to the main actor, which owns it.
private struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
