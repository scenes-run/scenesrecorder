import AVFoundation
import Foundation
import Observation
import StudioRecorderCore

/// Every take, kept in `takes.json`. A file stays on disk until Studio holds
/// it; uploaded files are removed after `keepUploadedDays`.
@MainActor
@Observable
final class TakeStore {
    private(set) var takes: [Take] = []
    private(set) var uploadingID: UUID?
    private let fileURL = Folders.support.appendingPathComponent("takes.json")
    private let keepUploadedDays = 7.0
    private var timer: Timer?
    private var working = false
    /// Recipe data of a take, written by the session when it saves the take.
    private var recipes: [UUID: [String: Any]] = [:]

    init() {
        load()
        prune()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { self.pump() }
        }
        pump()
    }

    // MARK: Queries

    var outstanding: [Take] { takes.filter(\.isOutstanding) }
    var failedCount: Int { takes.filter { $0.status == .failed || $0.status == .refused }.count }

    func takes(project: String, line: String) -> [Take] {
        takes.filter { $0.projectID == project && $0.lineCode == line && $0.status != .discarded }
    }

    /// The state of LINE: BASE from the Studio shots, else in review when a
    /// take of this Mac is on its way to Studio.
    func state(of line: LinePlan, project: String, base: LineState) -> LineState {
        if case .approved = base { return base }
        let sent: Set<Take.Status> = [.pending, .uploading, .uploaded, .failed]
        if takes(project: project, line: line.code).contains(where: { sent.contains($0.status) }) {
            return .inReview(shot: line.code)
        }
        return base
    }

    func nextTakeNumber(project: String, line: String) -> Int {
        (takes.filter { $0.projectID == project && $0.lineCode == line }.map(\.takeNumber).max() ?? 0) + 1
    }

    func url(of take: Take) -> URL { Folders.recordings.appendingPathComponent(take.fileName) }

    // MARK: Changes

    /// Record a new take with its provisional recipe, before its file exists.
    func add(_ take: Take, recipe: [String: Any]) {
        takes.append(take)
        recipes[take.id] = recipe
        writeRecipe(take.id, recipe)
        save()
    }

    /// The file of TAKE is complete: queue it for upload.
    func finish(_ id: UUID, durationS: Double, recipe: [String: Any]) {
        update(id) {
            $0.durationS = durationS
            $0.status = .pending
        }
        recipes[id] = recipe
        writeRecipe(id, recipe)
        // The upload starts on the next turn, after a possible `hold`.
        Task { pump() }
    }

    /// Keep TAKE on disk without an upload until the person retries it.
    func hold(_ id: UUID, reason: String) {
        update(id) {
            $0.status = .refused
            $0.lastError = reason
        }
    }

    func discard(_ id: UUID) {
        guard let take = takes.first(where: { $0.id == id }), take.status != .uploaded, take.status != .uploading
        else { return }
        try? FileManager.default.trashItem(at: url(of: take), resultingItemURL: nil)
        update(id) { $0.status = .discarded }
    }

    func retryNow() {
        for take in takes where take.status == .failed || take.status == .refused {
            update(take.id) {
                $0.status = .pending
                $0.nextAttemptAt = nil
            }
        }
        pump()
    }

    private func update(_ id: UUID, _ change: (inout Take) -> Void) {
        guard let index = takes.firstIndex(where: { $0.id == id }) else { return }
        change(&takes[index])
        save()
    }

    // MARK: Upload

    /// Upload the next due take, one at a time.
    func pump() {
        guard Folders.sandbox == nil, !working, let take = takes.first(where: { $0.isDue(at: Date()) }) else { return }
        working = true
        uploadingID = take.id
        update(take.id) { $0.status = .uploading }
        Task {
            await upload(take)
            working = false
            uploadingID = nil
            pump()
        }
    }

    private func upload(_ take: Take) async {
        let file = url(of: take)
        guard FileManager.default.fileExists(atPath: file.path) else {
            update(take.id) { $0.fail("The file is missing.", retryable: false) }
            return
        }
        guard await isPlayable(file) else {
            update(take.id) { $0.fail("The file is damaged.", retryable: false) }
            return
        }
        let job = Folders.support.appendingPathComponent("jobs/\(take.id.uuidString).json")
        do {
            // Without its recipe a take would make another revision body:
            // Studio refuses a repeat whose body changed.
            guard let recipe = recipes[take.id] ?? readRecipe(take.id) else {
                update(take.id) { $0.fail("The take record is missing.", retryable: false) }
                return
            }
            try FileManager.default.createDirectory(
                at: job.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: jobBody(take, file: file, recipe: recipe), options: [.sortedKeys])
                .write(to: job, options: .atomic)
            let answer = try await Bridge.current().run(["upload", "--job", job.path], timeout: 1800)
            update(take.id) {
                $0.status = .uploaded
                $0.uploadedAt = Date()
                $0.revisionID = answer["revision_id"] as? String
                $0.mediaID = answer["media_id"] as? String
                $0.sha256 = answer["sha256"] as? String
                $0.lastError = nil
            }
            try? FileManager.default.removeItem(at: job)
        } catch let error as BridgeError {
            update(take.id) { $0.fail(error.message, retryable: error.retryable) }
        } catch {
            update(take.id) { $0.fail(error.localizedDescription, retryable: true) }
        }
    }

    private func jobBody(_ take: Take, file: URL, recipe: [String: Any]) -> [String: Any] {
        let line = recipe["line"] as? [String: Any] ?? [:]
        let title = take.lineTitle.isEmpty ? take.lineCode : "\(take.lineCode) · \(take.lineTitle)"
        return [
            "take_id": take.id.uuidString.lowercased(),
            "project_id": take.projectID,
            "file": file.path,
            "label": take.takeNumber > 1 ? "\(title) — take \(take.takeNumber)" : title,
            "notes": "",
            "shot": [
                "code": take.lineCode,
                "title": take.lineTitle,
                "beat_label": take.lineCode,
                "start_s": line["timeline_start_s"] as? Double ?? 0,
                "end_s": (line["timeline_start_s"] as? Double ?? 0) + take.plannedS,
                "sort_order": take.lineIndex + 1,
                // A new shot keeps the sound of its takes (system audio).
                "effects": ["shot_audio": "model"],
            ],
            "recipe": recipe["recipe"] ?? [:],
        ]
    }

    private func isPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration),
              let tracks = try? await asset.loadTracks(withMediaType: .video)
        else { return false }
        return duration.seconds > 0 && !tracks.isEmpty
    }

    // MARK: Persistence

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? decoder.decode([Take].self, from: data)
        else {
            // Keep the records that this build cannot read; never write over them.
            let aside = fileURL.deletingLastPathComponent()
                .appendingPathComponent("takes.json.unread-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            return
        }
        takes = recoverTakes(stored) { FileManager.default.fileExists(atPath: self.url(of: $0).path) }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(takes).write(to: fileURL, options: .atomic)
    }

    private func recipeURL(_ id: UUID) -> URL {
        Folders.support.appendingPathComponent("recipes/\(id.uuidString).json")
    }

    private func writeRecipe(_ id: UUID, _ recipe: [String: Any]) {
        let url = recipeURL(id)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: recipe, options: [.sortedKeys]).write(to: url, options: .atomic)
    }

    private func readRecipe(_ id: UUID) -> [String: Any]? {
        (try? Data(contentsOf: recipeURL(id))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Remove the files of takes that Studio has held for a week, and the
    /// records of discarded takes.
    private func prune() {
        let limit = Date().addingTimeInterval(-keepUploadedDays * 86400)
        for take in takes where take.status == .uploaded && (take.uploadedAt ?? .distantFuture) < limit {
            try? FileManager.default.removeItem(at: url(of: take))
            try? FileManager.default.removeItem(at: recipeURL(take.id))
        }
        takes.removeAll {
            ($0.status == .uploaded && ($0.uploadedAt ?? .distantFuture) < limit) || $0.status == .discarded
        }
        save()
    }
}
