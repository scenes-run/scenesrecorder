import Testing
@testable import ScenesRecorderCore

private let script = """
---
title: "Validation tour"
---

Notes for the voice: calm, close to the microphone.

## Morning check

### [8s] Open the queue
Say: Every morning, the agents leave new work for me.

Show: Open [Validation](https://studio.opendle.dev/validation).
Scroll slowly down the grid.

### [~1m 5s]
**Show:** Click **Review all**.
**Say:** Focus mode shows one item at a time.

## Approval

[1:30] Approve the take #
Press `A`.
```
[2s] not a cue
Say: not a field
```

"""

private struct Fields: Equatable {
    var label: String
    var durationS: Double
    var estimated = false
    var chapter: String?
    var say: String
    var show: String
}

private func fields(_ cue: ScriptCue) -> Fields {
    Fields(
        label: cue.label, durationS: cue.durationS, estimated: cue.estimated,
        chapter: cue.chapter, say: cue.say, show: cue.show
    )
}

private func cue(_ label: String) -> ScriptCue {
    ScriptCue(index: 0, chapter: nil, label: label, durationS: 1, estimated: false, startS: 0, say: "", show: "")
}

@Suite struct ParseRecordingScriptTests {
    @Test func readsLinesFieldsDurationsAndPlannedStarts() {
        let parsed = parseRecordingScript(script)
        #expect(parsed.title == "Validation tour")
        #expect(parsed.totalS == 8 + 65 + 90)
        #expect(parsed.hasFields)
        #expect(parsed.cues == [
            ScriptCue(
                index: 0, chapter: "Morning check", label: "Open the queue",
                durationS: 8, estimated: false, startS: 0,
                say: "Every morning, the agents leave new work for me.",
                show: "Open [Validation](https://studio.opendle.dev/validation).\nScroll slowly down the grid."
            ),
            ScriptCue(
                index: 1, chapter: "Morning check", label: "",
                durationS: 65, estimated: false, startS: 8,
                say: "Focus mode shows one item at a time.",
                show: "Click **Review all**."
            ),
            ScriptCue(
                index: 2, chapter: "Approval", label: "Approve the take",
                durationS: 90, estimated: false, startS: 73,
                say: "",
                show: "Press `A`.\n```\n[2s] not a cue\nSay: not a field\n```"
            ),
        ])
        #expect(parsed.cues.map(\.id) == [0, 1, 2])
    }

    @Test func takesFirstTopHeadingAsTitleWithoutFrontMatter() {
        let parsed = parseRecordingScript("# Tour\n\n[2.5 sec] Wave\n# Outro\n[3s]\nSay: Bye")
        #expect(parsed.title == "Tour")
        #expect(parsed.cues.map(\.chapter) == [nil, "Outro"])
        #expect(parsed.cues.map(\.durationS) == [2.5, 3])
    }

    @Test func readsCommonVariantsOfAgentWrittenLines() {
        let parsed = parseRecordingScript([
            "### 1. **[4s]** Open",
            "Show: Click it.",
            "#### Steps",
            "- one",
            "---",
            "[1:05]: https://example.com/ref",
            "### [2s] Close",
            "Say: Bye.",
            "",
            "***",
        ].joined(separator: "\n"))
        #expect(parsed.cues.map(fields) == [
            Fields(
                label: "Open", durationS: 4, chapter: nil, say: "",
                show: "Click it.\n#### Steps\n- one\n[1:05]: https://example.com/ref"
            ),
            Fields(label: "Close", durationS: 2, chapter: nil, say: "Bye.", show: ""),
        ])
    }

    @Test func readsScriptTableWithOrWithoutDurations() {
        let parsed = parseRecordingScript([
            "## Beat 1",
            "",
            "| Line ID | What to Say (Spoken) | What to Show on Screen |",
            "| :--- | :--- | :--- |",
            #"| **B1-L1** [4s] | Hello there. | Open [Home](/) and \| wait. |"#,
            "| **B1-L2** | One two three four five six. | Hold on `a|b`.<br>Then click. |",
            "",
            "| Step | Duration | Voice-over | On-screen action |",
            "|---|---|---|---|",
            "| Close | 0:12 | Bye. | Close the tab. |",
            "",
            "| Name | Value |",
            "|---|---|",
            "| Say | not a line |",
        ].joined(separator: "\n"))
        #expect(parsed.hasFields)
        #expect(parsed.cues.map(fields) == [
            Fields(
                label: "B1-L1", durationS: 4, chapter: "Beat 1",
                say: "Hello there.", show: "Open [Home](/) and | wait."
            ),
            Fields(
                label: "B1-L2", durationS: 2.5, estimated: true, chapter: "Beat 1",
                say: "One two three four five six.", show: "Hold on `a|b`.\nThen click."
            ),
            Fields(label: "Close", durationS: 12, chapter: "Beat 1", say: "Bye.", show: "Close the tab."),
        ])
    }

    @Test func normalizesLineEndings() {
        let parsed = parseRecordingScript("### [3s] Hi\r\nSay: Hello\r\nworld\rnow")
        #expect(parsed.cues.map(\.say) == ["Hello\nworld\nnow"])
    }

    @Test func keepsJavaScriptWhitespaceAndDotSemantics() {
        let parsed = parseRecordingScript("\u{FEFF}### [3s] Hi\nSay:\u{A0}one\u{0B}two\u{0C}three")
        #expect(parsed.cues.map(\.label) == ["Hi"])
        #expect(parsed.cues.map(\.say) == ["one\u{0B}two\u{0C}three"])
    }

    @Test func isRecordingScriptOnlyWithTimedLinesAndFields() {
        #expect(!hasRecordingCues("# Brief\n\nSay: hello"))
        #expect(!hasRecordingCues("[00:12.34] Hello\n[00:15.00] World"))
        #expect(hasRecordingCues("### [3s] Hi\nSay: Hello"))
    }
}

@Suite struct FormattingTests {
    @Test func plainTextDropsMarksAndLinks() {
        #expect(plainText("  **Open** [Home](/) and `A`\n_now_  ") == "Open Home and A now")
    }

    @Test(arguments: [
        (0.0, "0s"), (8.4, "8s"), (59.4, "59s"), (59.5, "1:00"), (65, "1:05"), (-3, "0s"),
    ])
    func formatsSpans(seconds: Double, expected: String) {
        #expect(formatSpan(seconds) == expected)
    }

    @Test(arguments: [(0.0, "0:00"), (9.9, "0:09"), (65, "1:05"), (600, "10:00"), (-1, "0:00")])
    func formatsClock(seconds: Double, expected: String) {
        #expect(formatClock(seconds) == expected)
    }
}

@Suite struct LineCodeTests {
    @Test(arguments: [
        ("**B1-L1** — The first question", "B1-L1"),
        ("L3: Intro", "L3"),
        ("S04 · Outro", "S04"),
        ("B2-L4 – Queue", "B2-L4"),
        ("B2-L4 - Queue", "B2-L4"),
        ("B1-L1—Hook", "B1-L1"),
        ("B7", "B7"),
    ])
    func findsTheID(label: String, expected: String) {
        #expect(lineCode(of: cue(label)) == expected)
    }

    @Test(arguments: [
        "Open the queue", "", "2.1 Setup", "Beat one", "B1/L1 Hook",
        String(repeating: "A1", count: 17),
    ])
    func findsNoID(label: String) {
        #expect(lineCode(of: cue(label)) == nil)
    }
}

@Suite struct SplitSentencesTests {
    @Test func splitsOnTerminators() {
        #expect(splitSentences("One. Two! Three? Four… Five") == ["One.", "Two!", "Three?", "Four…", "Five"])
    }

    @Test func keepsTerminatorRunsAndClosingMarks() {
        #expect(splitSentences("Really?! Wait... “Yes.” He left.) Done") == [
            "Really?!", "Wait...", "“Yes.”", "He left.)", "Done",
        ])
        #expect(splitSentences(#"She said "go." Then ’twas over.’ End"#) == [
            #"She said "go.""#, "Then ’twas over.’", "End",
        ])
    }

    @Test func keepsDecimalsAbbreviationsAndDomains() {
        #expect(splitSentences("It costs 2.5 credits, e.g. on popster.ai today. Dr. Who vs. Mr. X, etc. ok. I.e. fine.") == [
            "It costs 2.5 credits, e.g. on popster.ai today.",
            "Dr. Who vs. Mr. X, etc. ok.",
            "I.e. fine.",
        ])
    }

    @Test func readsMarkdown() {
        #expect(splitSentences("*\"What prompt did you type?\"*  **And** [then](/x).\n\nNext") == [
            "\"What prompt did you type?\"", "And then.", "Next",
        ])
    }

    @Test func givesOneSentenceWithoutTerminator() {
        #expect(splitSentences("  no end here  ") == ["no end here"])
        #expect(splitSentences("   ").isEmpty)
        #expect(splitSentences("").isEmpty)
    }
}
