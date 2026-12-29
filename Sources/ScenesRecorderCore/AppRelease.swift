import Foundation

/// A version such as `0.1.20`, compared by number: `0.1.9` is before `0.1.10`.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    private let parts: [Int]

    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
        guard parts.allSatisfy({ $0 >= 0 }) else { return nil }
        self.parts = parts
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (a: Self, b: Self) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

/// A release of the app on GitHub, made by `scripts/release.sh`.
public struct AppRelease: Sendable, Equatable {
    public static let latest = URL(string: "https://api.github.com/repos/scenes-run/scenesrecorder/releases/latest")!

    public let version: AppVersion
    public let diskImage: URL
    /// The SHA-256 of the disk image, in lowercase hex.
    public let sha256: String

    /// Read the answer of GitHub. Nil when the release has no disk image with a SHA-256.
    public init?(json: Data) {
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                let digest: String?
                let browser_download_url: URL
            }
            let tag_name: String
            let assets: [Asset]
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: json),
              release.tag_name.hasPrefix("v"), let version = AppVersion(String(release.tag_name.dropFirst())),
              let asset = release.assets.first(where: { $0.name == "ScenesRecorder.dmg" }),
              asset.browser_download_url.scheme == "https",
              let digest = asset.digest, digest.hasPrefix("sha256:")
        else { return nil }
        self.version = version
        diskImage = asset.browser_download_url
        sha256 = String(digest.dropFirst("sha256:".count)).lowercased()
    }
}
