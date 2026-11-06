// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LiveMic",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "LiveMic", targets: ["LiveMic"]),
        .library(name: "LiveMicCore", targets: ["LiveMicCore"]),
    ],
    targets: [
        // Audio, Core Audio devices, DSP, feedback suppressor, presets — no UI.
        .target(
            name: "LiveMicCore",
            path: "Sources/LiveMicCore"
        ),
        // SwiftUI app.
        .executableTarget(
            name: "LiveMic",
            dependencies: ["LiveMicCore"],
            path: "Sources/LiveMic"
        ),
        .testTarget(
            name: "LiveMicCoreTests",
            dependencies: ["LiveMicCore"],
            path: "Tests/LiveMicCoreTests"
        ),
    ]
)
