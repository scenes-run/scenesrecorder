import Foundation
import StudioRecorderCore

/// A failed bridge command: `retryable` errors can succeed later.
struct BridgeError: Error, LocalizedError {
    let message: String
    let status: Int?
    let retryable: Bool

    var errorDescription: String? { message }
}

/// The bytes of an upload that are sent.
struct UploadProgress: Sendable, Equatable {
    let sent: Int64
    let total: Int64

    var fraction: Double { total > 0 ? min(Double(sent) / Double(total), 1) : 0 }

    init(sent: Int64, total: Int64) {
        self.sent = sent
        self.total = total
    }

    /// A line `progress <sent> <total>` of the bridge.
    init?(line: Substring) {
        let words = line.split(separator: " ")
        guard words.count == 3, words[0] == "progress", let sent = Int64(words[1]), let total = Int64(words[2])
        else { return nil }
        self.init(sent: sent, total: total)
    }
}

/// Runs `bridge/recorder_bridge.py` in the studiotools environment
/// (`uv run --project STUDIOTOOLS python BRIDGE ...`). Each command prints
/// one JSON object.
struct Bridge: Sendable {
    let studiotools: URL
    let script: URL

    static func current() -> Bridge {
        Bridge(studiotools: Settings.studiotoolsURL, script: bridgeScriptURL())
    }

    private static func bridgeScriptURL() -> URL {
        if let url = Bundle.main.url(forResource: "recorder_bridge", withExtension: "py") {
            return url
        }
        // `swift run` from the repository: the bridge is next to the sources.
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("bridge/recorder_bridge.py")
    }

    func run(
        _ arguments: [String], timeout: TimeInterval = 120,
        onProgress: (@Sendable (UploadProgress) -> Void)? = nil
    ) async throws -> [String: Any] {
        guard let uv = Bridge.uvExecutable() else {
            throw BridgeError(message: "uv is not installed.", status: nil, retryable: false)
        }
        guard FileManager.default.fileExists(atPath: studiotools.appendingPathComponent("pyproject.toml").path) else {
            throw BridgeError(
                message: "studiotools is not at \(studiotools.path).", status: nil, retryable: false)
        }
        let process = Process()
        process.executableURL = uv
        process.arguments = ["run", "--quiet", "--project", studiotools.path, "python", script.path] + arguments
        process.currentDirectoryURL = studiotools
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = Bridge.searchPath.joined(separator: ":")
        environment["UV_LINK_MODE"] = "copy"
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let (output, errors, status) = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<(Data, Data, Int32), Error>) in
            // Each pipe drains on its own queue until EOF; the answer waits
            // for both, but never long after exit (a child can keep a pipe).
            let drained = DispatchGroup()
            let outBuffer = DataBuffer()
            let errBuffer = DataBuffer()
            drained.enter()
            DispatchQueue.global().async {
                let handle = stdout.fileHandleForReading
                while case let data = handle.availableData, !data.isEmpty { outBuffer.append(data) }
                drained.leave()
            }
            drained.enter()
            DispatchQueue.global().async {
                let handle = stderr.fileHandleForReading
                var rest = Data()
                while case let data = handle.availableData, !data.isEmpty {
                    rest.append(data)
                    while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
                        let line = rest[rest.startIndex...end]
                        if let progress = UploadProgress(line: String(decoding: line.dropLast(), as: UTF8.self)[...]) {
                            onProgress?(progress)
                        } else {
                            errBuffer.append(Data(line))
                        }
                        rest = Data(rest[(end + 1)...])
                    }
                }
                errBuffer.append(rest)
                drained.leave()
            }
            process.terminationHandler = { process in
                _ = drained.wait(timeout: .now() + 2)
                continuation.resume(returning: (outBuffer.data, errBuffer.data, process.terminationStatus))
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: BridgeError(
                    message: error.localizedDescription, status: nil, retryable: false))
                return
            }
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard process.isRunning else { return }
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
            }
        }

        let lastLine = String(decoding: output, as: UTF8.self)
            .split(separator: "\n").last.map(String.init) ?? ""
        guard let object = try? JSONSerialization.jsonObject(with: Data(lastLine.utf8)) as? [String: Any] else {
            let detail = String(decoding: errors, as: UTF8.self)
                .split(separator: "\n").last.map(String.init) ?? "exit \(status)"
            throw BridgeError(message: detail, status: nil, retryable: true)
        }
        if object["ok"] as? Bool == true { return object }
        throw BridgeError(
            message: object["error"] as? String ?? "Studio refused the request.",
            status: object["status"] as? Int,
            retryable: object["retryable"] as? Bool ?? false
        )
    }

    private static let searchPath: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let inherited = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.cargo/bin",
                "\(home)/.pyenv/shims", "/usr/bin", "/bin"] + inherited
    }()

    static func uvExecutable() -> URL? {
        searchPath.lazy
            .map { URL(fileURLWithPath: $0).appendingPathComponent("uv") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

private final class DataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ data: Data) {
        lock.lock()
        storage.append(data)
        lock.unlock()
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

// MARK: - Studio data

struct StudioProject: Identifiable, Hashable, Sendable {
    let id: String
    let slug: String
    let title: String
    let kind: String
    let status: String
}

struct StudioScript: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let status: String
    let version: Int
    let text: String
}

struct ProjectBundle: Sendable {
    let project: StudioProject
    let scripts: [StudioScript]
    let clips: [VoiceClip]
    let shots: [ShotInfo]
    /// When the shots were read: Studio knows each take uploaded before.
    let readAt: Date
    let webURL: URL?
}

extension Bridge {
    func projects() async throws -> [StudioProject] {
        let answer = try await run(["projects"])
        return (answer["items"] as? [[String: Any]] ?? []).compactMap(StudioProject.init(json:))
    }

    func project(_ id: String) async throws -> ProjectBundle {
        let readAt = Date()
        let answer = try await run(["project", "--project", id])
        guard let project = (answer["project"] as? [String: Any]).flatMap(StudioProject.init(json:)) else {
            throw BridgeError(message: "Studio sent no project.", status: nil, retryable: true)
        }
        let scripts = (answer["scripts"] as? [[String: Any]] ?? []).compactMap { row -> StudioScript? in
            guard let id = row["id"] as? String, let text = row["text"] as? String else { return nil }
            return StudioScript(
                id: id, label: row["label"] as? String ?? "Script",
                status: row["status"] as? String ?? "", version: row["version_number"] as? Int ?? 0,
                text: text)
        }
        let clipData = try JSONSerialization.data(withJSONObject: answer["clips"] ?? [])
        let clips = (try? JSONDecoder().decode([VoiceClip].self, from: clipData)) ?? []
        let shotData = try JSONSerialization.data(withJSONObject: answer["shots"] ?? [])
        let shots = (try? JSONDecoder().decode([ShotInfo].self, from: shotData)) ?? []
        let web = (answer["web_url"] as? String).flatMap(URL.init(string:))
        return ProjectBundle(project: project, scripts: scripts, clips: clips, shots: shots, readAt: readAt, webURL: web)
    }

}

extension StudioProject {
    init?(json: [String: Any]) {
        guard let id = json["id"] as? String else { return nil }
        self.init(
            id: id, slug: json["slug"] as? String ?? id, title: json["title"] as? String ?? id,
            kind: json["kind"] as? String ?? "", status: json["status"] as? String ?? "")
    }
}
