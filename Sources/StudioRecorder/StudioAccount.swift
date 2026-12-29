import AppKit
import AuthenticationServices
import Security
import StudioRecorderCore

enum RecorderKeychain {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.opendle.studiorecorder",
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
            item[kSecAttrLabel as String] = "Studio Recorder · Scenes.run"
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

    init(window: NSWindow) {
        self.window = window
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func signIn() async throws -> StudioCredentials {
        let login = try await StudioLogin.begin()
        let url: URL = try await withCheckedThrowingContinuation { continuation in
            let browser = ASWebAuthenticationSession(
                url: login.authorizationURL, callback: .customScheme(StudioLogin.scheme)
            ) { url, error in
                if let url {
                    continuation.resume(returning: url)
                } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    continuation.resume(throwing: CancellationError())
                } else {
                    continuation.resume(throwing: StudioError("The browser could not complete sign-in."))
                }
            }
            browser.presentationContextProvider = self
            self.browser = browser
            if !browser.start() {
                continuation.resume(throwing: StudioError("Could not open the sign-in window."))
            }
        }
        browser = nil
        return try await login.finish(url)
    }
}
