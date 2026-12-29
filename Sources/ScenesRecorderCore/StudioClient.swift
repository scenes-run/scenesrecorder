import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct StudioError: LocalizedError {
    public let message: String
    public let status: Int?
    public let retryable: Bool

    public init(_ message: String, status: Int? = nil, retryable: Bool = false) {
        self.message = message
        self.status = status
        self.retryable = retryable
    }

    public var errorDescription: String? { message }
    public static let signedOut = StudioError("Sign in to Scenes.run again.", status: 401)
}

struct StudioResponse: Sendable {
    let status: Int
    let data: Data

    func checked() throws -> Self {
        guard (200..<300).contains(status) else {
            if status == 401 { throw StudioError.signedOut }
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let detail = json?["detail"] as? String ?? "Scenes.run returned HTTP \(status)."
            throw StudioError(String(detail.prefix(300)), status: status,
                              retryable: status >= 500 || [408, 429].contains(status))
        }
        return self
    }
}

typealias Transport = @Sendable (URLRequest) async throws -> StudioResponse

/// Never follow redirects with a token, a code verifier or part of a recording.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum StudioHTTP {
    static let origin = URL(string: "https://app.scenes.run")!
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func send(_ request: URLRequest) async throws -> StudioResponse {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return StudioResponse(status: http.statusCode, data: data)
        } catch is URLError {
            try Task.checkCancellation()
            throw StudioError("Could not reach Scenes.run.", retryable: true)
        }
    }
}

public struct StudioAccount: Sendable {
    public struct Owner: Codable, Sendable, Equatable {
        public let userID: String
        public let workspaceID: String
    }
    public let owner: Owner
    public let user: String
    public let workspace: String
    public let canUpload: Bool
}

public struct StudioClient: Sendable {
    let origin = StudioHTTP.origin
    private let send: Transport

    init(send: @escaping Transport) {
        self.send = send
    }

    public init(session: StudioSession) {
        send = { try await session.send($0) }
    }

    func request(
        _ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil,
        headers: [String: String] = [:], include: [String] = []
    ) async throws -> StudioResponse {
        guard path.hasPrefix("/api/v1/"),
              var components = URLComponents(string: origin.absoluteString + path),
              components.query == nil, components.fragment == nil
        else { throw StudioError("Invalid Scenes.run address.") }
        let items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            + include.map { URLQueryItem(name: "include", value: $0) }
        if !items.isEmpty {
            components.queryItems = items
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw StudioError("Invalid Scenes.run address.") }
        var request = URLRequest(url: url, timeoutInterval: method == "PUT" ? 300 : 120)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        try Task.checkCancellation()
        return try await send(request).checked()
    }

    public func account() async throws -> StudioAccount {
        struct Me: Decodable {
            struct Named: Decodable {
                let id: String
                let name: String
            }
            let user: Named
            let workspace_id: String
            let workspaces: [Named]
            let capabilities: [String]
        }
        let response = try await request("GET", "/api/v1/me")
        let me = try JSONDecoder().decode(Me.self, from: response.data)
        guard let workspace = me.workspaces.first(where: { $0.id == me.workspace_id }) else {
            throw StudioError("This workspace is no longer available.")
        }
        return StudioAccount(
            owner: .init(userID: me.user.id, workspaceID: workspace.id), user: me.user.name,
            workspace: workspace.name, canUpload: me.capabilities.contains("produce"))
    }
}
