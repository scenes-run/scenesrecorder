import Foundation
import Testing
@testable import ScenesRecorderCore

private func page(_ json: String) -> ScenesResponse {
    ScenesResponse(status: 200, data: Data(json.utf8))
}

@Suite struct ScenesProjectsTests {
    @Test func projectsAreNewestFirstAcrossPagesWithoutDiscardedOnes() async throws {
        let client = ScenesClient { request in
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            switch query?.first(where: { $0.name == "offset" })?.value {
            case "0":
                return page("""
                    {"items":[
                      {"id":"b","slug":"demo","display_title":"Demo","kind":"custom","status":"idea",
                       "created_at":"2026-01-01T10:00:00Z"},
                      {"id":"c","slug":"test","display_title":"Test","kind":"custom","status":"discarded",
                       "created_at":"2026-01-03T10:00:00Z"}
                    ],"next_offset":2}
                    """)
            case "2":
                return page("""
                    {"items":[
                      {"id":"a","slug":"preview","title":"Demo","display_title":"Demo — Preview",
                       "kind":"custom","status":"in_progress","created_at":"2026-01-02T10:00:00.123456Z"}
                    ],"next_offset":null}
                    """)
            default:
                throw ScenesError("Unexpected project page.")
            }
        }

        let projects = try await client.projects()
        #expect(projects.map(\.title) == ["Demo — Preview", "Demo"])
        #expect(projects.filter { $0.matches("preview  DEMO") }.map(\.id) == ["a"])
        #expect(projects.filter { $0.matches(" ") }.count == 2)
    }

    @Test func scriptUsesOnlyAudibleVoiceoversAndAllPagesOfTakes() async throws {
        let client = ScenesClient { request in
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func values(_ name: String) -> [String] { query.filter { $0.name == name }.compactMap(\.value) }

            switch url.path {
            case "/api/v1/projects/demo":
                #expect(Set(values("include")) == ["audio_clips", "shots"])
                return page("""
                    {
                      "project":{"id":"p","slug":"demo","display_title":"Demo","kind":"custom","status":"idea",
                                 "created_at":"2026-01-01T10:00:00Z"},
                      "shots":[{"id":"s","code":"S01","beat_label":"B1-L1"}],
                      "audio_clips":[
                        {"track":"voiceover","muted":true},
                        {"track":"music"},
                        {"track":"voiceover","id":"second","line_id":"B1-L1","start_s":5,"duration_s":1,
                         "label":"Two","text":"Two."},
                        {"track":"voiceover","id":"first","line_id":"B1-L1","start_s":3,"duration_s":2,
                         "label":"One","text":"One."}
                      ]
                    }
                    """)
            case "/api/v1/projects/p/revisions":
                let older = """
                    {"id":"r1","label":"First","version_number":1,"created_at":"2026-01-01T10:00:00Z",
                     "status":"review","text_content":"Older script"}
                    """
                switch (values("stage").first, values("revision_kind").first, values("cursor").first) {
                case ("shots", "take", nil):
                    return page(#"{"items":[{"shot_id":"s","status":"review"}],"next_cursor":"after"}"#)
                case ("shots", "take", "after"):
                    return page(#"{"items":[{"shot_id":"s","status":"approved"}]}"#)
                case ("script", nil, nil):
                    return page("""
                        {"items":[
                          {"id":"no","label":"Old","version_number":3,"created_at":"2026-01-03T10:00:00Z",
                           "status":"rejected","text_content":"Rejected script"},
                          {"id":"empty","label":"Empty","version_number":2,"created_at":"2026-01-02T10:00:00Z",
                           "status":"review","text_content":" "},
                          \(older)
                        ]}
                        """)
                case (nil, "script", nil):
                    return page("""
                        {"items":[
                          {"id":"r2","label":"Demo","version_number":2,"created_at":"2026-01-01T10:00:00.123456Z",
                           "status":"approved","text_content":null},
                          \(older)
                        ]}
                        """)
                default:
                    throw ScenesError("Unexpected revision page.")
                }
            case "/api/v1/revisions/r2":
                return page("""
                    {"revision":{"text_content":"### [8s] B1-L1 — Demo\\nSay: Start.\\nShow: Demo."}}
                    """)
            default:
                throw ScenesError("Unexpected project request.")
            }
        }

        let project = try await client.project("demo")
        #expect(project.scripts.map(\.id) == ["r2", "r1"])
        let text = try #require(project.scripts.first?.text)
        let lines = buildLinePlans(script: parseRecordingScript(text), clips: project.clips)
        #expect(project.clips.map(\.id) == ["first", "second"])
        #expect(lines.first?.minimumS == 3)
        #expect(lineStates(lines: lines, shots: project.shots) == [.approved(shot: "S01")])
    }
}
