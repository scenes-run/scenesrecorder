import Foundation

/// One recorded take of one line. The local file stays until Studio holds it.
public struct Take: Sendable, Codable, Identifiable, Equatable {
    public enum Status: String, Sendable, Codable {
        /// The file is being written.
        case recording
        /// On disk, waiting for its upload.
        case pending
        case uploading
        /// Studio holds the file: the SHA-256 matched.
        case uploaded
        /// The last upload failed; a later attempt can succeed.
        case failed
        /// Studio refused the upload; it needs a person.
        case refused
        /// The owner discarded the take before its upload.
        case discarded
    }

    public let id: UUID
    /// Absent on takes from versions without account pairing.
    public var owner: StudioAccount.Owner?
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
    /// The file has a microphone track; nil in the records of older builds.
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

    public func isDue(for account: StudioAccount.Owner, at now: Date) -> Bool {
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
