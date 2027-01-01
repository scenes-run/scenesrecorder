import Foundation

/// One voice-over clip of the Scenes timeline (`audio_clips`, track `voiceover`).
public struct VoiceClip: Sendable, Codable, Equatable {
    public let id: String
    public let lineID: String?
    public let label: String
    public let text: String
    public let startS: Double
    public let durationS: Double
    public let mediaID: String?

    public init(
        id: String, lineID: String?, label: String, text: String,
        startS: Double, durationS: Double, mediaID: String?
    ) {
        self.id = id
        self.lineID = lineID
        self.label = label
        self.text = text
        self.startS = startS
        self.durationS = durationS
        self.mediaID = mediaID
    }

    public var endS: Double { startS + durationS }

    enum CodingKeys: String, CodingKey {
        case id, label, text
        case lineID = "line_id"
        case startS = "start_s"
        case durationS = "duration_s"
        case mediaID = "media_id"
    }
}

/// One sentence of a line, timed from the start of the line.
public struct Sentence: Sendable, Equatable {
    public let text: String
    public let startS: Double
    public let durationS: Double
    /// The voice-over clip of this sentence, when the timeline has one.
    public let mediaID: String?

    public var endS: Double { startS + durationS }

    public init(text: String, startS: Double, durationS: Double, mediaID: String?) {
        self.text = text
        self.startS = startS
        self.durationS = durationS
        self.mediaID = mediaID
    }
}

/// One line of the script as the recorder plays it: one take, one shot.
public struct LinePlan: Sendable, Equatable, Identifiable {
    public let index: Int
    /// Shot code in Scenes: the line ID of the script (`B1-L3`), else `L03`.
    public let code: String
    public let title: String
    public let chapter: String?
    public let show: String
    public let say: String
    public let sentences: [Sentence]
    /// The spoken span: a take is never shorter.
    public let minimumS: Double
    /// The slot of the line on the timeline, up to the next line.
    public let plannedS: Double
    /// Start of the line on the project timeline.
    public let timelineStartS: Double
    /// The sentence times come from voice-over clips, not from an estimate.
    public let timedByVoice: Bool

    public var id: Int { index }
}

/// The longest pause between two lines that still counts as part of a slot.
private let maxLineGapS = 3.0

/// Build the lines of SCRIPT, timed by the voice-over CLIPS of the timeline
/// when a clip names the line ID, else by the script durations.
public func buildLinePlans(script: RecordingScript, clips: [VoiceClip]) -> [LinePlan] {
    var byLine: [String: [VoiceClip]] = [:]
    for clip in clips {
        guard let line = clip.lineID?.lowercased(), !line.isEmpty else { continue }
        byLine[line, default: []].append(clip)
    }
    for key in byLine.keys {
        byLine[key]?.sort { $0.startS < $1.startS }
    }

    var usedCodes = Set<String>()
    let drafts = script.cues.map { cue -> (cue: ScriptCue, code: String, clips: [VoiceClip]) in
        var code = lineCode(of: cue) ?? String(format: "L%02d", cue.index + 1)
        if usedCodes.contains(code.lowercased()) {
            code = String(format: "L%02d", cue.index + 1)
        }
        usedCodes.insert(code.lowercased())
        return (cue, code, byLine[code.lowercased()] ?? [])
    }

    return drafts.enumerated().map { position, draft in
        let cue = draft.cue
        let title = lineTitle(cue: cue, code: draft.code)
        if let first = draft.clips.first, let last = draft.clips.max(by: { $0.endS < $1.endS }) {
            let start = first.startS
            let sentences = draft.clips.map {
                Sentence(
                    text: $0.text.isEmpty ? $0.label : $0.text,
                    startS: $0.startS - start,
                    durationS: $0.durationS,
                    mediaID: $0.mediaID
                )
            }
            let minimum = last.endS - start
            var planned = minimum
            if let nextStart = drafts.dropFirst(position + 1).lazy
                .compactMap({ $0.clips.first?.startS }).first,
                nextStart - start >= minimum, nextStart - start <= minimum + maxLineGapS
            {
                planned = nextStart - start
            }
            return LinePlan(
                index: cue.index, code: draft.code, title: title, chapter: cue.chapter,
                show: cue.show, say: cue.say, sentences: sentences,
                minimumS: minimum, plannedS: planned, timelineStartS: start,
                timedByVoice: true
            )
        }
        return LinePlan(
            index: cue.index, code: draft.code, title: title, chapter: cue.chapter,
            show: cue.show, say: cue.say,
            sentences: estimatedSentences(say: cue.say, durationS: cue.durationS),
            minimumS: cue.durationS, plannedS: cue.durationS, timelineStartS: cue.startS,
            timedByVoice: false
        )
    }
}

/// The label of the cue without its line ID and separator.
private func lineTitle(cue: ScriptCue, code: String) -> String {
    var label = plainText(cue.label)
    if label.lowercased().hasPrefix(code.lowercased()) {
        label = String(label.dropFirst(code.count))
        label = label.trimmingCharacters(in: CharacterSet(charactersIn: " —–-:·").union(.whitespaces))
    }
    return label
}

/// Sentences of SAY spread over DURATION in proportion to their length.
private func estimatedSentences(say: String, durationS: Double) -> [Sentence] {
    let parts = splitSentences(say)
    guard !parts.isEmpty else { return [] }
    let weights = parts.map { Double(max($0.count, 1)) }
    let total = weights.reduce(0, +)
    var start = 0.0
    return zip(parts, weights).map { text, weight in
        let duration = durationS * weight / total
        defer { start += duration }
        return Sentence(text: text, startS: start, durationS: duration, mediaID: nil)
    }
}

/// Where the voice is at a time of the take.
public struct ReadingPosition: Sendable, Equatable {
    /// The sentence being read, or the last one read during a pause.
    public let sentence: Int
    /// Characters of that sentence already read.
    public let characters: Int
    /// The voice is between two sentences (or before the first).
    public let pausing: Bool
}

extension LinePlan {
    /// The reading position at ELAPSED seconds from the start of the take.
    /// Inside a sentence the cursor moves at a steady rate of characters.
    public func position(at elapsed: Double) -> ReadingPosition {
        guard let first = sentences.first, elapsed >= first.startS else {
            return ReadingPosition(sentence: 0, characters: 0, pausing: true)
        }
        let index = sentences.lastIndex { elapsed >= $0.startS } ?? 0
        let sentence = sentences[index]
        let count = sentence.text.count
        if elapsed >= sentence.endS {
            return ReadingPosition(sentence: index, characters: count, pausing: true)
        }
        let progress = sentence.durationS > 0 ? (elapsed - sentence.startS) / sentence.durationS : 1
        return ReadingPosition(
            sentence: index,
            characters: min(count, Int((progress * Double(count)).rounded())),
            pausing: false
        )
    }
}
