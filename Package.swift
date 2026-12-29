// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioRecorder",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "StudioRecorderCore"),
        .testTarget(name: "StudioRecorderCoreTests", dependencies: ["StudioRecorderCore"]),
    ]
)

#if os(macOS)
package.products.append(.executable(name: "StudioRecorder", targets: ["StudioRecorder"]))
package.targets.append(.executableTarget(name: "StudioRecorder", dependencies: ["StudioRecorderCore"]))
#else
// The portable tests use the same SHA-256 API as CryptoKit on the Mac.
package.dependencies.append(.package(url: "https://github.com/apple/swift-crypto.git", exact: "3.12.3"))
package.targets[0].dependencies.append(.product(name: "Crypto", package: "swift-crypto"))
#endif
