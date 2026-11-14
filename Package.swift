// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MuzicBox",
    platforms: [.macOS("14.2")],
    products: [
        .executable(name: "MuzicBox", targets: ["MuzicBox"]),
        .library(name: "MuzicBoxCore", targets: ["MuzicBoxCore"]),
    ],
    targets: [
        // Real-time render-thread kernels in plain C: no allocation, no locks, no Swift runtime.
        .target(
            name: "CMuzicBoxDSP",
            path: "Sources/CMuzicBoxDSP",
            cSettings: [.unsafeFlags(["-O3", "-ffast-math"])],
            linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("AVFoundation")]
        ),
        // Audio engine, Core Audio devices, DSP wrappers, feedback suppressor, presets — no UI.
        .target(
            name: "MuzicBoxCore",
            dependencies: ["CMuzicBoxDSP"],
            path: "Sources/MuzicBoxCore"
        ),
        // SwiftUI app.
        .executableTarget(
            name: "MuzicBox",
            dependencies: ["MuzicBoxCore"],
            path: "Sources/MuzicBox"
        ),
        .testTarget(
            name: "MuzicBoxCoreTests",
            dependencies: ["MuzicBoxCore"],
            path: "Tests/MuzicBoxCoreTests"
        ),
        // UI layout rules (pure geometry in the app target, no window needed).
        .testTarget(
            name: "MuzicBoxTests",
            dependencies: ["MuzicBox", "MuzicBoxCore"],
            path: "Tests/MuzicBoxTests"
        ),
    ]
)
