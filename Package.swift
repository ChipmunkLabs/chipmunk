// swift-tools-version: 5.10
import PackageDescription

// Chipmunk macOS app (Stage-0 Swift prototype).
//
// Organization for the future shared core (C++ or Rust, choice still open):
//   - ChipmunkCore: platform-independent logic (models, Ollama client,
//     session store). A shared core can sit beside or replace this target
//     without touching the UI.
//   - ChipmunkApp: SwiftUI interface only.
//   - ChipmunkCoreTests: unit tests for the core logic.
//
// SPM is used (not a hand-made .xcodeproj) so the app builds headlessly
// with `swift build` / `swift test`.

let package = Package(
    name: "Chipmunk",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ChipmunkCore", targets: ["ChipmunkCore"]),
        .executable(name: "Chipmunk", targets: ["ChipmunkApp"]),
    ],
    targets: [
        .target(name: "ChipmunkCore"),
        .executableTarget(name: "ChipmunkApp", dependencies: ["ChipmunkCore"]),
        .testTarget(name: "ChipmunkCoreTests", dependencies: ["ChipmunkCore"]),
    ]
)
