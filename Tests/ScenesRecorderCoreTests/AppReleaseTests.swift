import Foundation
import Testing
@testable import ScenesRecorderCore

private func release(tag: String = "v0.1.20", asset: String = "ScenesRecorder.dmg", digest: String = "\"sha256:AB12\"") -> AppRelease? {
    AppRelease(json: Data("""
    {"tag_name": "\(tag)", "assets": [
        {"name": "ScenesRecorder.dmg.sha256", "digest": "sha256:ff", "browser_download_url": "https://github.com/a.sha256"},
        {"name": "\(asset)", "digest": \(digest), "browser_download_url": "https://github.com/a.dmg"}
    ]}
    """.utf8))
}

@Suite struct AppReleaseTests {
    @Test func versionsCompareByNumber() throws {
        let version = try #require(AppVersion("0.1.10"))
        #expect(try #require(AppVersion("0.1.9")) < version)
        #expect(try #require(AppVersion("0.2")) > version)
        #expect(AppVersion("0.1.10") == version)
        #expect(AppVersion("__VERSION__") == nil)
        #expect(AppVersion("0.1.-2") == nil)
    }

    @Test func readsTheDiskImage() throws {
        let release = try #require(release())
        #expect(release.version == AppVersion("0.1.20"))
        #expect(release.diskImage.absoluteString == "https://github.com/a.dmg")
        #expect(release.sha256 == "ab12")
    }

    @Test func refusesAReleaseThatTheAppCannotCheck() {
        #expect(release(digest: "null") == nil)
        #expect(release(asset: "ScenesRecorder.dmg") == nil)
        #expect(release(tag: "nightly") == nil)
    }
}
