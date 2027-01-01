import Foundation

/// One recorded take of one line. The local file stays until Scenes holds it.
public struct Take: Sendable, Codable, Identifiable, Equatable {
    public enum Status: String, Sendable, Codable {
        /// The file is being written.
        case recording
        /// On disk, waiting for its upload.
        case pending
        case uploading
        /// Scenes holds the file: the SHA-256 matched.
        case uploaded
        /// The last upload failed; a later attempt can succeed.
        case failed
        /// Held locally or refused by Scenes. Only a person can release it.
        case refused
        /// The owner discarded the take before its upload.
        case discarded
    }

    public let id: UUID
    /// The account that recorded the take, if present.
    public var owner: ScenesAccount.Owner?
    public let projectID: String
    public let projectSlug: String
    public let scriptRevisionID: String?
    public let lineIndex: Int
    public let lineCode: String
    public let lineTitle: String
    public let takeNumber: Int
    /// Path relative to the recordings folder.
    public let fileName: String
    public let createdAt: Date
    public var durationS: Double
    /// Whether the file has a microphone track, if known.
    public var hasVoice: Bool?
    public let minimumS: Double
    public let plannedS: Double
    public var status: Status
    public var attempts: Int
    public var lastError: String?
    public var nextAttemptAt: Date?
    public var revisionID: String?
    public var mediaID: String?
    public var sha256: String?
    public var uploadedAt: Date?

    public init(
        id: UUID = UUID(), projectID: String, projectSlug: String, scriptRevisionID: String?,
        line: LinePlan, takeNumber: Int, fileName: String, createdAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.projectSlug = projectSlug
        self.scriptRevisionID = scriptRevisionID
        self.lineIndex = line.index
        self.lineCode = line.code
        self.lineTitle = line.title
        self.takeNumber = takeNumber
        self.fileName = fileName
        self.createdAt = createdAt
        self.durationS = 0
        self.minimumS = line.minimumS
        self.plannedS = line.plannedS
        self.status = .recording
        self.attempts = 0
    }

    /// The take still needs an upload.
    public var isOutstanding: Bool {
        switch status {
        case .pending, .uploading, .failed, .refused: true
        case .recording, .uploaded, .discarded: false
        }
    }

    public func isDue(for account: ScenesAccount.Owner, at now: Date) -> Bool {
        owner == account && isDue(at: now)
    }

    /// The take is due for an upload attempt at NOW.
    public func isDue(at now: Date) -> Bool {
        switch status {
        case .pending: true
        case .failed: (nextAttemptAt ?? .distantPast) <= now
        default: false
        }
    }

    /// Record a failed attempt; a retryable one waits longer each time.
    public mutating func fail(_ message: String, retryable: Bool, at now: Date = Date()) {
        attempts += 1
        lastError = message
        status = retryable ? .failed : .refused
        nextAttemptAt = retryable ? now.addingTimeInterval(Take.retryDelay(attempt: attempts)) : nil
    }

    /// 10 s, 20 s, 40 s, ... up to 10 minutes.
    public static func retryDelay(attempt: Int) -> TimeInterval {
        min(10 * pow(2, Double(max(attempt - 1, 0))), 600)
    }
}

public extension Array where Element == Take {
    /// Write the recipe before the single change from recording to pending or
    /// refused. Until the atomic save succeeds, a restart sees a recording.
    @discardableResult
    mutating func finishRecording(
        _ id: UUID, durationS: Double, hasVoice: Bool, hold: String?,
        saveRecipe: () throws -> Void, save: ([Take]) throws -> Void
    ) -> String? {
        guard let index = firstIndex(where: { $0.id == id }), self[index].status == .recording
        else { return "The take is no longer recording." }
        var finished = self[index]
        finished.durationS = durationS
        finished.hasVoice = hasVoice
        finished.lastError = hold
        do {
            try saveRecipe()
        } catch {
            finished.lastError = hold ?? error.localizedDescription
        }
        finished.status = finished.lastError == nil ? .pending : .refused
        var records = self
        records[index] = finished
        do {
            try save(records)
        } catch {
            // The timer also reads the in-memory queue. Keep it closed on error.
            finished.status = .refused
            finished.lastError = finished.lastError ?? error.localizedDescription
        }
        self[index] = finished
        return finished.lastError
    }

    /// Only shorten the wait for uploads that already retry automatically.
    mutating func retryFailed(for owner: ScenesAccount.Owner) {
        for index in indices where self[index].owner == owner && self[index].status == .failed {
            queueUpload(at: index)
        }
    }

    /// Confirm the exact take shown in the dialog. An old take with no owner
    /// can only be claimed in its original project.
    mutating func confirmUpload(_ take: Take, for owner: ScenesAccount.Owner, project: String?) -> Bool {
        guard let index = firstIndex(of: take) else { return false }
        if let recordedBy = take.owner {
            guard recordedBy == owner, take.status == .refused else { return false }
        } else {
            guard take.projectID == project, take.isOutstanding else { return false }
            self[index].owner = owner
        }
        queueUpload(at: index)
        return true
    }

    private mutating func queueUpload(at index: Int) {
        self[index].status = .pending
        self[index].lastError = nil
        self[index].nextAttemptAt = nil
    }
}

/// The takes after a restart. An upload that ran starts again. A take that
/// was `recording` never finished: its file is kept for the person to send
/// or discard, never sent on its own.
public func recoverTakes(_ takes: [Take], fileExists: (Take) -> Bool) -> [Take] {
    takes.map { take in
        var take = take
        if take.status == .uploading { take.status = .pending }
        if take.status == .recording {
            if fileExists(take) {
                take.status = .refused
                take.lastError = "Stopped before its end."
            } else {
                take.status = .discarded
            }
        }
        if take.status == .refused || take.status == .failed, !fileExists(take) {
            take.lastError = "The file is missing."
            take.status = .refused
        }
        return take
    }
}
