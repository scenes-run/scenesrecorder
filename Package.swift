// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioRecorder",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "StudioRecorder", targets: ["StudioRecorder"]),
    ],
    targets: [
        .target(name: "StudioRecorderCore"),
        .executableTarget(
            name: "StudioRecorder",
            dependencies: ["StudioRecorderCore"]
        ),
        .testTarget(
            name: "StudioRecorderCoreTests",
            dependencies: ["StudioRecorderCore"]
        ),
    ]
)
