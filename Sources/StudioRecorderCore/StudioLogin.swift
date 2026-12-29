import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

private func base64URL(_ bytes: some Sequence<UInt8>) -> String {
    Data(bytes).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func nonce() -> String {
    base64URL((0..<32).map { _ in UInt8.random(in: .min ... .max) })
}

private func form(_ fields: [String: String]) -> String {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    return fields.map { key, value in
        key + "=" + value.addingPercentEncoding(withAllowedCharacters: allowed)!
    }.joined(separator: "&")
}

public struct StudioCredentials: Codable, Sendable {
    let clientID: String
    let access: String
    let refresh: String
    let expires: Date
}

private struct OAuth: Sendable {
    let send: Transport

    func post(_ endpoint: String, _ fields: [String: String]) async throws -> StudioResponse {
        var request = URLRequest(url: StudioHTTP.origin.appendingPathComponent("oauth/" + endpoint),
                                 timeoutInterval: endpoint == "revoke" ? 10 : 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields).utf8)
        return try await send(request)
    }

    func tokens(_ clientID: String, grant: [String: String]) async throws -> StudioCredentials {
        struct Tokens: Decodable {
            let access_token: String
            let refresh_token: String
            let expires_in: TimeInterval
        }
        var fields = grant
        fields["client_id"] = clientID
        let response = try await post("token", fields)
        if response.status == 400 { throw StudioError.signedOut }
        let reply = try JSONDecoder().decode(Tokens.self, from: response.checked().data)
        guard !reply.access_token.isEmpty, !reply.refresh_token.isEmpty else { throw StudioError.signedOut }
        return StudioCredentials(clientID: clientID, access: reply.access_token, refresh: reply.refresh_token,
                                 expires: Date().addingTimeInterval(reply.expires_in))
    }
}

/// Public OAuth client. Only the browser receives the sign-in page.
public struct StudioLogin: Sendable {
    public static let scheme = "dev.opendle.studiorecorder"
    private static let callback = scheme + "://oauth/callback"
    private let clientID: String
    private let state = nonce()
    private let verifier = nonce()
    private let oauth: OAuth

    public static func begin() async throws -> Self {
        try await begin(send: StudioHTTP.send)
    }

    static func begin(send: @escaping Transport) async throws -> Self {
        struct Registration: Decodable { let client_id: String }
        var request = URLRequest(url: StudioHTTP.origin.appendingPathComponent("oauth/register"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_name": "Studio Recorder for Mac",
            "redirect_uris": [callback],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        ])
        let data = try await send(request).checked().data
        let registration = try JSONDecoder().decode(Registration.self, from: data)
        return Self(clientID: registration.client_id, oauth: OAuth(send: send))
    }

    public var authorizationURL: URL {
        let query = form([
            "response_type": "code", "client_id": clientID, "redirect_uri": Self.callback,
            "state": state, "code_challenge_method": "S256", "resource": StudioHTTP.origin.absoluteString,
            "code_challenge": base64URL(SHA256.hash(data: Data(verifier.utf8))),
        ])
        return URL(string: StudioHTTP.origin.absoluteString + "/oauth/authorize?" + query)!
    }

    public func finish(_ url: URL) async throws -> StudioCredentials {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw StudioError("Invalid sign-in address.")
        }
        let items = parts.queryItems ?? []
        parts.query = nil
        let states = items.filter { $0.name == "state" }
        guard parts.string == Self.callback, states.count == 1, states.first?.value == state else {
            throw StudioError("This response belongs to another sign-in.")
        }
        let codes = items.filter { $0.name == "code" }
        guard !items.contains(where: { $0.name == "error" }),
              codes.count == 1, let code = codes.first?.value, !code.isEmpty else {
            throw StudioError("Access was denied.")
        }
        return try await oauth.tokens(clientID, grant: [
            "grant_type": "authorization_code", "code": code,
            "redirect_uri": Self.callback, "code_verifier": verifier,
        ])
    }
}

/// One actor per sign-in. Concurrent requests must share the same refresh,
/// because Scenes.run accepts each refresh token only once.
public actor StudioSession {
    private var credentials: StudioCredentials?
    private var renewing: Task<StudioCredentials, Error>?
    private let save: @Sendable (StudioCredentials?) throws -> Void
    private let oauth: OAuth

    public init(_ credentials: StudioCredentials, save: @escaping @Sendable (StudioCredentials?) throws -> Void) {
        self.init(credentials, send: StudioHTTP.send, save: save)
    }

    init(_ credentials: StudioCredentials, send: @escaping Transport,
         save: @escaping @Sendable (StudioCredentials?) throws -> Void) {
        self.credentials = credentials
        self.oauth = OAuth(send: send)
        self.save = save
    }

    private func token(refused: String? = nil) async throws -> String {
        guard let current = credentials else { throw StudioError.signedOut }
        if current.expires.timeIntervalSinceNow > 300, current.access != refused { return current.access }
        if renewing == nil {
            renewing = Task {
                defer { renewing = nil }
                let fresh = try await oauth.tokens(current.clientID, grant: [
                    "grant_type": "refresh_token", "refresh_token": current.refresh,
                ])
                credentials = fresh
                try save(fresh)
                return fresh
            }
        }
        let fresh = try await renewing!.value
        guard credentials != nil else { throw StudioError.signedOut }
        return fresh.access
    }

    func send(_ request: URLRequest) async throws -> StudioResponse {
        var request = request
        let first = try await token()
        request.setValue("Bearer " + first, forHTTPHeaderField: "Authorization")
        let response = try await oauth.send(request)
        guard response.status == 401 else { return response }
        let replacement = try await token(refused: first)
        request.setValue("Bearer " + replacement, forHTTPHeaderField: "Authorization")
        return try await oauth.send(request)
    }

    /// Forget the credentials locally even when the network is down.
    public func disconnect() async throws {
        _ = await renewing?.result
        guard let current = credentials else { return }
        try save(nil)
        credentials = nil
        _ = try await oauth.post("revoke", ["client_id": current.clientID, "token": current.refresh]).checked()
    }
}
