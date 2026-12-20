// swift-tools-version: 5.10
import PackageDescription

// CLT-only verification harness for ChipmunkCore.
//
// `swift test` (Swift Testing) and the SwiftUI app require full Xcode,
// which is not installed on this machine. This executable runs the same
// checks as Tests/ChipmunkCoreTests with plain assertions so core behavior
// is verified with Command Line Tools alone:
//
//     swift run --package-path Tools/core-smoke
//
// The real test suite remains Tests/ChipmunkCoreTests for Xcode.

let package = Package(
    name: "core-smoke",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../.."),
    ],
    targets: [
        .executableTarget(
            name: "core-smoke",
            dependencies: [
                .product(name: "ChipmunkCore", package: "Chipmunk"),
            ]
        ),
    ]
)
