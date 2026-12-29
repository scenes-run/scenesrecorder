import AppKit
import CryptoKit
import Observation
import ScenesRecorderCore
import Security

enum UpdateError: Error, Equatable {
    case download, invalid, replace
    case system(String)

    var message: String {
        switch self {
        case .download: "Could not download the update"
        case .invalid: "The update is damaged"
        case .replace: "Could not replace the app"
        case .system(let version): "The update needs macOS \(version)"
        }
    }
}

/// Finds a new release at launch. When the person selects Update, it replaces
/// the app and opens it again.
@MainActor
@Observable
final class Updater {
    enum Phase: Equatable {
        case available
        /// Zero until the first bytes arrive.
        case downloading(Double)
        case installing
        case failed(UpdateError)
    }

    /// The release to offer.
    private(set) var release: AppRelease?
    private(set) var phase: Phase = .available
    private var task: Task<Void, Never>?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    var isUpdating: Bool {
        switch phase {
        case .downloading, .installing: true
        case .available, .failed: false
        }
    }

    /// Only a signed release can become another one and keep its permissions:
    /// a local build stays as it is.
    func check() async {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let current = AppVersion(text), await UpdateInstaller.isSignedRelease(Bundle.main.bundleURL),
              let (data, response) = try? await Self.session.data(from: AppRelease.latest),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let found = AppRelease(json: data), found.version > current
        else { return }
        release = found
        if ProcessInfo.processInfo.environment["SCENESRECORDER_AUTOSTART"] == "update" { update() }
    }

    func update() {
        guard let release, !isUpdating else { return }
        phase = .downloading(0)
        task = Task {
            do {
                let image = try await download(release)
                defer { try? FileManager.default.removeItem(at: image) }
                try Task.checkCancellation()
                phase = .installing
                NSApp.reopen(try await UpdateInstaller.install(release, from: image))
            } catch {
                phase = Task.isCancelled ? .available : .failed(error as? UpdateError ?? .replace)
            }
        }
    }

    /// Stop the download, or hide the offer until the next launch.
    func dismiss() {
        switch phase {
        case .downloading: task?.cancel()
        case .installing: break
        case .available, .failed: release = nil
        }
    }

    private func download(_ release: AppRelease) async throws -> URL {
        let progress = DownloadProgress { fraction in
            Task { @MainActor in
                if case .downloading(let last) = self.phase { self.phase = .downloading(max(last, fraction)) }
            }
        }
        guard let (file, response) = try? await Self.session.download(from: release.diskImage, delegate: progress)
        else { throw UpdateError.download }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw UpdateError.download
        }
        return file
    }
}

private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in
            report(progress.fractionCompleted)
        }
    }
}

enum UpdateInstaller {
    /// The signature of the releases. macOS keeps the permissions of the app
    /// only while it stays the same.
    private static let signature = """
        identifier "dev.opendle.scenesrecorder" and anchor apple generic \
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
        and certificate leaf[subject.OU] = "32J9W47SH8"
        """

    static func isSignedRelease(_ app: URL) async -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess
            && SecRequirementCreateWithString(signature as CFString, [], &requirement) == errSecSuccess
            && SecStaticCodeCheckValidity(code!, flags, requirement) == errSecSuccess
    }

    /// Replace the app with the one in IMAGE. Returns the place of the new app.
    static func install(_ release: AppRelease, from image: URL) async throws -> URL {
        let files = FileManager.default
        let digest = SHA256.hash(data: try Data(contentsOf: image)).map { String(format: "%02x", $0) }.joined()
        guard digest == release.sha256 else { throw UpdateError.invalid }

        let target = target
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? files.removeItem(at: work) }
        let app = work.appendingPathComponent("ScenesRecorder.app")
        // Not in WORK: on an external disk, macOS refuses a mount there.
        let mount = files.temporaryDirectory.appendingPathComponent("ScenesRecorder-\(UUID().uuidString)")
        defer { try? files.removeItem(at: mount) }
        try await copyApp(in: image, to: app, mount: mount)

        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard await isSignedRelease(app),
              (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) == release.version
        else { throw UpdateError.invalid }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        if let text = info?["LSMinimumSystemVersion"] as? String, let minimum = AppVersion(text),
           let now = AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"), now < minimum {
            throw UpdateError.system(text)
        }

        if files.fileExists(atPath: target.path) {
            // The new app must not get the quarantine of the old one.
            _ = try files.replaceItemAt(target, withItemAt: app, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: app, to: target)
        }
        return target
    }

    /// The app itself. When it runs from a disk image or from the read-only
    /// copy that macOS makes of a quarantined app, the Applications folder.
    private static var target: URL {
        let app = Bundle.main.bundleURL
        let folder = app.deletingLastPathComponent()
        let readOnly = try? folder.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly
        return readOnly == true ? URL(fileURLWithPath: "/Applications/ScenesRecorder.app") : app
    }

    private static func copyApp(in image: URL, to app: URL, mount: URL) async throws {
        let attach = ["attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path]
        guard await Process.status(of: "/usr/bin/hdiutil", attach) == 0 else { throw UpdateError.invalid }
        let copy = Result { try FileManager.default.copyItem(at: mount.appendingPathComponent("ScenesRecorder.app"), to: app) }
        // The mounted image must go before its folder does.
        _ = await Process.status(of: "/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path])
        try copy.get()
    }
}

extension Process {
    /// Run TOOL to its end. Nil when it does not start.
    static func status(of tool: String, _ arguments: [String]) async -> Int32? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: nil)
            }
        }
    }
}
