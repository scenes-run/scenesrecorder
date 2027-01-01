// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ScenesRecorder",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "ScenesRecorderCore"),
        .testTarget(
            name: "ScenesRecorderCoreTests",
            dependencies: ["ScenesRecorderCore"],
            resources: [.copy("Fixtures/recording-script.md")]
        ),
    ]
)

#if os(macOS)
package.products.append(.executable(name: "ScenesRecorder", targets: ["ScenesRecorder"]))
package.targets.append(.executableTarget(name: "ScenesRecorder", dependencies: ["ScenesRecorderCore"]))
#else
// The portable tests use the same SHA-256 API as CryptoKit on the Mac.
package.dependencies += [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.3.0"),
]
package.targets[0].dependencies.append(.product(name: "Crypto", package: "swift-crypto"))
#endif
