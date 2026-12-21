import Foundation
import Testing
@testable import StudioRecorderCore

private let tableScript = """
| Line ID | Duration | What to Say (Spoken) | What to Show on Screen |
| :--- | :--- | :--- | :--- |
| **B1-L1** — The first question | 7.5s | When people ask. They wonder. | Open the home page. |
| **B1-L2** — The myth | 11.5s | And honestly. | Show the queue. |
| **B1-L3** — No voice yet | 6s | One. Two three. | Scroll. |
"""

private func clip(_ line: String, _ n: Int, start: Double, duration: Double) -> VoiceClip {
    VoiceClip(
        id: "\(line)-\(n)", lineID: line, label: "\(line)-S\(n)", text: "Sentence \(n) of \(line).",
        startS: start, durationS: duration, mediaID: "m-\(line)-\(n)")
}

@Suite struct LinePlanTests {
    @Test func voiceClipsTimeTheLines() {
        let clips = [
            clip("B1-L1", 1, start: 0.4, duration: 3),
            clip("B1-L1", 2, start: 4.0, duration: 2.56),
            clip("B1-L2", 1, start: 7.21, duration: 3.12),
        ]
        let lines = buildLinePlans(script: parseRecordingScript(tableScript), clips: clips)
        #expect(lines.map(\.code) == ["B1-L1", "B1-L2", "B1-L3"])
        #expect(lines[0].title == "The first question")

        let first = lines[0]
        #expect(first.timedByVoice)
        #expect(first.timelineStartS == 0.4)
        #expect(first.sentences.map(\.startS) == [0, 3.6])
        #expect(abs(first.minimumS - 6.16) < 1e-9)
        // The slot runs up to the next line when the pause is short.
        #expect(abs(first.plannedS - 6.81) < 1e-9)

        // The last voiced line has no next voiced line: its slot is its voice.
        #expect(abs(lines[1].plannedS - 3.12) < 1e-9)
    }

    @Test func linesWithoutVoiceUseTheScriptDuration() {
        let lines = buildLinePlans(script: parseRecordingScript(tableScript), clips: [])
        let line = lines[2]
        #expect(!line.timedByVoice)
        #expect(line.minimumS == 6)
        #expect(line.plannedS == 6)
        #expect(line.sentences.map(\.text) == ["One.", "Two three."])
        #expect(abs((line.sentences.last?.endS ?? 0) - 6) < 1e-9)
    }

    @Test func longPauseIsNotPartOfTheSlot() {
        let clips = [clip("B1-L1", 1, start: 0, duration: 2), clip("B1-L2", 1, start: 10, duration: 2)]
        let lines = buildLinePlans(script: parseRecordingScript(tableScript), clips: clips)
        #expect(lines[0].plannedS == 2)
    }

    @Test func linesWithoutIDGetNumberedCodes() {
        let script = """
        ### [8s] Open the queue
        Say: Every morning. I check.
        Show: Open it.

        ### [5s] Focus mode
        Say: One at a time.
        """
        let lines = buildLinePlans(script: parseRecordingScript(script), clips: [])
        #expect(lines.map(\.code) == ["L01", "L02"])
        #expect(lines[0].title == "Open the queue")
    }

    @Test func cursorFollowsTheVoice() {
        let line = buildLinePlans(
            script: parseRecordingScript(tableScript),
            clips: [clip("B1-L1", 1, start: 1, duration: 2), clip("B1-L1", 2, start: 4, duration: 2)]
        )[0]
        let length = line.sentences[0].text.count

        #expect(line.position(at: 0) == ReadingPosition(sentence: 0, characters: 0, pausing: false))
        let middle = line.position(at: 1)
        #expect(middle.sentence == 0 && !middle.pausing)
        #expect(abs(middle.characters - length / 2) <= 1)
        // Between two sentences the cursor waits at the end of the first.
        #expect(line.position(at: 2.5) == ReadingPosition(sentence: 0, characters: length, pausing: true))
        #expect(line.position(at: 3.0).sentence == 1)
        #expect(line.position(at: 99).pausing)
    }
}

@Suite struct TakeTests {
    private func take() -> Take {
        let line = buildLinePlans(script: parseRecordingScript(tableScript), clips: [])[0]
        return Take(projectID: "p", projectSlug: "p", scriptRevisionID: "s", line: line, takeNumber: 1, fileName: "f.mp4")
    }

    @Test func retryableFailureWaitsLongerEachTime() {
        var value = take()
        value.status = .uploading
        let now = Date(timeIntervalSince1970: 0)
        value.fail("offline", retryable: true, at: now)
        #expect(value.status == .failed)
        #expect(!value.isDue(at: now))
        #expect(value.isDue(at: now.addingTimeInterval(10)))
        value.fail("offline", retryable: true, at: now)
        #expect(!value.isDue(at: now.addingTimeInterval(10)))
        #expect(Take.retryDelay(attempt: 20) == 600)
    }

    @Test func refusedTakeWaitsForAPerson() {
        var value = take()
        value.fail("422", retryable: false)
        #expect(value.status == .refused)
        #expect(!value.isDue(at: .distantFuture))
        #expect(value.isOutstanding)
    }

    @Test func recoveryNeverLosesAFile() {
        var recording = take()
        var uploading = take()
        uploading.status = .uploading
        var lost = take()
        lost.status = .recording
        recording.status = .recording
        let recovered = recoverTakes([recording, uploading, lost]) { $0.id != lost.id }
        #expect(recovered[0].status == .refused)
        #expect(recovered[0].lastError != nil)
        #expect(recovered[1].status == .pending)
        #expect(recovered[2].status == .discarded)
    }
}
