import Foundation

public struct ScenesProject: Identifiable, Hashable, Sendable, Decodable {
    public let id: String
    public let slug: String
    public let title: String
    public let kind: String
    public let status: String
    public let createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, slug, kind, status
        case title = "display_title"
        case createdAt = "created_at"
    }

    /// True when the title has each word of SEARCH, in any order.
    public func matches(_ search: String) -> Bool {
        search.split(whereSeparator: \.isWhitespace).allSatisfy { title.localizedStandardContains($0) }
    }
}

public struct ScenesScript: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let status: String
    public let version: Int
    public let text: String
}

public struct ProjectBundle: Sendable {
    public let project: ScenesProject
    public let scripts: [ScenesScript]
    public let clips: [VoiceClip]
    public let shots: [ShotInfo]
    /// Only takes uploaded before this read are covered by the shot states.
    public let readAt: Date
    public let webURL: URL?
}

private struct ProjectPage: Decodable {
    let items: [ScenesProject]
    let next_offset: Int?
}

private struct ProjectDetail: Decodable {
    let project: ScenesProject
    let shots: [ShotInfo]
    let audio_clips: [AudioClip]
}

private struct AudioClip: Decodable {
    let voice: VoiceClip?

    private enum CodingKeys: String, CodingKey { case track, muted }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let track = try fields.decode(String.self, forKey: .track)
        let muted = try fields.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        voice = track == "voiceover" && !muted ? try VoiceClip(from: decoder) : nil
    }
}

private struct RevisionPage<Item: Decodable>: Decodable {
    let items: [Item]
    let next_cursor: String?
}

private struct ShotTake: Decodable {
    let shot_id: String?
    let status: String
}

private struct ScriptRevision: Decodable {
    let id: String
    let label: String
    let status: String
    let version_number: Int
    let created_at: Date
    let text_content: String?
}

private struct ScriptDetail: Decodable {
    struct Text: Decodable {
        let text_content: String?
    }
    let revision: Text
}

private let scenesDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
        let stamp = try decoder.singleValueContainer().decode(String.self)
        return try Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: stamp.contains(".")))
    }
    return decoder
}()

extension ScenesClient {
    /// The projects that are not discarded, newest first.
    public func projects() async throws -> [ScenesProject] {
        var projects: [ScenesProject] = []
        var offset = 0
        while true {
            let response = try await request("GET", "/api/v1/projects", query: [
                "limit": "200", "offset": String(offset),
            ])
            let page = try scenesDecoder.decode(ProjectPage.self, from: response.data)
            projects += page.items.filter { $0.status != "discarded" }
            guard let next = page.next_offset, next > offset, !page.items.isEmpty else {
                return projects.sorted { $0.createdAt > $1.createdAt }
            }
            offset = next
        }
    }

    public func project(_ id: String) async throws -> ProjectBundle {
        let readAt = Date()
        // The default overview omits both the full shots and the timeline.
        let response = try await request("GET", "/api/v1/projects/\(id)", include: ["shots", "audio_clips"])
        let detail = try scenesDecoder.decode(ProjectDetail.self, from: response.data)
        let pid = detail.project.id
        async let shots = shotStates(detail.shots, project: pid)
        async let scripts = recordingScripts(project: pid)
        let clips = detail.audio_clips.compactMap(\.voice).sorted {
            ($0.startS, $0.label) < ($1.startS, $1.label)
        }
        return try await ProjectBundle(
            project: detail.project, scripts: scripts, clips: clips, shots: shots, readAt: readAt, webURL: origin)
    }

    private func revisions<Item: Decodable>(_ id: String, filters: [String: String]) async throws -> [Item] {
        var items: [Item] = []
        var query = filters
        query["limit"] = "500"
        var seen = Set<String>()
        while true {
            let response = try await request("GET", "/api/v1/projects/\(id)/revisions", query: query)
            let page = try scenesDecoder.decode(RevisionPage<Item>.self, from: response.data)
            items += page.items
            guard let cursor = page.next_cursor, !cursor.isEmpty, !page.items.isEmpty else { return items }
            guard seen.insert(cursor).inserted else {
                throw ScenesError("Scenes.run repeated a page of revisions.", retryable: true)
            }
            query["cursor"] = cursor
        }
    }

    private func shotStates(_ shots: [ShotInfo], project: String) async throws -> [ShotInfo] {
        let takes: [ShotTake] = try await revisions(project, filters: ["stage": "shots", "revision_kind": "take"])
        var counts: [String: [String: Int]] = [:]
        for take in takes {
            if let id = take.shot_id { counts[id, default: [:]][take.status, default: 0] += 1 }
        }
        return shots.map {
            ShotInfo(id: $0.id, code: $0.code, title: $0.title, beatLabel: $0.beatLabel, takes: counts[$0.id] ?? [:])
        }
    }

    private func recordingScripts(project: String) async throws -> [ScenesScript] {
        // Some projects have a custom stage for script revisions.
        async let byStage: [ScriptRevision] = revisions(project, filters: ["stage": "script"])
        async let byKind: [ScriptRevision] = revisions(project, filters: ["revision_kind": "script"])
        let rows = try await byStage + byKind
        var seen = Set<String>()
        var scripts: [ScenesScript] = []
        for row in rows.sorted(by: { $0.created_at > $1.created_at }) {
            guard row.status != "rejected", seen.insert(row.id).inserted else { continue }
            var text = row.text_content
            if text == nil {
                let response = try await request("GET", "/api/v1/revisions/\(row.id)")
                text = try JSONDecoder().decode(ScriptDetail.self, from: response.data).revision.text_content
            }
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            scripts.append(ScenesScript(
                id: row.id, label: row.label, status: row.status, version: row.version_number, text: text))
        }
        return scripts
    }
}
