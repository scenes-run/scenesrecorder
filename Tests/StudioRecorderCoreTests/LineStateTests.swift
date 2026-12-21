import Foundation
import Testing
@testable import StudioRecorderCore

private func lines(_ codes: [String]) -> [LinePlan] {
    let script = codes.map { "### [4s] \($0) — Title\nSay: Words.\nShow: Something." }.joined(separator: "\n\n")
    return buildLinePlans(script: parseRecordingScript(script), clips: [])
}

private func shot(_ code: String, beat: String = "", title: String = "", _ takes: [String: Int]) -> ShotInfo {
    ShotInfo(id: code, code: code, title: title, beatLabel: beat, takes: takes)
}

@Suite struct LineStateTests {
    let plan = lines(["B1-L1", "B1-L2", "B1-L3", "B1-L10", "B2-L1"])

    @Test func shotNamesItsLines() {
        let states = lineStates(lines: plan, shots: [
            shot("S01", beat: "B1-L1 + B1-L2", title: "Hook Montage (B1-L1 + B1-L2)", ["approved": 1, "rejected": 2]),
        ])
        #expect(states == [.approved(shot: "S01"), .approved(shot: "S01"), .open, .open, .open])
    }

    @Test func idIsNeverPartOfALongerID() {
        let states = lineStates(lines: plan, shots: [shot("B1-L10", ["review": 1])])
        #expect(states == [.open, .open, .open, .inReview(shot: "B1-L10"), .open])
    }

    @Test func rangeCoversTheLinesBetween() {
        let states = lineStates(lines: plan, shots: [shot("S02", beat: "B1-L2–B2-L1", ["review": 1])])
        #expect(states.map(\.isCovered) == [false, true, true, true, true])
    }

    @Test func approvedWinsAndRejectedOrDraftTakesCoverNothing() {
        let states = lineStates(lines: plan, shots: [
            shot("B1-L3", ["review": 1]),
            shot("S09", beat: "B1-L3", ["approved": 1]),
            shot("B2-L1", ["rejected": 3, "draft": 1]),
        ])
        #expect(states[2] == .approved(shot: "S09"))
        #expect(states[4] == .open)
    }

    @Test func studioDecidesForTheTakesItHeld() {
        let read = Date(timeIntervalSince1970: 1000)
        var take = Take(projectID: "p", projectSlug: "p", scriptRevisionID: nil, line: plan[4], takeNumber: 1, fileName: "f.mp4")
        take.status = .uploaded
        take.uploadedAt = read.addingTimeInterval(-60)
        // Rejected in Studio after the upload: open again.
        #expect(LineState.open.merged(with: [take], code: "B2-L1", readAt: read) == .open)
        // Uploaded after the last read: in review until the next one.
        take.uploadedAt = read.addingTimeInterval(60)
        #expect(LineState.open.merged(with: [take], code: "B2-L1", readAt: read) == .inReview(shot: "B2-L1"))
        take.status = .pending
        #expect(LineState.open.merged(with: [take], code: "B2-L1", readAt: read) == .inReview(shot: "B2-L1"))
        #expect(LineState.approved(shot: "S1").merged(with: [take], code: "B2-L1", readAt: read) == .approved(shot: "S1"))
    }
}
