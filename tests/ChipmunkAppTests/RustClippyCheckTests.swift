import Foundation
import Testing
@testable import ChipmunkApp

struct RustClippyCheckTests {
    @Test func strictRustLintCannotBeConfusedWithNamedTestsOrAlteredArguments() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("Cargo.toml", "[package]\nname=\"fixture\"\nversion=\"0.1.0\"\nedition=\"2021\"\n")
        let root = try ProjectFolderScope(f.url)
        #expect(ProjectCheck.cargoClippy.isQualityCheck && !ProjectCheck.cargoClippy.supportsFilter)
        #expect(ProjectCheck.cargoClippy.process(in: root, filter: "test_exact") == nil)
        let observation = ProjectTestObservation.examine(requestID: UUID(), commandLine: "cargo clippy", runner: .cargoClippy,
            actualExit: 0, output: "Ran 10 tests\n10 passed; 0 failed\n")
        #expect(observation.execution == .unconfirmed)
        if let command = ProjectCheck.cargoClippy.process(in: root) {
            #expect(command.arguments == ["clippy", "--offline", "--all-targets", "--", "-D", "warnings"])
            #expect(ProjectCheck.permits(command, in: root))
            let altered = ProjectProcess(executable: command.executable, arguments: command.arguments + ["--fix"], directory: command.directory, projectScope: root)
            #expect(!ProjectCheck.permits(altered, in: root))
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CLIPPY_FIXTURE"] == "1"))
    func actualOfflineRustLintFailsThenReviewedSourceCorrectionPassesWithoutTests() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("Cargo.toml", "[package]\nname=\"chipmunk_clippy_fixture\"\nversion=\"0.1.0\"\nedition=\"2021\"\n")
        let broken = "pub fn is_ready(flag: bool) -> bool { if flag { true } else { false } }\n"
        try f.write("src/lib.rs", broken)
        let root = try ProjectFolderScope(f.url)
        let command = try #require(ProjectCheck.cargoClippy.process(in: root))
        let baseline = try await command.run()
        print("CLIPPY baseline exit=\(baseline.status)\n\(baseline.text)")
        #expect(baseline.status != 0)
        #expect(baseline.text.localizedCaseInsensitiveContains("needless_bool"))
        let before = try root.read("src/lib.rs")
        _ = try root.replace(ProjectEdit(file: before, replacement: "pub fn is_ready(flag: bool) -> bool { flag }\n"))
        let fixed = try await command.run()
        print("CLIPPY verified exit=\(fixed.status)\n\(fixed.text)")
        #expect(fixed.status == 0)
        let observation = ProjectTestObservation.examine(requestID: UUID(), commandLine: command.commandLine,
            runner: .cargoClippy, actualExit: fixed.status, output: fixed.text)
        #expect(observation.execution == .unconfirmed)
    }
}
