// swift-tools-version: 5.10
import PackageDescription

// Live verification harness for ChipmunkCore against a real Ollama server.
// Requires a local Ollama at http://127.0.0.1:11434 (override with
// CHIPMUNK_OLLAMA_HOST). Checks that need a server report SKIP when it is
// unreachable; real failures exit non-zero.
//
//     swift run --package-path Tools/core-live
//
// This verifies the Swift client end-to-end (health, discovery, streaming,
// unknown-model error) with Command Line Tools alone. The SwiftUI app and
// `swift test` still require full Xcode.

let package = Package(
    name: "core-live",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../.."),
    ],
    targets: [
        .executableTarget(
            name: "core-live",
            dependencies: [
                .product(name: "ChipmunkCore", package: "Chipmunk"),
            ]
        ),
    ]
)
