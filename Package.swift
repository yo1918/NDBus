// swift-tools-version: 6.0
// Zero external dependencies: pure Apple SDKs (CoreAudio, AudioToolbox, Network, AppKit, SwiftUI) + C11 atomics.
import PackageDescription

let package = Package(
    name: "NDBus",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NDBusCore", targets: ["NDBusCore"]),
        .library(name: "NDBusVirtualMic", targets: ["NDBusVirtualMic"]),
        .executable(name: "NDBusApp", targets: ["NDBusApp"]),
    ],
    targets: [
        .target(
            name: "CNDBusAtomics",
            path: "Sources/CNDBusAtomics"
        ),
        .target(
            name: "NDBusCore",
            dependencies: ["CNDBusAtomics"],
            path: "Sources/NDBusCore",
            exclude: ["SharedMemoryABI.md"]
        ),
        .target(
            name: "NDBusVirtualMic",
            dependencies: ["NDBusCore"],
            path: "Sources/NDBusVirtualMic"
        ),
        .executableTarget(
            name: "NDBusApp",
            dependencies: ["NDBusCore", "NDBusVirtualMic"],
            path: "Sources/NDBusApp",
            resources: [.process("Resources")]
        ),
        .target(
            name: "CNDBusAllocProbe",
            path: "Tests/CNDBusAllocProbe"
        ),
        .testTarget(
            name: "NDBusCoreTests",
            dependencies: ["NDBusCore", "CNDBusAllocProbe"],
            path: "Tests/NDBusCoreTests"
        ),
        .testTarget(
            name: "NDBusVirtualMicTests",
            dependencies: ["NDBusVirtualMic"],
            path: "Tests/NDBusVirtualMicTests"
        ),
        .testTarget(
            name: "NDBusAppTests",
            dependencies: ["NDBusApp"],
            path: "Tests/NDBusAppTests"
        ),
    ]
)
