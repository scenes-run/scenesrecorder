import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public struct UploadProgress: Sendable, Equatable {
    public let sent: Int64
    public let total: Int64

    public var fraction: Double { total > 0 ? min(Double(sent) / Double(total), 1) : 0 }
}

public struct UploadReceipt: Sendable {
    public let revisionID: String
    public let mediaID: String
    public let sha256: String
}

private struct Media: Decodable {
    let id: String
    let mediaRole: String
    let sha256: String
}

private struct UploadSession: Decodable {
    let uploadPath: String
    let partBytes: Int
}

private struct CreatedRevision: Decodable {
    struct Revision: Decodable {
        struct Recipe: Decodable {
            struct Replacement: Decodable {
                let originalMediaId: String
                let originalSha256: String
            }
            let audioReplacement: Replacement?
        }
        let id: String
        let mediaId: String
        let recipe: Recipe
    }
    let revision: Revision
}

private func decode<T: Decodable>(_ type: T.Type, from response: ScenesResponse) throws -> T {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(type, from: response.data)
}

#if !canImport(ObjectiveC)
private func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T { try body() }
#endif

/// The SHA-256 of FILE from its current offset, in hexadecimal digits.
public func sha256(of file: FileHandle) throws -> String {
    var hash = SHA256()
    // Without the pool, all the blocks stay in memory until the end.
    while try autoreleasepool(invoking: {
        try Task.checkCancellation()
        guard let block = try file.read(upToCount: 1024 * 1024), !block.isEmpty else { return false }
        hash.update(data: block)
        return true
    }) {}
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

extension ScenesClient {
    /// Attach a finished take to its shot. Only a verified original earns a receipt.
    public func upload(job: Data, onProgress: @Sendable (UploadProgress) -> Void) async throws -> UploadReceipt {
        guard let fields = try JSONSerialization.jsonObject(with: job) as? [String: Any],
              let projectID = fields["project_id"] as? String, projectID.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil,
              let takeID = fields["take_id"] as? String, !takeID.isEmpty,
              let path = fields["file"] as? String, !path.isEmpty,
              let label = fields["label"] as? String, !label.isEmpty,
              var shot = fields["shot"] as? [String: Any], let code = shot["code"] as? String, !code.isEmpty,
              let recipe = fields["recipe"] as? [String: Any]
        else { throw ScenesError("The take record is incomplete.") }
        let status = fields["status"] as? String ?? "review"
        guard status == "draft" || status == "review" else { throw ScenesError("Invalid take status.") }
        let url = URL(fileURLWithPath: path)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size > 0 else { throw ScenesError("The take is empty.") }
        guard size <= 5 * 1024 * 1024 * 1024 else { throw ScenesError("The take exceeds the 5 GiB limit.") }
        try file.seek(toOffset: 0)
        let sha = try sha256(of: file)
        if let title = shot["title"] as? String {
            shot["title"] = String(title.unicodeScalars.prefix(200))
        }
        let shotID = try await ensureShot(
            projectID: projectID, code: code, body: JSONSerialization.data(withJSONObject: shot))
        let media: Media
        if let existing = try await findVideo(sha) {
            media = existing
        } else {
            media = try await sendVideo(
                file, filename: url.lastPathComponent, size: Int(size), onProgress: onProgress)
        }
        guard media.sha256 == sha, media.mediaRole == "video", media.id.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil
        else { throw ScenesError("The uploaded video did not match the take's SHA-256.") }
        onProgress(UploadProgress(sent: Int64(size), total: Int64(size)))

        let body: [String: Any] = [
            "stage": "shots", "shot_id": shotID, "revision_kind": "take", "status": status,
            "label": String(label.unicodeScalars.prefix(200)), "notes": fields["notes"] as? String ?? "",
            "recipe": recipe, "media_id": media.id, "idempotency_key": "studiorecorder-take-\(takeID)",
        ]
        let result = try await request(
            "POST", "/api/v1/projects/\(projectID)/revisions",
            body: JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]), repeatable: true)
        let revision = try decode(CreatedRevision.self, from: result).revision
        // Scenes can substitute the project audio. In that case the recipe
        // identifies the original video, which must still be available.
        if revision.mediaId != media.id {
            guard let replacement = revision.recipe.audioReplacement,
                  replacement.originalMediaId == media.id, replacement.originalSha256 == sha
            else { throw ScenesError("The revision does not refer to the original take.") }
        }
        let original = try await request("GET", "/api/v1/media/\(media.id)")
        let stored = try decode(Media.self, from: original)
        guard stored.id == media.id, stored.sha256 == sha else {
            throw ScenesError("The stored take has a different SHA-256.")
        }
        return UploadReceipt(revisionID: revision.id, mediaID: revision.mediaId, sha256: sha)
    }

    private func ensureShot(projectID: String, code: String, body: Data) async throws -> String {
        struct Detail: Decodable {
            struct Project: Decodable {
                let id: String
                let stages: [String]
            }
            let project: Project
            let shots: [ShotInfo]
        }
        struct CreatedShot: Decodable { let shot: ShotInfo }
        let path = "/api/v1/projects/\(projectID)"
        let response = try await request("GET", path, query: ["include": "shots"])
        let detail = try JSONDecoder().decode(Detail.self, from: response.data)
        guard detail.project.id == projectID else { throw ScenesError("The project ID changed.") }
        var stages = detail.project.stages
        if !stages.contains("shots") {
            stages.insert("shots", at: stages.firstIndex(of: "edit") ?? stages.endIndex)
            _ = try await request("PATCH", path, body: JSONEncoder().encode(["stages": stages]))
        }
        if let shot = detail.shots.first(where: { $0.code.caseInsensitiveCompare(code) == .orderedSame }) {
            return shot.id
        }
        let created = try await request("POST", path + "/shots", body: body, repeatable: true)
        return try JSONDecoder().decode(CreatedShot.self, from: created.data).shot.id
    }

    private func findVideo(_ sha: String) async throws -> Media? {
        struct Matches: Decodable { let items: [Media] }
        let response = try await request("GET", "/api/v1/media", query: ["sha256": sha])
        return try decode(Matches.self, from: response).items.first { $0.mediaRole == "video" && $0.sha256 == sha }
    }

    /// Use Scenes's resumable transfer protocol. Never send a whole large file,
    /// even if the service advertises parts above the 100 MB request limit.
    private func sendVideo(
        _ file: FileHandle, filename: String, size: Int, onProgress: @Sendable (UploadProgress) -> Void
    ) async throws -> Media {
        struct Progress: Decodable { let received: Int }
        let body: [String: Any] = [
            "filename": filename, "media_role": "video", "content_type": "video/mp4", "total_bytes": size,
        ]
        let response = try await request(
            "POST", "/api/v1/media/uploads", body: JSONSerialization.data(withJSONObject: body))
        let session = try decode(UploadSession.self, from: response)
        let path = session.uploadPath
        guard path.wholeMatch(of: #/\/api\/v1\/media\/uploads\/[A-Za-z0-9_-]+/#) != nil, session.partBytes > 0
        else { throw ScenesError("Scenes.run sent an invalid upload session.") }
        let partSize = min(session.partBytes, 8 * 1024 * 1024)
        var offset = 0
        var failures = 0
        var probe = false
        while true {
            try Task.checkCancellation()
            let count = min(partSize, size - offset)
            let bytes: Data
            let range: String
            if probe {
                bytes = Data()
                range = "bytes */\(size)"
            } else {
                try file.seek(toOffset: UInt64(offset))
                guard let block = try file.read(upToCount: count), block.count == count else {
                    throw ScenesError("The take changed during the upload.")
                }
                bytes = block
                range = "bytes \(offset)-\(offset + count - 1)/\(size)"
            }
            let answer: ScenesResponse
            do {
                answer = try await request("PUT", path, body: bytes, headers: [
                    "Content-Type": "application/octet-stream", "Content-Range": range,
                    "Content-Length": String(bytes.count),
                ])
            } catch let error as ScenesError {
                // Ingest consumes the session. If the final answer was lost,
                // the next queue attempt can now find this video by digest.
                if error.status == 404 { throw ScenesError("The upload session ended.", retryable: true) }
                guard error.retryable || error.status == 409 else { throw error }
                guard failures < 3 else { throw ScenesError("Upload interrupted.", retryable: true) }
                failures += 1
                try await Task.sleep(for: .milliseconds(250 << (failures - 1)))
                probe = true
                continue
            }
            if answer.status == 201 { return try decode(Media.self, from: answer) }
            let received = try decode(Progress.self, from: answer).received
            guard answer.status == 202, received < size,
                  received == offset + count || (probe && received == offset)
            else { throw ScenesError("Scenes.run returned an invalid upload offset.") }
            probe = false
            if received > offset {
                failures = 0
                offset = received
                onProgress(UploadProgress(sent: Int64(offset), total: Int64(size)))
            }
        }
    }
}
