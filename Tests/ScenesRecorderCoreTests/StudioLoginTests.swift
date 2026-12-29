import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import ScenesRecorderCore

private func fields(_ request: URLRequest) throws -> [String: String] {
    let data = try #require(request.httpBody)
    let components = try #require(URLComponents(string: "?" + String(decoding: data, as: UTF8.self)))
    return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
}

private actor LoginServer {
    var exchanges = 0
    var refreshes = 0
    var revoked = false
    let tokens = Data(#"{"access_token":"token2","refresh_token":"refresh+2","expires_in":3600}"#.utf8)

    func answer(_ request: URLRequest) async throws -> StudioResponse {
        #expect(request.url?.host == "app.scenes.run")
        if request.url?.path == "/api/v1/me" {
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer token1" {
                return StudioResponse(status: 401, data: Data())
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token2")
            return StudioResponse(status: 200, data: Data("""
            {"user":{"id":"u","name":"Alex"},"workspace_id":"w","capabilities":["read","produce"],
             "workspaces":[{"id":"a","name":"Art"},{"id":"w","name":"Film"}]}
            """.utf8))
        }
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        if request.url?.path == "/oauth/register" {
            return StudioResponse(status: 201, data: Data(#"{"client_id":"client"}"#.utf8))
        }
        let form = try fields(request)
        #expect(form["client_id"] == "client")
        if request.url?.path == "/oauth/revoke" {
            #expect(form["token"] == "refresh+2")
            revoked = true
            return StudioResponse(status: 200, data: Data())
        }
        #expect(request.url?.path == "/oauth/token")
        if form["grant_type"] == "refresh_token" {
            #expect(form["refresh_token"] == "refresh1")
            refreshes += 1
            try await Task.sleep(for: .milliseconds(15))
        } else {
            #expect(form["code"] == "a+b&c")
            #expect(form["code_verifier"]?.count == 43)
            exchanges += 1
        }
        return StudioResponse(status: 200, data: tokens)
    }
}

@Suite struct StudioLoginTests {
    @Test func onlyExchangeTheExpectedCallback() async throws {
        let server = LoginServer()
        let login = try await StudioLogin.begin { try await server.answer($0) }
        let fields = try #require(URLComponents(url: login.authorizationURL, resolvingAgainstBaseURL: false)?.queryItems)
        let callback = try #require(fields.first { $0.name == "redirect_uri" }?.value)
        let state = try #require(fields.first { $0.name == "state" }?.value)
        #expect(fields.first { $0.name == "code_challenge_method" }?.value == "S256")
        #expect(fields.first { $0.name == "code_challenge" }?.value?.count == 43)
        for address in [
            "\(callback)?state=wrong&code=x", "\(callback)?state=\(state)&state=wrong&code=x",
            "\(callback)?state=\(state)&error=access_denied", "other://oauth/callback?state=\(state)&code=x",
        ] {
            await #expect(throws: StudioError.self) { try await login.finish(URL(string: address)!) }
        }
        #expect(await server.exchanges == 0)
        let tokens = try await login.finish(URL(string: "\(callback)?state=\(state)&code=a%2Bb%26c")!)
        #expect(tokens.refresh == "refresh+2")
        #expect(await server.exchanges == 1)
    }

    @Test func concurrentRefusalsRotateOnlyOnceThenSignOut() async throws {
        let server = LoginServer()
        let original = StudioCredentials(clientID: "client", access: "token1", refresh: "refresh1", expires: .distantFuture)
        let session = StudioSession(original, send: { try await server.answer($0) }, save: { _ in })
        let client = StudioClient(session: session)
        async let first = client.account()
        async let second = client.account()
        let accounts = try await [first, second]
        #expect(accounts.allSatisfy { $0.workspace == "Film" && $0.canUpload })
        #expect(await server.refreshes == 1)
        try await session.disconnect()
        #expect(await server.revoked)
        await #expect(throws: StudioError.self) { try await client.account() }
    }

    @Test func oldOrUnrelatedTakesNeverStartAutomatically() throws {
        let script = parseRecordingScript("### [4s] B1-L1 — Title\nSay: Words.\nShow: Something.")
        let line = try #require(buildLinePlans(script: script, clips: []).first)
        var take = Take(projectID: "p", projectSlug: "p", scriptRevisionID: nil, line: line,
                        takeNumber: 1, fileName: "a.mp4")
        take.status = .pending
        let owner = StudioAccount.Owner(userID: "u", workspaceID: "w")
        let old = try JSONDecoder().decode(Take.self, from: JSONEncoder().encode(take))
        #expect(!old.isDue(for: owner, at: Date()))
        take.owner = owner
        let saved = try JSONDecoder().decode(Take.self, from: JSONEncoder().encode(take))
        #expect(saved.isDue(for: owner, at: Date()))
        #expect(!saved.isDue(for: .init(userID: "v", workspaceID: "w"), at: Date()))
        #expect(!saved.isDue(for: .init(userID: "u", workspaceID: "z"), at: Date()))
    }
}
