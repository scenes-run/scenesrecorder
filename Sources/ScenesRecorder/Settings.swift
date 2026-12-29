import AppKit
import Foundation

/// Output resolution of the takes, by height. The width follows the source.
enum VideoHeight: Int, CaseIterable, Identifiable, Codable {
    case native = 0
    case p720 = 720
    case p1080 = 1080
    case p1440 = 1440
    case p2160 = 2160

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .native: "Native"
        case .p2160: "4K"
        default: "\(rawValue)p"
        }
    }
}

enum VideoCodec: String, CaseIterable, Identifiable, Codable {
    case h264, hevc

    var id: String { rawValue }
    var label: String { self == .h264 ? "H.264" : "HEVC" }
}

/// A window size in points, applied to the source window before a session.
struct WindowSize: Hashable, Codable, Identifiable {
    let width: Int
    let height: Int

    var id: String { "\(width)x\(height)" }
    var label: String { "\(width) × \(height)" }
    var size: CGSize { CGSize(width: width, height: height) }

    static let presets = [
        WindowSize(width: 1280, height: 720),
        WindowSize(width: 1440, height: 810),
        WindowSize(width: 1600, height: 900),
        WindowSize(width: 1920, height: 1080),
    ]
}

/// User settings, kept in `UserDefaults`.
enum Settings {
    private static var defaults: UserDefaults { .standard }

    /// Keep legacy settings from `dev.opendle.studiorecorder` until they change.
    static func useOldValues() {
        if let old = defaults.persistentDomain(forName: "dev.opendle.studiorecorder") {
            defaults.register(defaults: old)
        }
    }

    /// True after the app asked macOS for this permission.
    static func wasRequested(_ permission: String) -> Bool {
        defaults.bool(forKey: "requested.\(permission)")
    }

    static func setRequested(_ permission: String) {
        defaults.set(true, forKey: "requested.\(permission)")
    }

    /// The person chose to use the app without Accessibility.
    static var skipsAccessibility: Bool {
        get { defaults.bool(forKey: "skipsAccessibility") }
        set { defaults.set(newValue, forKey: "skipsAccessibility") }
    }

    static var nextShortcut: Shortcut {
        get { decode("shortcut.next") ?? .defaultNext }
        set { encode(newValue, "shortcut.next") }
    }

    static var redoShortcut: Shortcut {
        get { decode("shortcut.redo") ?? .defaultRedo }
        set { encode(newValue, "shortcut.redo") }
    }

    static var microphoneShortcut: Shortcut {
        get { decode("shortcut.microphone") ?? .defaultMicrophone }
        set { encode(newValue, "shortcut.microphone") }
    }

    /// Record the microphone as a second audio track.
    static var microphone: Bool {
        get { defaults.bool(forKey: "microphone") }
        set { defaults.set(newValue, forKey: "microphone") }
    }

    /// The ID of the chosen input device; nil follows the system input.
    static var microphoneDevice: String? {
        get { defaults.string(forKey: "microphoneDevice") }
        set { defaults.set(newValue, forKey: "microphoneDevice") }
    }

    static var videoHeight: VideoHeight {
        get { VideoHeight(rawValue: defaults.object(forKey: "videoHeight") as? Int ?? 1080) ?? .p1080 }
        set { defaults.set(newValue.rawValue, forKey: "videoHeight") }
    }

    static var codec: VideoCodec {
        get { VideoCodec(rawValue: defaults.string(forKey: "codec") ?? "") ?? .h264 }
        set { defaults.set(newValue.rawValue, forKey: "codec") }
    }

    static var frameRate: Int {
        get { defaults.object(forKey: "frameRate") as? Int ?? 60 }
        set { defaults.set(newValue, forKey: "frameRate") }
    }

    /// Wait on the next line that has no approved or in-review take.
    static var skipCovered: Bool {
        get { defaults.object(forKey: "skipCovered") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "skipCovered") }
    }

    static var lastProjectID: String? {
        get { defaults.string(forKey: "lastProjectID") }
        set { defaults.set(newValue, forKey: "lastProjectID") }
    }

    static var lastScriptID: String? {
        get { defaults.string(forKey: "lastScriptID") }
        set { defaults.set(newValue, forKey: "lastScriptID") }
    }

    /// The bundle ID and title of the last source window.
    static var lastSource: SourceMemory? {
        get { decode("lastSource") }
        set { encode(newValue, "lastSource") }
    }

    /// The line to open for a script, by script ID.
    static func line(for script: String) -> Int {
        defaults.integer(forKey: "line.\(script)")
    }

    static func setLine(_ line: Int, for script: String) {
        defaults.set(line, forKey: "line.\(script)")
    }

    private static func decode<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func encode<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}

struct SourceMemory: Codable, Equatable {
    let bundleID: String?
    let title: String?
    let displayID: UInt32?
}

/// Folders of the app. `SCENESRECORDER_SANDBOX=DIR` puts the takes and
/// their records in DIR and turns uploads off.
enum Folders {
    private static let environment = ProcessInfo.processInfo.environment
    static let sandbox: URL? = (environment["SCENESRECORDER_SANDBOX"] ?? environment["STUDIORECORDER_SANDBOX"])
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    static var recordings: URL {
        if let sandbox { return ensure(sandbox.appendingPathComponent("Recordings", isDirectory: true)) }
        return folder(in: .moviesDirectory)
    }

    static var support: URL {
        if let sandbox { return ensure(sandbox.appendingPathComponent("Support", isDirectory: true)) }
        return folder(in: .applicationSupportDirectory)
    }

    /// Move a legacy `Studio Recorder` folder to `ScenesRecorder`, or keep
    /// using it when the move fails.
    private static func folder(in place: FileManager.SearchPathDirectory) -> URL {
        let files = FileManager.default
        let base = files.urls(for: place, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("ScenesRecorder", isDirectory: true)
        let old = base.appendingPathComponent("Studio Recorder", isDirectory: true)
        if !files.fileExists(atPath: url.path), files.fileExists(atPath: old.path) {
            guard (try? files.moveItem(at: old, to: url)) != nil else { return old }
        }
        return ensure(url)
    }

    private static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
