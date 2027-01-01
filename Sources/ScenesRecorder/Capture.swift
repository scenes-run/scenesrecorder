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

/// One stream for the whole session; each take writes the samples of the
/// stream from its start to its end, so a take starts at once.
@MainActor
final class CaptureEngine: NSObject {
    private var stream: SCStream?
    private var writer: TakeWriter?
    private var stopping: Task<Void, Error>?
    private(set) var region: CaptureRegion?
    private let samples = StreamSamples()
    private let microphone: Microphone
    /// The microphone that the stream reads.
    private var streamMicrophone: Microphone.Device?
    /// The microphone of the running or last take; nil without its sound.
    private(set) var takeMicrophone: Microphone.Device?
    private(set) var outputSize: CGSize = .zero
    /// Set before closing the file, in case a normal stop is already waiting.
    private(set) var streamFailure: String?
    /// The stream stopped by itself, for example when the window closed.
    var onStreamStop: ((String) -> Void)?
    /// The running take failed; its file can be incomplete.
    var onTakeFailure: ((String) -> Void)?

    init(microphone: Microphone) {
        self.microphone = microphone
        super.init()
        samples.owner = self
    }

    func prepare(source: CaptureSource) async throws {
        await teardown()
        let region = try await CaptureSources.region(for: source)
        let voice = microphone.active
        samples.forgetFrame()
        let stream = SCStream(
            filter: region.filter, configuration: makeConfiguration(region, microphone: voice), delegate: samples)
        try stream.addStreamOutput(samples, type: .screen, sampleHandlerQueue: StreamSamples.queue)
        try stream.addStreamOutput(samples, type: .audio, sampleHandlerQueue: StreamSamples.queue)
        if voice != nil {
            try stream.addStreamOutput(samples, type: .microphone, sampleHandlerQueue: StreamSamples.queue)
        }
        try await stream.startCapture()
        streamFailure = nil
        self.stream = stream
        self.region = region
        streamMicrophone = voice
        microphone.level = voice == nil ? nil : 0
    }

    /// Follow the window and the microphone before a take. Another display
    /// or microphone needs a new stream.
    func reframe(source: CaptureSource) async throws {
        guard !isRecording else { return }
        guard let stream, let region, microphone.active == streamMicrophone else {
            return try await prepare(source: source)
        }
        let fresh = try await CaptureSources.region(for: source)
        if fresh.displayID != region.displayID {
            try await prepare(source: source)
        } else if fresh.rect != region.rect || size(of: fresh) != outputSize {
            try await stream.updateConfiguration(makeConfiguration(fresh, microphone: streamMicrophone))
            samples.forgetFrame()
            self.region = fresh
        }
    }

    private func size(of region: CaptureRegion) -> CGSize {
        ScenesRecorder.outputSize(
            points: region.pointSize, scale: CGFloat(region.filter.pointPixelScale), height: Settings.videoHeight)
    }

    private func makeConfiguration(_ region: CaptureRegion, microphone: Microphone.Device?) -> SCStreamConfiguration {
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
        config.queueDepth = 8
        // System audio goes into the take; this app plays nothing.
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.captureMicrophone = microphone != nil
        config.microphoneCaptureDeviceID = microphone?.id
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        outputSize = size
        return config
    }

    /// Start a take into URL; returns when the first frame is written.
    func startTake(to url: URL) async throws {
        guard stream != nil else { throw CaptureError.notReady }
        guard writer == nil else { throw CaptureError.stopped("A take is already running.") }
        let writer = try TakeWriter(
            url: url, size: outputSize, codec: Settings.codec, frameRate: Settings.frameRate,
            microphone: streamMicrophone != nil, queue: StreamSamples.queue)
        writer.onFailure = { [weak self, weak writer] error in
            Task { @MainActor in
                guard let self, let writer else { return }
                self.takeFailed(writer, error)
            }
        }
        self.writer = writer
        takeMicrophone = streamMicrophone
        do {
            try await samples.start(writer, size: outputSize)
        } catch {
            samples.detach(writer)
            if self.writer === writer { self.writer = nil }
            throw error
        }
    }

    /// Finish the take; returns when the file is complete. A second call
    /// waits for the stop that runs.
    func stopTake() async throws {
        if let stopping { return try await stopping.value }
        guard let writer else { return }
        let task = Task { @MainActor in
            defer {
                self.samples.detach(writer)
                self.stopping = nil
                if self.writer === writer { self.writer = nil }
            }
            let hasMicrophone = try await writer.finish()
            if !hasMicrophone { self.takeMicrophone = nil }
        }
        stopping = task
        try await task.value
    }

    var isRecording: Bool { writer != nil }

    func teardown() async {
        if isRecording || stopping != nil { try? await stopTake() }
        let old = stream
        stream = nil
        region = nil
        streamMicrophone = nil
        if let old { try? await old.stopCapture() }
        microphone.level = nil
    }

    private func takeFailed(_ failed: TakeWriter, _ error: Error) {
        guard writer === failed, stopping == nil else { return }
        samples.detach(failed)
        writer = nil
        onTakeFailure?(error.localizedDescription)
    }

    fileprivate func microphoneLevel(_ value: Double) {
        guard streamMicrophone != nil else { return }
        // Up at once, down slowly, like a level meter.
        microphone.level = max(value, (microphone.level ?? 0) * 0.8)
    }

    fileprivate func streamStopped(_ stopped: SCStream, _ error: Error) {
        guard stopped === stream else { return }
        streamFailure = error.localizedDescription
        stream = nil
        streamMicrophone = nil
        microphone.level = nil
        writer?.abort(error)
        Task {
            // Close the file first, so that the part before the stop plays.
            try? await stopTake()
            onStreamStop?(error.localizedDescription)
        }
    }
}

/// The samples of the stream and its delegate calls. Its state belongs to
/// `queue`.
private final class StreamSamples: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    static let queue = DispatchQueue(label: "scenesrecorder.frames", qos: .userInitiated)
    weak var owner: CaptureEngine?
    private var writer: TakeWriter?
    private var meter = LevelMeter()
    /// The picture on screen now: the stream sends a frame only on a change.
    private var frame: CVPixelBuffer?

    func start(_ writer: TakeWriter, size: CGSize) async throws {
        Self.queue.sync { self.writer = writer }
        try await writer.start { [self] in
            guard let frame, CVPixelBufferGetWidth(frame) == Int(size.width),
                  CVPixelBufferGetHeight(frame) == Int(size.height)
            else { return nil }
            return frame
        }
    }

    func detach(_ writer: TakeWriter) {
        Self.queue.sync { if self.writer === writer { self.writer = nil } }
    }

    /// The recorded area changed: the last frame shows the old one.
    func forgetFrame() {
        Self.queue.sync { frame = nil }
    }

    func stream(_: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid else { return }
        switch type {
        case .screen:
            guard let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
                let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
                let buffer = sample.imageBuffer
            else { return }
            frame = buffer
            writer?.append(buffer, at: sample.presentationTimeStamp)
        case .audio:
            writer?.append(systemSound: sample)
        case .microphone:
            writer?.append(microphone: sample)
            if let level = meter.add(sample) {
                Task { @MainActor in self.owner?.microphoneLevel(level) }
            }
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let box = Unchecked((stream, error))
        Task { @MainActor in self.owner?.streamStopped(box.value.0, box.value.1) }
    }
}

/// Carries a ScreenCaptureKit object to the main actor, which owns it.
private struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
