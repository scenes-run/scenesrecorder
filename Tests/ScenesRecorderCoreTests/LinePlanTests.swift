import Foundation
import Testing
@testable import ScenesRecorderCore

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

    @Test func heldRecordingNeverHasAnUploadableSnapshot() throws {
        let recording = take()
        var queue = [recording]
        var snapshots: [Data] = []
        queue.finishRecording(recording.id, durationS: 3, hasVoice: true, hold: "Window covered",
                              saveRecipe: {}, save: { snapshots.append(try JSONEncoder().encode($0)) })
        #expect(snapshots.count == 1)
        let saved = try JSONDecoder().decode([Take].self, from: #require(snapshots.first))
        let recovered = recoverTakes(saved) { _ in true }
        #expect(recovered[0].durationS == 3)
        #expect(recovered[0].hasVoice == true)
        #expect(recovered[0].lastError == "Window covered")
        #expect(!recovered[0].isDue(at: .distantFuture))

        // A normal stop that returns after a capture failure cannot release it.
        queue.finishRecording(recording.id, durationS: 4, hasVoice: false, hold: nil,
                              saveRecipe: {}, save: { snapshots.append(try JSONEncoder().encode($0)) })
        #expect(snapshots.count == 1)
        #expect(queue[0].status == .refused)
    }

    @Test func finishedRecordingNeedsBothSavesBeforeUpload() {
        let recording = take()
        var queue = [recording]
        var recipeSaved = false
        var disk = queue
        queue.finishRecording(recording.id, durationS: 2, hasVoice: false, hold: nil, saveRecipe: {
            recipeSaved = true
        }, save: {
            #expect(recipeSaved)
            disk = $0
        })
        #expect(queue[0].isDue(at: .now))
        #expect(recoverTakes(disk) { _ in true }[0].isDue(at: .now))
    }

    @Test(arguments: [false, true], [nil, "Window covered"] as [String?])
    func saveFailureKeepsTheRecordingLocal(recipeFails: Bool, hold: String?) {
        let recording = take()
        var queue = [recording]
        var disk = queue
        let problem = queue.finishRecording(recording.id, durationS: 1, hasVoice: true, hold: hold, saveRecipe: {
            if recipeFails { throw CocoaError(.fileWriteOutOfSpace) }
        }, save: {
            if hold != nil { #expect($0[0].status == .refused) }
            if !recipeFails { throw CocoaError(.fileWriteOutOfSpace) }
            disk = $0
        })
        #expect(problem != nil)
        if let hold { #expect(problem == hold) }
        #expect(queue[0].status == .refused)
        #expect(!queue[0].isDue(at: .distantFuture))
        #expect(!recoverTakes(disk) { _ in true }[0].isDue(at: .distantFuture))
    }

    @Test func bulkRetrySkipsHeldTakesAndOtherAccounts() {
        let owner = ScenesAccount.Owner(userID: "u", workspaceID: "w")
        let other = ScenesAccount.Owner(userID: "u", workspaceID: "other")
        var held = take()
        held.owner = owner
        var refused = take()
        refused.owner = owner
        refused.fail("Forbidden", retryable: false)
        var failed = take()
        failed.owner = owner
        failed.fail("Offline", retryable: true)
        var unrelated = take()
        unrelated.owner = other
        unrelated.fail("Offline", retryable: true)
        var queue = recoverTakes([held, refused, failed, unrelated]) { _ in true }
        let interrupted = queue[0]
        queue.retryFailed(for: owner)
        #expect(queue.filter { $0.isDue(at: .distantPast) }.map(\.id) == [failed.id])
        #expect(queue[0] == interrupted)
        #expect(queue[1] == refused)
        #expect(queue[3] == unrelated)
        let wrongWorkspace = queue.confirmUpload(interrupted, for: other, project: "p")
        #expect(!wrongWorkspace)
        let confirmed = queue.confirmUpload(interrupted, for: owner, project: nil)
        #expect(confirmed)
        #expect(queue[0].isDue(for: owner, at: .now))
        #expect(queue[0].lastError == nil)
        #expect(queue[1] == refused)
        let stale = queue.confirmUpload(interrupted, for: owner, project: "p")
        #expect(!stale)
    }

    @Test func unpairedTakeNeedsConfirmationInItsOriginalProject() {
        let owner = ScenesAccount.Owner(userID: "u", workspaceID: "w")
        var queue = recoverTakes([take()]) { _ in true }
        let held = queue[0]
        queue.retryFailed(for: owner)
        let wrongProject = queue.confirmUpload(held, for: owner, project: "other")
        #expect(!wrongProject)
        #expect(queue[0] == held)
        let confirmed = queue.confirmUpload(held, for: owner, project: "p")
        #expect(confirmed)
        #expect(queue[0].isDue(for: owner, at: .now))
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
