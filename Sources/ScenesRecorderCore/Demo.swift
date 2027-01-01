import Foundation

/// The invented project of the README screenshots. See `scripts/screenshots.sh`.
public enum Demo {
    public static let account = ScenesAccount(
        owner: .init(userID: "demo", workspaceID: "demo"), user: "Demo", workspace: "Acme Scenes", canUpload: true)

    public static let bundle = ProjectBundle(
        project: ScenesProject(
            id: "demo", slug: "demo", title: "Harbor 2.0", kind: "custom", status: "in_progress",
            createdAt: .distantPast),
        scripts: [ScenesScript(id: "demo", label: "Launch", status: "approved", version: 3, text: script)],
        clips: clips,
        shots: [
            ShotInfo(id: "1", code: "S01", title: "", beatLabel: "B1-L1", takes: ["approved": 1]),
            ShotInfo(id: "2", code: "S02", title: "", beatLabel: "B1-L2", takes: ["approved": 1]),
        ],
        readAt: .distantPast, webURL: nil)

    /// The demo project and some others, for `Previews`.
    public static let projects = [bundle.project] + [
        "Harbor Launch Teaser", "Atlas Onboarding", "Pier Product Tour", "Release Notes for March",
        "A Long Project Title That Does Not Fit in the List of the Recorder", "Compass Demo", "Lighthouse Intro",
        "Harbor Café Édition", "Dockside", "Anchor FAQ", "Tide",
    ].map { ScenesProject(id: $0, slug: $0, title: $0, kind: "custom", status: "idea", createdAt: .distantPast) }

    private static let script = """
        ## Meet Harbor

        ### [5s] B1-L1 — Open the workspace
        Say: This is Harbor, the home of every release.
        Show: Open Harbor on the **Overview** page.

        ### [6s] B1-L2 — Read the overview
        Say: One page shows what shipped, and what is next.
        Show: Move the pointer along the three cards.

        ## Follow a release

        ### [9s] B2-L1 — Watch the traffic move
        Say: Start a release and watch the traffic move. Harbor sends ten percent first, then the rest.
        Show: Select **Release**, then rest the pointer on the chart.

        ### [6s] B2-L2 — Compare two versions
        Say: Put two versions side by side to see what changed.
        Show: Select the last two releases, then **Compare**.

        ### [7s] B2-L3 — Go back in one step
        Say: Something is wrong? Go back to the last good version in one step.
        Show: Open the release menu and select **Roll Back**.

        ## Share it

        ### [4s] B3-L1 — Send the report
        Say: Then share the report with your team.
        Show: Select **Share** and copy the link.
        """

    /// A voice-over for each sentence, at its place in the script.
    private static var clips: [VoiceClip] {
        buildLinePlans(script: parseRecordingScript(script), clips: []).flatMap { line in
            line.sentences.map {
                VoiceClip(
                    id: "\(line.code)-\($0.startS)", lineID: line.code, label: line.code, text: $0.text,
                    startS: line.timelineStartS + $0.startS, durationS: $0.durationS, mediaID: nil)
            }
        }
    }
}
