// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LiveMic",
    platforms: [.macOS("14.2")],
    products: [
        .executable(name: "LiveMic", targets: ["LiveMic"]),
        .library(name: "LiveMicCore", targets: ["LiveMicCore"]),
    ],
    targets: [
        // Real-time render-thread kernels in plain C: no allocation, no locks, no Swift runtime.
        .target(
            name: "CLiveMicDSP",
            path: "Sources/CLiveMicDSP",
            cSettings: [.unsafeFlags(["-O3", "-ffast-math"])],
            linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("AVFoundation")]
        ),
        // Audio engine, Core Audio devices, DSP wrappers, feedback suppressor, presets — no UI.
        .target(
            name: "LiveMicCore",
            dependencies: ["CLiveMicDSP"],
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
        // UI layout rules (pure geometry in the app target, no window needed).
        .testTarget(
            name: "LiveMicTests",
            dependencies: ["LiveMic", "LiveMicCore"],
            path: "Tests/LiveMicTests"
        ),
    ]
)
