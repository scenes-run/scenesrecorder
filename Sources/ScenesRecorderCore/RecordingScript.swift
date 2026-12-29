import Foundation

// Recording scripts (studio `docs/recording-script.md`): Markdown in which each
// line of the recording starts with a duration tag, for example
// `### [8s] Open the queue`, followed by `Say:` (the voice-over, made later
// with voice generation) and `Show:` (what the presenter does on the screen);
// or a table with a say column and a show column, one row for each line.
//
// Port of studio `web/src/prompter/recordingScript.ts`. The patterns are the
// TypeScript ones; `JSRegex` gives them JavaScript semantics on ICU.

public struct ScriptCue: Sendable, Equatable, Identifiable {
    /// Zero-based position in the script.
    public let index: Int
    /// The `##` heading above the line, if any.
    public let chapter: String?
    /// The text after the duration tag.
    public let label: String
    /// The approximate spoken duration, in seconds.
    public let durationS: Double
    /// The script gives no duration: it comes from the words of `say`.
    public let estimated: Bool
    /// The planned start, in seconds from the start of the script.
    public let startS: Double
    /// The voice-over text (Markdown).
    public let say: String
    /// What to do and show on the screen (Markdown).
    public let show: String

    public var id: Int { index }

    public init(
        index: Int, chapter: String?, label: String, durationS: Double,
        estimated: Bool, startS: Double, say: String, show: String
    ) {
        self.index = index
        self.chapter = chapter
        self.label = label
        self.durationS = durationS
        self.estimated = estimated
        self.startS = startS
        self.say = say
        self.show = show
    }
}

public struct RecordingScript: Sendable, Equatable {
    public let title: String?
    public let cues: [ScriptCue]
    public let totalS: Double
    /// Whether a line has a `Say:` or `Show:` field (timed lyrics have none).
    public let hasFields: Bool

    public init(title: String?, cues: [ScriptCue], totalS: Double, hasFields: Bool) {
        self.title = title
        self.cues = cues
        self.totalS = totalS
        self.hasFields = hasFields
    }
}

// MARK: - Patterns

private let duration =
    #"(?:(\d+(?:\.\d+)?)\s*s(?:ec(?:onds?)?)?|(\d+)\s*m(?:in)?\s*(?:(\d+(?:\.\d+)?)\s*s)?|(\d+):(\d{1,2}(?:\.\d+)?))"#
private let cueRE = JSRegex(
    #"^\s{0,3}(?:#{1,6}\s+)?(?:\d+[.)]\s+)?(?:\*\*|__)?\[\s*~?\s*"# + duration
        + #"\s*\](?!:)(?:\*\*|__)?\s*(.*?)(?:\s+#+)?\s*$"#,
    ignoreCase: true
)
private let headingRE = JSRegex(#"^\s{0,3}(#{1,6})\s+(.+?)(?:\s+#+)?\s*$"#)
private let fieldRE = JSRegex(
    #"^\s*(?:[-*]\s+)?(?:\*\*|__)?(say|show)(?:\*\*|__)?\s*:\s*(?:\*\*|__)?\s?(.*)$"#,
    ignoreCase: true
)
private let frontTitleRE = JSRegex(#"^title:\s*(.+?)\s*$"#, ignoreCase: true)
/// A thematic break: agents put one between lines; it is not text.
private let breakRE = JSRegex(#"^\s{0,3}([-*_])(?:\s*\1){2,}\s*$"#)
private let fenceRE = JSRegex(#"^\s*(`{3,}|~{3,})"#)
private let tableRowRE = JSRegex(#"^\s{0,3}\|"#)
private let tableDelimiterRE = JSRegex(#"^\s{0,3}\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?\s*$"#)
private let durationCellRE = JSRegex(#"^\s*~?\s*"# + duration + #"\s*$"#, ignoreCase: true)
private let bareSecondsRE = JSRegex(#"^\s*~?\s*\d+(?:\.\d+)?\s*$"#)
private let tagRE = JSRegex(#"\[\s*~?\s*"# + duration + #"\s*\](?!:)"#, ignoreCase: true)
/// Columns of a script table, found from the words of their header.
private let sayHeaderRE = JSRegex(
    #"\b(?:say|said|spoken|speech|voice|vo|narration|dialogue)\b"#, ignoreCase: true)
private let showHeaderRE = JSRegex(
    #"\b(?:show|shown|screen|on-screen|action|actions|do|visual|visuals)\b"#, ignoreCase: true)
private let durationHeaderRE = JSRegex(
    #"\b(?:duration|time|length|secs?|seconds|timing)\b|⏱"#, ignoreCase: true)
private let labelHeaderRE = JSRegex(#"\b(?:id|line|beat|step|shot|label|cue)\b|^#$"#, ignoreCase: true)
private let linkRE = JSRegex(#"\[([^\]]*)\]\([^)]*\)"#)
private let marksRE = JSRegex(#"[*_`]+"#)
private let spacesRE = JSRegex(#"\s+"#)
private let trimRE = JSRegex(#"^\s+|\s+$"#)
private let breakTagRE = JSRegex(#"<br\s*\/?>"#, ignoreCase: true)
private let quotedRE = JSRegex(#"^(["'])(.*)\1$"#)
private let blankLinesRE = JSRegex(#"\n{3,}"#)
private let newlineRE = JSRegex(#"\r\n?"#)
private let tildeSpaceRE = JSRegex(#"[~\s]"#)

/// The measured rate of the voice (`story-and-script/references/film-clock.md`).
private let wordsPerS = 2.7

// MARK: - Parser

private func tagSeconds(_ match: JSRegex.Match) -> Double {
    if let seconds = match[1] { return Double(seconds) ?? 0 }
    if let minutes = match[2] {
        return (Double(minutes) ?? 0) * 60 + (match[3].flatMap(Double.init) ?? 0)
    }
    return (match[4].flatMap(Double.init) ?? 0) * 60 + (match[5].flatMap(Double.init) ?? 0)
}

/// A bare number in a duration column is seconds.
private func cellSeconds(_ cell: String) -> Double? {
    let plain = plainText(cell)
    if let match = durationCellRE.firstMatch(in: plain) { return tagSeconds(match) }
    return bareSecondsRE.test(plain) ? Double(tildeSpaceRE.replace(plain, with: "")) : nil
}

/// Seconds to speak TEXT, to the next half second.
private func spokenSeconds(_ text: String) -> Double {
    let words = jsWords(plainText(text)).count
    return max(1, (Double(words) / wordsPerS * 2).rounded(.up) / 2)
}

/// Markdown inline text without its emphasis and code marks.
public func plainText(_ markdown: String) -> String {
    let unlinked = linkRE.replace(markdown, with: "$1")
    return jsTrim(spacesRE.replace(marksRE.replace(unlinked, with: ""), with: " "))
}

/// The cells of a table row; `\|` and pipes in code spans stay in a cell.
private func tableCells(_ line: String) -> [String] {
    var cells: [String] = []
    var cell = String.UnicodeScalarView()
    var code = 0
    var row = Array(jsTrim(line).unicodeScalars)
    if row.first == "|" { row.removeFirst() }
    var i = 0
    while i < row.count {
        let ch = row[i]
        if ch == "\\", i + 1 < row.count, row[i + 1] == "|" {
            cell.append("|")
            i += 1
        } else if ch == "`" {
            var run = 1
            while i + run < row.count, row[i + run] == "`" { run += 1 }
            code = code == 0 ? run : code == run ? 0 : code
            cell.append(contentsOf: row[i..<(i + run)])
            i += run - 1
        } else if ch == "|", code == 0 {
            cells.append(jsTrim(String(cell)))
            cell = String.UnicodeScalarView()
        } else {
            cell.append(ch)
        }
        i += 1
    }
    let last = jsTrim(String(cell))
    if !last.isEmpty { cells.append(last) }
    return cells
}

private func cellText(_ cell: String) -> String {
    jsTrim(breakTagRE.replace(cell, with: "\n"))
}

private struct TableColumns {
    let say: Int
    let show: Int
    let duration: Int
    let label: Int
}

/// The columns of a script table, or nil for another table.
private func scriptColumns(_ header: [String]) -> TableColumns? {
    func find(_ re: JSRegex, skip: [Int] = []) -> Int {
        header.indices.first { !skip.contains($0) && re.test(plainText(header[$0])) } ?? -1
    }
    let say = find(sayHeaderRE)
    let show = find(showHeaderRE, skip: [say])
    if say < 0 || show < 0 { return nil }
    let duration = find(durationHeaderRE, skip: [say, show])
    return TableColumns(
        say: say, show: show, duration: duration,
        label: find(labelHeaderRE, skip: [say, show, duration])
    )
}

private func unquote(_ value: String) -> String {
    quotedRE.replace(value, with: "$2")
}

private func tidy(_ lines: [String]) -> String {
    jsTrim(blankLinesRE.replace(lines.joined(separator: "\n"), with: "\n\n"))
}

private struct DraftCue {
    enum Field { case say, show }

    let chapter: String?
    let label: String
    /// Nil: estimate it from the words of `say`.
    let durationS: Double?
    var say: [String] = []
    var show: [String] = []
    var field: Field = .show

    mutating func append(_ text: String) {
        switch field {
        case .say: say.append(text)
        case .show: show.append(text)
        }
    }
}

/// Read a recording script. A text without duration tags gives no cues.
public func parseRecordingScript(_ text: String) -> RecordingScript {
    let lines = newlineRE.replace(text, with: "\n").components(separatedBy: "\n")
    var title: String?
    var chapter: String?
    var drafts: [DraftCue] = []
    var current: Int?
    var fence: String?
    var hasFields = false
    var i = 0

    if let first = lines.first, jsTrim(first) == "---",
        let end = lines.indices.dropFirst().first(where: { jsTrim(lines[$0]) == "---" })
    {
        for line in lines[1..<end] {
            if let value = frontTitleRE.firstMatch(in: line)?[1], !value.isEmpty {
                title = unquote(value)
            }
        }
        i = end + 1
    }

    while i < lines.count {
        let line = lines[i]
        i += 1
        let mark = fenceRE.firstMatch(in: line)?[1]
        if let mark {
            if let open = fence {
                if mark.hasPrefix(open) { fence = nil }
            } else {
                fence = mark
            }
        }
        if fence == nil, mark == nil {
            if let cue = cueRE.firstMatch(in: line) {
                drafts.append(DraftCue(chapter: chapter, label: cue[6] ?? "", durationS: tagSeconds(cue)))
                current = drafts.count - 1
                continue
            }
            if tableRowRE.test(line), i < lines.count, tableDelimiterRE.test(lines[i]),
                let columns = scriptColumns(tableCells(line))
            {
                hasFields = true
                current = nil
                i += 1
                while i < lines.count, tableRowRE.test(lines[i]) {
                    drafts.append(tableCue(tableCells(lines[i]), columns, chapter))
                    i += 1
                }
                continue
            }
            if breakRE.test(line) { continue }
            // `#` and `##` give the title and the chapters. A deeper heading
            // without a tag is text of the line above it, or else a chapter.
            if let heading = headingRE.firstMatch(in: line),
                let level = heading[1]?.count, let name = heading[2], !name.isEmpty,
                level <= 2 || current == nil
            {
                if level == 1, title == nil, drafts.isEmpty {
                    title = plainText(name)
                } else {
                    chapter = plainText(name)
                }
                current = nil
                continue
            }
            if let index = current, let field = fieldRE.firstMatch(in: line), let name = field[1] {
                hasFields = true
                drafts[index].field = name.lowercased() == "say" ? .say : .show
                drafts[index].append(field[2] ?? "")
                continue
            }
        }
        if let index = current { drafts[index].append(line) }
    }

    var startS = 0.0
    var cues: [ScriptCue] = []
    for (index, draft) in drafts.enumerated() {
        let say = tidy(draft.say)
        let durationS = draft.durationS ?? spokenSeconds(say)
        cues.append(ScriptCue(
            index: index, chapter: draft.chapter, label: draft.label,
            durationS: durationS, estimated: draft.durationS == nil,
            startS: startS, say: say, show: tidy(draft.show)
        ))
        startS += durationS
    }
    return RecordingScript(title: title, cues: cues, totalS: startS, hasFields: hasFields)
}

/// One table row: its duration comes from the duration column, else from a
/// duration tag in any cell (the tag leaves the text), else from its words.
private func tableCue(_ cells: [String], _ columns: TableColumns, _ chapter: String?) -> DraftCue {
    func cell(_ column: Int) -> String { cells.indices.contains(column) ? cells[column] : "" }
    var durationS = columns.duration >= 0 ? cellSeconds(cell(columns.duration)) : nil
    func take(_ column: Int) -> String {
        var text = cellText(cell(column))
        if let tag = tagRE.firstMatch(in: text), let tagText = tag[0] {
            durationS = durationS ?? tagSeconds(tag)
            // As `String.replace(string, "")` in JavaScript: the first occurrence of the text.
            if let range = text.range(of: tagText, options: .literal) {
                text.removeSubrange(range)
            }
            text = jsTrim(text)
        }
        return text
    }
    let label = columns.label >= 0 ? plainText(take(columns.label)) : ""
    let say = take(columns.say)
    let show = take(columns.show)
    return DraftCue(chapter: chapter, label: label, durationS: durationS, say: [say], show: [show])
}

/// Whether TEXT is a recording script: timed lines with their fields.
public func hasRecordingCues(_ text: String) -> Bool {
    let script = parseRecordingScript(text)
    return script.hasFields && !script.cues.isEmpty
}

/// `8s` under a minute, else `1:05`.
public func formatSpan(_ seconds: Double) -> String {
    let whole = max(0, seconds.isFinite ? seconds.rounded(.toNearestOrAwayFromZero) : 0)
    if whole < 60 { return "\(Int(whole))s" }
    return formatClock(whole)
}

/// `m:ss`.
public func formatClock(_ seconds: Double) -> String {
    let whole = Int(max(0, seconds.isFinite ? seconds.rounded(.down) : 0))
    let rest = whole % 60
    return "\(whole / 60):\(rest < 10 ? "0" : "")\(rest)"
}

// MARK: - Line helpers

private let lineCodeRE = JSRegex(#"^([A-Za-z0-9_-]+)(?=$|\s|[—–:·])"#)

/// The line ID at the start of the label (`B1-L1`, `L3`, `S04`), if it has one.
public func lineCode(of cue: ScriptCue) -> String? {
    guard let code = lineCodeRE.firstMatch(in: plainText(cue.label))?[1],
        code.count <= 32, code.contains(where: \.isASCIIDigit)
    else { return nil }
    return code
}

/// A terminator run, the closing marks after it, and the whitespace that ends the sentence.
private let sentenceEndRE = JSRegex(#"([.!?…]+)["”’)*]*(?=\s)"#)
private let lastWordRE = JSRegex(#"[A-Za-z.]+$"#)
private let abbreviations: Set<String> = [
    "e.g", "i.e", "vs", "etc", "cf", "approx", "mr", "mrs", "ms", "dr", "prof", "st",
]

/// The sentences of Markdown TEXT, as plain text.
public func splitSentences(_ text: String) -> [String] {
    let plain = plainText(text) as NSString
    var sentences: [String] = []
    var start = 0
    for end in sentenceEndRE.matches(in: plain as String) {
        if plain.substring(with: end.range(at: 1)) == "." {
            let before = plain.substring(with: NSRange(location: start, length: end.range.location - start))
            if let word = lastWordRE.firstMatch(in: before)?[0], abbreviations.contains(word.lowercased()) {
                continue
            }
        }
        let stop = end.range.location + end.range.length
        sentences.append(plain.substring(with: NSRange(location: start, length: stop - start)))
        start = stop
    }
    sentences.append(plain.substring(from: start))
    return sentences.map(jsTrim).filter { !$0.isEmpty }
}

// MARK: - JavaScript string semantics

/// `String.prototype.trim()`.
private func jsTrim(_ text: String) -> String {
    trimRE.replace(text, with: "")
}

/// `text.split(/\s+/).filter(Boolean)`.
private func jsWords(_ text: String) -> [String] {
    spacesRE.replace(text, with: " ").components(separatedBy: " ").filter { !$0.isEmpty }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

/// A JavaScript (non-Unicode mode) regular expression on ICU: `\s`, `\d`,
/// `\b` and `.` keep their JavaScript sets, and `$` is the end of the input
/// only (ICU's `$` also matches before a final line terminator).
private struct JSRegex: @unchecked Sendable {
    struct Match {
        let text: NSString
        let result: NSTextCheckingResult

        /// The capture group, or nil when it did not take part in the match.
        subscript(group: Int) -> String? {
            let range = result.range(at: group)
            return range.location == NSNotFound ? nil : text.substring(with: range)
        }
    }

    private let regex: NSRegularExpression

    init(_ pattern: String, ignoreCase: Bool = false) {
        // A pattern is a constant of this file: an invalid one is a programming error.
        regex = try! NSRegularExpression(
            pattern: Self.translate(pattern),
            options: ignoreCase ? [.caseInsensitive] : []
        )
    }

    func firstMatch(in text: String) -> Match? {
        let string = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: string.length))
            .map { Match(text: string, result: $0) }
    }

    func matches(in text: String) -> [NSTextCheckingResult] {
        regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    func test(_ text: String) -> Bool { firstMatch(in: text) != nil }

    /// All the matches replaced with TEMPLATE (`$1` is a group).
    func replace(_ text: String, with template: String) -> String {
        regex.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: template
        )
    }

    private static let space =
        #"\t\n\x{0B}\f\r \x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}"#
    private static let word = "A-Za-z0-9_"
    private static let boundary =
        "(?:(?<=[\(word)])(?![\(word)])|(?<![\(word)])(?=[\(word)]))"

    private static func translate(_ pattern: String) -> String {
        var out = ""
        var inClass = false
        var chars = pattern.makeIterator()
        while let ch = chars.next() {
            switch ch {
            case "\\":
                guard let next = chars.next() else { out.append(ch); break }
                switch next {
                case "s": out += inClass ? space : "[\(space)]"
                case "d": out += inClass ? "0-9" : "[0-9]"
                case "b" where !inClass: out += boundary
                default: out += "\\\(next)"
                }
            case "[" where !inClass:
                inClass = true
                out.append(ch)
            case "]" where inClass:
                inClass = false
                out.append(ch)
            case "$" where !inClass:
                out += #"\z"#
            case "." where !inClass:
                out += #"[^\n\r\x{2028}\x{2029}]"#
            default:
                out.append(ch)
            }
        }
        return out
    }
}
