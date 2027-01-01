import Foundation

/// A shot of the project with the count of its takes by status.
public struct ShotInfo: Sendable, Codable, Equatable {
    public let id: String
    public let code: String
    public let title: String
    public let beatLabel: String
    public let takes: [String: Int]

    public init(id: String, code: String, title: String, beatLabel: String, takes: [String: Int]) {
        self.id = id
        self.code = code
        self.title = title
        self.beatLabel = beatLabel
        self.takes = takes
    }

    enum CodingKeys: String, CodingKey {
        case id, code, title, takes
        case beatLabel = "beat_label"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        code = try values.decodeIfPresent(String.self, forKey: .code) ?? ""
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
        beatLabel = try values.decodeIfPresent(String.self, forKey: .beatLabel) ?? ""
        takes = try values.decodeIfPresent([String: Int].self, forKey: .takes) ?? [:]
    }
}

/// Whether a line still needs a take.
public enum LineState: Sendable, Equatable {
    case open
    /// A take of the shot waits for the owner's review.
    case inReview(shot: String)
    /// The owner approved a take of the shot.
    case approved(shot: String)

    public var isCovered: Bool { self != .open }

    public var shot: String? {
        switch self {
        case .open: nil
        case .inReview(let shot), .approved(let shot): shot
        }
    }

    /// Approved wins over in review, which wins over open.
    func merged(with other: LineState) -> LineState {
        switch (self, other) {
        case (.approved, _): self
        case (_, .approved): other
        case (.inReview, _): self
        default: other
        }
    }
}

/// The state of each line from the shots that cover it. A shot covers the
/// lines whose IDs its code, beat label, or title names, and the lines of a
/// range (`B2-L1–B2-L4`, `B2-L1 to B2-L4`).
public func lineStates(lines: [LinePlan], shots: [ShotInfo]) -> [LineState] {
    var states = [LineState](repeating: .open, count: lines.count)
    for shot in shots {
        let state: LineState
        if (shot.takes["approved"] ?? 0) > 0 {
            state = .approved(shot: shot.code)
        } else if (shot.takes["review"] ?? 0) > 0 {
            state = .inReview(shot: shot.code)
        } else {
            continue
        }
        for index in coveredLines(by: shot, lines: lines) {
            states[index] = states[index].merged(with: state)
        }
    }
    return states
}

private func coveredLines(by shot: ShotInfo, lines: [LinePlan]) -> Set<Int> {
    let text = "\(shot.code)\n\(shot.beatLabel)\n\(shot.title)"
    // Each line ID that the text names, at its place in the text.
    var found: [(range: Range<String.Index>, line: Int)] = []
    for line in lines {
        var start = text.startIndex
        while let range = text.range(of: line.code, options: [.caseInsensitive], range: start..<text.endIndex) {
            if isWholeID(range, in: text) { found.append((range, line.index)) }
            start = range.upperBound
        }
    }
    found.sort { $0.range.lowerBound < $1.range.lowerBound }
    var covered = Set(found.map(\.line))
    for (first, second) in zip(found, found.dropFirst()) {
        let between = text[first.range.upperBound..<second.range.lowerBound]
            .trimmingCharacters(in: .whitespaces).lowercased()
        if ["–", "—", "to", "..", "->", "→", "-"].contains(between), first.line < second.line {
            covered.formUnion(first.line...second.line)
        }
    }
    return covered
}

/// The match is not part of a longer ID: `B1-L1` is not in `B1-L10`.
private func isWholeID(_ range: Range<String.Index>, in text: String) -> Bool {
    let isIDCharacter = { (c: Character) in c.isLetter || c.isNumber || c == "_" }
    if range.lowerBound > text.startIndex {
        let before = text[text.index(before: range.lowerBound)]
        if isIDCharacter(before) { return false }
        if before == "-", range.lowerBound > text.index(after: text.startIndex),
           isIDCharacter(text[text.index(range.lowerBound, offsetBy: -2)])
        { return false }
    }
    if range.upperBound < text.endIndex {
        let after = text[range.upperBound]
        if isIDCharacter(after) { return false }
        let next = text.index(after: range.upperBound)
        if after == "-", next < text.endIndex, isIDCharacter(text[next]) { return false }
    }
    return true
}

extension LineState {
    /// The state of a line from BASE, the Scenes shots read at READAT, and
    /// TAKES, the takes of this Mac for the line. A take on its way to Scenes,
    /// or uploaded after that read, puts the line in review. Scenes decides
    /// for every take it held at READAT: a rejected take opens the line again.
    public func merged(with takes: [Take], code: String, readAt: Date?) -> LineState {
        if case .approved = self { return self }
        let waiting = takes.contains { take in
            switch take.status {
            case .pending, .uploading, .failed: true
            case .uploaded: readAt.map { (take.uploadedAt ?? .distantFuture) > $0 } ?? true
            case .recording, .refused, .discarded: false
            }
        }
        return waiting ? .inReview(shot: code) : self
    }
}
