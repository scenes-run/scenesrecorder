import AppKit
import AuthenticationServices
import Security
import ScenesRecorderCore

enum RecorderKeychain {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.opendle.scenesrecorder",
            kSecAttrAccount as String: "https://app.scenes.run",
        ]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw StudioError("Cannot access the login keychain (\(status)).")
        }
    }

    static func read() throws -> StudioCredentials? {
        var search = query
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw StudioError.signedOut }
        return try JSONDecoder().decode(StudioCredentials.self, from: data)
    }

    static func save(_ credentials: StudioCredentials?) throws {
        guard let credentials else {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let data = try JSONEncoder().encode(credentials)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecAttrLabel as String] = "ScenesRecorder · Scenes.run"
            try check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try check(status)
        }
    }
}

@MainActor
final class BrowserLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: NSWindow
    private var browser: ASWebAuthenticationSession?
    private var answer: CheckedContinuation<URL, Error>?

    init(window: NSWindow) {
        self.window = window
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    /// Throws `CancellationError` when the person closes the browser window
    /// or when the task of this call is cancelled.
    func signIn() async throws -> StudioCredentials {
        let login = try await StudioLogin.begin()
        let url = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                answer = continuation
                open(login.authorizationURL)
            }
        } onCancel: {
            Task { @MainActor in
                self.browser?.cancel()
                self.finish(.failure(CancellationError()))
            }
        }
        return try await login.finish(url)
    }

    private func open(_ url: URL) {
        guard !Task.isCancelled else { return finish(.failure(CancellationError())) }
        // The system calls back on any queue: the closure must not be isolated.
        let browser = ASWebAuthenticationSession(
            url: url, callback: .customScheme(StudioLogin.scheme)
        ) { @Sendable [weak self] url, error in
            let result: Result<URL, Error>
            if let url {
                result = .success(url)
            } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                result = .failure(CancellationError())
            } else {
                result = .failure(StudioError("The browser could not complete sign-in."))
            }
            Task { @MainActor in self?.finish(result) }
        }
        browser.presentationContextProvider = self
        self.browser = browser
        if !browser.start() { finish(.failure(StudioError("Could not open the browser."))) }
    }

    /// The first answer counts: a cancelled browser session can also call back.
    private func finish(_ result: Result<URL, Error>) {
        answer?.resume(with: result)
        answer = nil
        browser = nil
    }
}
