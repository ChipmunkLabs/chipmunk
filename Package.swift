// swift-tools-version: 5.10
import PackageDescription

// Chipmunk macOS app (Stage-0 Swift prototype).
//
// Organization for the future shared core (C++ or Rust, choice still open):
//   - ChipmunkCore: platform-independent logic (models, oMLX client,
//     session store). A shared core can sit beside or replace this target
//     without touching the UI.
//   - ChipmunkApp: SwiftUI interface only.
//   - ChipmunkCoreTests: unit tests for the core logic.
//   - ChipmunkAppTests: view-model orchestration tests through the real
//     ChatViewModel, SessionStoring, and OMLXClient.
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
    dependencies: [
        // Offline LaTeX typesetting for completed assistant replies.
        // Pinned to the release that was probed against the saved
        // Green's theorem equations and the reference fixture.
        .package(url: "https://github.com/mgriebling/SwiftMath.git", exact: "1.8.1"),
    ],
    targets: [
        .target(name: "ChipmunkCore"),
        .executableTarget(
            name: "ChipmunkApp",
            dependencies: [
                "ChipmunkCore",
                .product(name: "SwiftMath", package: "SwiftMath"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "ChipmunkCoreTests",
            dependencies: [
                "ChipmunkCore",
                .product(name: "SwiftMath", package: "SwiftMath"),
            ],
            path: "tests/ChipmunkCoreTests"
        ),
        .testTarget(
            name: "ChipmunkAppTests",
            dependencies: [
                "ChipmunkApp",
                "ChipmunkCore",
            ],
            path: "tests/ChipmunkAppTests"
        ),
    ]
)
