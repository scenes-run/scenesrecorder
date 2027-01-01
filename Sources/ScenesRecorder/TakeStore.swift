import AVFoundation
import Foundation
import Observation
import ScenesRecorderCore

/// Every take, kept in `takes.json`. A file stays on disk until Scenes holds
/// it; uploaded files are removed after `keepUploadedDays`.
@MainActor
@Observable
final class TakeStore {
    private(set) var takes: [Take] = []
    private(set) var uploadingID: UUID?
    /// Nil before the first byte goes to Scenes.
    private(set) var uploadProgress: UploadProgress?
    private var owner: ScenesAccount.Owner?
    private var client: ScenesClient?
    private var uploadTask: Task<Void, Never>?
    var authorizationEnded: (() -> Void)?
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

    func connect(_ client: ScenesClient, owner: ScenesAccount.Owner) {
        self.client = client
        self.owner = owner
        pump()
    }

    /// The takes of the demo account. Without a client, no upload can start.
    func showDemo() { owner = Demo.account.owner }

    func disconnect() {
        uploadTask?.cancel()
        client = nil
        owner = nil
    }

    // MARK: Queries

    var currentTakes: [Take] {
        guard let owner else { return [] }
        return takes.filter { $0.owner == owner }
    }

    /// Takes with no recorded account. Only offer these in their original project.
    func unpaired(project: String?) -> [Take] {
        guard owner != nil else { return [] }
        return takes.filter { $0.owner == nil && $0.projectID == project && $0.isOutstanding }
    }

    func sendUnpaired(_ take: Take, project: String?) {
        guard let owner, unpaired(project: project).contains(take) else { return }
        update(take.id) {
            $0.owner = owner
            $0.status = .pending
            $0.nextAttemptAt = nil
        }
        pump()
    }

    var outstanding: [Take] { currentTakes.filter(\.isOutstanding) }
    var failedCount: Int { currentTakes.filter { $0.status == .failed || $0.status == .refused }.count }

    func takes(project: String, line: String) -> [Take] {
        currentTakes.filter { $0.projectID == project && $0.lineCode == line && $0.status != .discarded }
    }

    func state(of line: LinePlan, project: String, base: LineState, readAt: Date?) -> LineState {
        base.merged(with: takes(project: project, line: line.code), code: line.code, readAt: readAt)
    }

    func nextTakeNumber(project: String, line: String) -> Int {
        (takes.filter { $0.projectID == project && $0.lineCode == line }.map(\.takeNumber).max() ?? 0) + 1
    }

    func url(of take: Take) -> URL { Folders.recordings.appendingPathComponent(take.fileName) }

    // MARK: Changes

    /// Record a new take with its provisional recipe, before its file exists.
    func add(_ take: Take, recipe: [String: Any]) {
        var take = take
        take.owner = owner
        takes.append(take)
        recipes[take.id] = recipe
        writeRecipe(take.id, recipe)
        save()
    }

    /// The take records now: keep its real tracks and frame for a recovery.
    func started(_ id: UUID, recipe: [String: Any]) {
        recipes[id] = recipe
        writeRecipe(id, recipe)
    }

    /// The file of TAKE is complete: queue it for upload.
    func finish(_ id: UUID, durationS: Double, hasVoice: Bool, recipe: [String: Any]) {
        update(id) {
            $0.durationS = durationS
            $0.hasVoice = hasVoice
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
        for take in currentTakes where take.status == .failed || take.status == .refused {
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
        guard Folders.sandbox == nil, !working, let client, let owner,
              let take = takes.first(where: { $0.isDue(for: owner, at: Date()) }) else { return }
        working = true
        uploadingID = take.id
        uploadProgress = nil
        update(take.id) {
            $0.status = .uploading
            $0.lastError = nil
        }
        uploadTask = Task {
            await upload(take, client: client)
            uploadTask = nil
            working = false
            uploadingID = nil
            uploadProgress = nil
            pump()
        }
    }

    private func upload(_ take: Take, client: ScenesClient) async {
        let file = url(of: take)
        guard FileManager.default.fileExists(atPath: file.path) else {
            update(take.id) { $0.fail("The file is missing.", retryable: false) }
            return
        }
        do {
            let playable = await isPlayable(file)
            try Task.checkCancellation()
            guard playable else { throw ScenesError("The file is damaged.") }
            // Without its recipe a take would make another revision body:
            // Scenes refuses a repeat whose body changed.
            guard let recipe = recipes[take.id] ?? readRecipe(take.id) else {
                update(take.id) { $0.fail("The take record is missing.", retryable: false) }
                return
            }
            let job = try JSONSerialization.data(withJSONObject: jobBody(take, file: file, recipe: recipe))
            let answer = try await client.upload(job: job) { progress in
                Task { @MainActor in
                    if self.uploadingID == take.id { self.uploadProgress = progress }
                }
            }
            update(take.id) {
                $0.status = .uploaded
                $0.uploadedAt = Date()
                $0.revisionID = answer.revisionID
                $0.mediaID = answer.mediaID
                $0.sha256 = answer.sha256
                $0.lastError = nil
            }
        } catch let error as ScenesError where error.status == 401 {
            update(take.id) {
                $0.status = .pending
                $0.lastError = error.message
            }
            if !Task.isCancelled {
                self.client = nil
                authorizationEnded?()
            }
        } catch is CancellationError {
            update(take.id) { $0.status = .pending }
        } catch let error as ScenesError {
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
        for take in takes where take.status == .refused && take.durationS == 0 {
            Task { await measure(take) }
        }
    }

    /// Read the length of a take that never finished from its file.
    private func measure(_ take: Take) async {
        guard let duration = try? await AVURLAsset(url: url(of: take)).load(.duration).seconds, duration > 0,
              var record = readRecipe(take.id), var recipe = record["recipe"] as? [String: Any],
              var plan = recipe["plan"] as? [String: Any]
        else { return }
        plan["recorded_s"] = (duration * 1000).rounded() / 1000
        recipe["plan"] = plan
        record["recipe"] = recipe
        writeRecipe(take.id, record)
        let audio = (recipe["settings"] as? [String: Any])?["audio"] as? [Any]
        update(take.id) {
            $0.durationS = duration
            $0.hasVoice = (audio?.count ?? 1) > 1
        }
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

    /// Remove the files of takes that Scenes has held for a week, and the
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
