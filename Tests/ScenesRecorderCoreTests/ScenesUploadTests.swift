import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import ScenesRecorderCore

private let sampleSHA = "bef57ec7f53a6d40beb640a780a639c83bc29ac8a9816f1fc6c5c6dcd93c4721"

private func takeJob(_ url: URL) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "file": url.path, "project_id": "p", "take_id": "t-1", "label": "B1-L3",
        "shot": ["code": "B1-L3", "effects": ["shot_audio": "model"]],
        "recipe": ["plan": ["take_number": 2]],
    ] as [String: Any])
}

private func json(_ body: [String: Any], status: Int = 200) throws -> ScenesResponse {
    ScenesResponse(status: status, data: try JSONSerialization.data(withJSONObject: body))
}

private func fields(_ request: URLRequest) throws -> [String: Any] {
    let body = try #require(request.httpBody)
    return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
}

private actor UploadServer {
    let size: Int
    let sha: String
    var received = 0
    var probed = false
    var stages: [String] = []
    var created = false
    var revisions: [Data] = []

    init(size: Int, sha: String) {
        self.size = size
        self.sha = sha
    }

    func answer(_ request: URLRequest) throws -> ScenesResponse {
        let media = ["id": "m", "media_role": "video", "sha256": sha]
        switch (request.httpMethod, request.url?.path) {
        case ("GET", "/api/v1/projects/p"):
            #expect(request.url?.query == "include=shots")
            return try json([
                "project": ["id": "p", "stages": created ? stages : ["script", "edit"]] as [String: Any],
                "shots": created ? [["id": "s", "code": "b1-l3"]] : [],
            ])
        case ("PATCH", "/api/v1/projects/p"):
            #expect(!created)
            stages = try #require(fields(request)["stages"] as? [String])
            return try json([:])
        case ("POST", "/api/v1/projects/p/shots"):
            #expect(!created)
            let shot = try fields(request)
            #expect(shot["effects"] as? [String: String] == ["shot_audio": "model"])
            created = true
            return try json(["shot": ["id": "s", "code": "B1-L3"]])
        case ("GET", "/api/v1/media"):
            #expect(request.url?.query == "sha256=\(sha)")
            return try json(["items": received == size ? [media] : []])
        case ("POST", "/api/v1/media/uploads"):
            #expect(received == 0)
            let initFields = try fields(request)
            #expect(initFields["total_bytes"] as? Int == size)
            #expect(initFields["media_role"] as? String == "video")
            return try json([
                "upload_path": "/api/v1/media/uploads/secret",
                "part_bytes": size == 6 ? 3 : 128 * 1024 * 1024,
            ], status: 201)
        case ("PUT", "/api/v1/media/uploads/secret"):
            let range = request.value(forHTTPHeaderField: "Content-Range")
            let bytes = try #require(request.httpBody)
            if range == "bytes */\(size)" {
                #expect(bytes.isEmpty)
                probed = true
                return try json(["received": received], status: 202)
            }
            #expect(!bytes.isEmpty && bytes.count < 100_000_000)
            #expect(range == "bytes \(received)-\(received + bytes.count - 1)/\(size)")
            received += bytes.count
            if size == 6 {
                #expect(bytes == Data((received == 3 ? "abc" : "def").utf8))
                if received == 3 {
                    // Scenes wrote the part, but its answer did not reach the Mac.
                    throw ScenesError("Timeout", retryable: true)
                }
            }
            if received == size { return try json(media, status: 201) }
            return try json(["received": received], status: 202)
        case ("POST", "/api/v1/projects/p/revisions"):
            let revision = try fields(request)
            #expect(revision["shot_id"] as? String == "s")
            #expect(revision["media_id"] as? String == "m")
            #expect(revision["status"] as? String == "review")
            #expect(revision["idempotency_key"] as? String == "studiorecorder-take-t-1")
            #expect(revision["recipe"] as? [String: [String: Int]] == ["plan": ["take_number": 2]])
            revisions.append(try #require(request.httpBody))
            return try json(["revision": ["id": "r", "media_id": "m", "recipe": [:]] as [String: Any]])
        case ("GET", "/api/v1/media/m"):
            return try json(media)
        default:
            throw ScenesError("Unexpected upload request.")
        }
    }
}

private actor Calls {
    var bodies: [Data?] = []

    /// The count of requests with this one.
    func add(_ request: URLRequest) -> Int {
        bodies.append(request.httpBody)
        return bodies.count
    }
}

@Suite struct ScenesRetryTests {
    @Test(arguments: [("GET", false), ("POST", true)])
    func repeatableRequestSurvivesLostReplies(method: String, repeatable: Bool) async throws {
        let calls = Calls()
        let client = ScenesClient { request in
            switch await calls.add(request) {
            case 1: throw ScenesError("Timeout", retryable: true)
            case 2: try json([:], status: 503)
            default: try json(["ok": true])
            }
        }
        let body = method == "POST" ? Data("{}".utf8) : nil
        let answer = try await client.request(method, "/api/v1/me", body: body, repeatable: repeatable)
        #expect(answer.status == 200)
        #expect(await calls.bodies == [body, body, body])
    }

    @Test(arguments: [("POST", 503), ("GET", 404), ("GET", 429)])
    func otherFailuresAreSentOnce(method: String, status: Int) async throws {
        let calls = Calls()
        let client = ScenesClient { request in
            _ = await calls.add(request)
            return try json([:], status: status)
        }
        await #expect(throws: ScenesError.self) { try await client.request(method, "/api/v1/media/uploads") }
        #expect(await calls.bodies.count == 1)
    }
}

@Suite struct ScenesUploadTests {
    private var file: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
    }

    @Test func resumeAfterLostReplyAndRetryWithoutDuplicateMedia() async throws {
        let url = file
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abcdef".utf8).write(to: url)
        let server = UploadServer(size: 6, sha: sampleSHA)
        let client = ScenesClient { try await server.answer($0) }
        for _ in 0..<2 {
            let receipt = try await client.upload(job: takeJob(url)) { _ in }
            #expect(receipt.revisionID == "r")
            #expect(receipt.sha256 == sampleSHA)
        }
        #expect(await server.probed)
        #expect(await server.stages == ["script", "shots", "edit"])
        let bodies = await server.revisions
        #expect(bodies.count == 2)
        #expect(bodies.first == bodies.last)
    }

    @Test func largeTakeStaysBelowRequestLimitEvenWhenScenesSuggestsLargerParts() async throws {
        let url = file
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 110_000_000)
        try handle.close()
        let server = UploadServer(
            size: 110_000_000, sha: "57308f535ab67d4ca61dcd39793d541978c08472ac95cc293037614692be1b98")
        let client = ScenesClient { try await server.answer($0) }
        _ = try await client.upload(job: takeJob(url)) { _ in }
        #expect(await server.received == 110_000_000)
    }

    @Test(arguments: [true, false])
    func replacementAudioNeedsTheVerifiedOriginal(matching: Bool) async throws {
        let url = file
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abcdef".utf8).write(to: url)
        let client = ScenesClient { request in
            let original = ["id": "m", "media_role": "video", "sha256": sampleSHA]
            switch request.url?.path {
            case "/api/v1/projects/p":
                return try json([
                    "project": ["id": "p", "stages": ["shots"]] as [String: Any],
                    "shots": [["id": "s", "code": "B1-L3"]],
                ])
            case "/api/v1/media":
                return try json(["items": [original]])
            case "/api/v1/projects/p/revisions":
                let replacement = ["original_sha256": sampleSHA, "original_media_id": "m"]
                return try json(["revision": [
                    "id": "r", "media_id": "remix", "recipe": ["audio_replacement": replacement],
                ] as [String: Any]])
            case "/api/v1/media/m":
                return try json(matching ? original : ["id": "m", "media_role": "video", "sha256": "wrong"])
            default:
                throw ScenesError("Unexpected upload request.")
            }
        }
        let job = try takeJob(url)
        if matching {
            let receipt = try await client.upload(job: job) { _ in }
            #expect(receipt.mediaID == "remix")
            #expect(receipt.sha256 == sampleSHA)
        } else {
            await #expect(throws: ScenesError.self) {
                try await client.upload(job: job) { _ in }
            }
        }
    }
}
