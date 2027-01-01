import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct QualityCheckPresetTests {
    @Test func qualityPresetsNeverClaimTestsEvenWithMisleadingOutput() {
        for runner in [ProjectCheck.dotnetBuild, .swiftBuild, .cargoCheck, .goVet] {
            #expect(runner.isQualityCheck && !runner.supportsFilter)
            let result = ProjectTestObservation.examine(requestID: UUID(), commandLine: "fixed quality preset", runner: runner,
                actualExit: 0, output: "Executed 99 tests\n# tests 99\nRan 99 tests\n99 passed; 0 failed\n")
            #expect(result.execution == .unconfirmed)
        }
        #expect(!ProjectCheck.swift.isQualityCheck && ProjectCheck.nodeTest.supportsFilter)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_QUALITY_FIXTURE"] == "1"))
    func realSwiftBuildFailureReviewedEditAndBuildSuccessWithoutTestClaim() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        try project.write("Package.swift", """
            // swift-tools-version: 5.9
            import PackageDescription
            let package = Package(name: "QualityFixture", targets: [.target(name: "Fixture")])
            """)
        let source = "Sources/Fixture/Fixture.swift"
        let broken = "public func answer() -> Int { missing }\n"
        try project.write(source, broken)
        let root = try ProjectFolderScope(project.url)
        let command = try #require(ProjectCheck.swiftBuild.process(in: root))
        #expect(command.arguments == ["build", "--disable-automatic-resolution"])
        #expect(ProjectCheck.permits(command, in: root))
        #expect(ProjectCheck.swiftBuild.process(in: root, filter: "testName") == nil)
        let initial = try await command.run()
        print("SWIFT QUALITY baseline exit=\(initial.status)\n\(initial.text)")
        #expect(initial.status != 0 && initial.text.contains("missing"))
        _ = try root.replace(ProjectEdit(file: root.read(source), replacement: broken.replacingOccurrences(of: "missing", with: "42")))
        let checked = try await command.run()
        print("SWIFT QUALITY verified exit=\(checked.status)\n\(checked.text)")
        #expect(checked.status == 0)
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: command.commandLine,
            runner: .swiftBuild, actualExit: checked.status, output: checked.text).execution == .unconfirmed)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_QUALITY_FIXTURE"] == "1"))
    func realOfflineCargoCheckFailsThenRepairsWithoutTestClaim() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        try project.write("Cargo.toml", """
            [package]
            name = "chipmunk_quality_fixture"
            version = "0.1.0"
            edition = "2021"
            """)
        let source = "src/lib.rs"
        let broken = "pub fn answer() -> i32 { missing }\n"
        try project.write(source, broken)
        let root = try ProjectFolderScope(project.url)
        let command = try #require(ProjectCheck.cargoCheck.process(in: root))
        #expect(command.arguments == ["check", "--offline", "--all-targets"])
        #expect(ProjectCheck.permits(command, in: root))
        let initial = try await command.run()
        print("RUST QUALITY baseline exit=\(initial.status)\n\(initial.text)")
        #expect(initial.status != 0 && initial.text.contains("missing"))
        _ = try root.replace(ProjectEdit(file: root.read(source), replacement: broken.replacingOccurrences(of: "missing", with: "42")))
        let checked = try await command.run()
        print("RUST QUALITY verified exit=\(checked.status)\n\(checked.text)")
        #expect(checked.status == 0)
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: command.commandLine,
            runner: .cargoCheck, actualExit: checked.status, output: checked.text).execution == .unconfirmed)
    }
}
