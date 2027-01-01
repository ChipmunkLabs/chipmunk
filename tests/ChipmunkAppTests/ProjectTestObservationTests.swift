import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectTestObservationTests {
    private func observe(_ runner: ProjectCheck, _ output: String, exit: Int32 = 0) -> ProjectTestObservation.Execution {
        ProjectTestObservation.examine(requestID: UUID(), commandLine: "fixture", runner: runner,
                                       actualExit: exit, output: output).execution
    }

    @Test func exitZeroAloneDoesNotProveTestsRan() {
        #expect(observe(.python, "Ran 0 tests in 0.000s\nOK") == .noTests)
        #expect(observe(.python, "Ran 1 test in 0.001s\nOK (skipped=1)") == .noTests)
        #expect(observe(.python, "Ran 1 test in 0.001s\nOK") == .positive(1))
        #expect(observe(.cargo, "running 1 test\ntest result: ok. 0 passed; 0 failed; 1 ignored;") == .noTests)
        #expect(observe(.cargo, "running 0 tests\ntest result: ok. 0 passed; 0 failed; 0 ignored;\nrunning 2 tests\ntest result: ok. 2 passed; 0 failed; 0 ignored;") == .positive(2))
        #expect(observe(.go, "ok fixture [no tests to run]") == .noTests)
        #expect(observe(.go, "=== RUN   TestA\n--- SKIP: TestA (0.00s)\nPASS") == .noTests)
        #expect(observe(.go, "=== RUN   TestA\n--- PASS: TestA (0.00s)\nPASS") == .positive(1))
        #expect(observe(.dotnet, "No test matches the given testcase filter") == .noTests)
        #expect(observe(.dotnet, "Failed: 0, Passed: 0, Skipped: 1, Total: 1") == .noTests)
        #expect(observe(.maven, "Tests run: 3, Failures: 0, Errors: 0, Skipped: 3") == .noTests)
        #expect(observe(.pytest, "collected 0 items") == .noTests)
        #expect(observe(.npm, "# tests 2\n# pass 0\n# fail 0\n# skipped 2") == .noTests)
        #expect(observe(.gradle, "BUILD SUCCESSFUL") == .unconfirmed)
        #expect(observe(.gradle, "3 tests completed, 3 skipped") == .noTests)
        #expect(observe(.gradle, "3 tests completed, 1 failed, 2 skipped") == .positive(1))
        #expect(observe(.gradle, "Tests run: 2, Failures: 0, Errors: 0, Skipped: 2") == .noTests)
        #expect(observe(.cargo, "running 2 tests") == .unconfirmed)
        #expect(observe(.swift, "Executed 1 test, with 1 test skipped and 0 failures (0 unexpected)") == .noTests)
        #expect(observe(.swift, "Executed 3 tests, with 3 tests skipped and 0 failures\nExecuted 2 tests, with 0 failures") == .positive(2))
        #expect(observe(.dotnetBuild, "Build succeeded.") == .unconfirmed)
        #expect(observe(.swift, "➜ Test onlyFixture() skipped.\n✔ Test run with 1 test in 1 suite passed") == .noTests)
        #expect(observe(.swift, "Executed 0 tests\n✔ Test actualFixture() passed after 0.001 seconds.") == .positive(1))
    }

    @Test func newNamedRunnerArgumentsAreExactAndRejectAmbiguousManifest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let root = try ProjectFolderScope(dir)
        try Data("<Project/>".utf8).write(to: dir.appendingPathComponent("Tests.csproj"))
        try Data("[pytest]\n".utf8).write(to: dir.appendingPathComponent("pytest.ini"))
        #expect(ProjectCheck.dotnetManifest(in: root) == "Tests.csproj")
        if let command = ProjectCheck.dotnet.process(in: root, filter: "TestExample") {
            #expect(command.arguments == ["test", "./Tests.csproj", "--no-restore", "--filter", "FullyQualifiedName~TestExample"])
            #expect(ProjectCheck.permits(command, in: root))
        }
        if let command = ProjectCheck.dotnetBuild.process(in: root) {
            #expect(command.arguments == ["build", "./Tests.csproj", "--no-restore"])
            #expect(!ProjectCheck.dotnetBuild.supportsFilter && ProjectCheck.permits(command, in: root))
        }
        if let command = ProjectCheck.pytest.process(in: root, filter: "test_example") {
            #expect(command.arguments == ["-m", "pytest", "-p", "no:cacheprovider", "-k", "test_example"])
            #expect(ProjectCheck.permits(command, in: root))
        }
        if let command = ProjectCheck.cargo.process(in: root, filter: "named_test") {
            #expect(command.arguments == ["test", "--offline", "named_test"])
            #expect(ProjectCheck.permits(command, in: root))
        }
        if let command = ProjectCheck.go.process(in: root, filter: "TestSafe") {
            #expect(command.arguments == ["test", "-count=1", "-v", "-run", "TestSafe", "./..."])
            #expect(command.offlineGo && ProjectCheck.permits(command, in: root))
            #expect(command.commandLine.hasPrefix("GOENV=off GONOPROXY=none GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local "))
        }
        #expect(ProjectCheck.pytest.process(in: root, filter: "x or y") == nil)
        #expect(ProjectCheck.dotnet.process(in: root, filter: "x|y") == nil)
        try Data("<Project/>".utf8).write(to: dir.appendingPathComponent("Another.csproj"))
        #expect(ProjectCheck.dotnetManifest(in: root) == nil)
        #expect(ProjectCheck.dotnet.process(in: root) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_RUST_FIXTURE"] == "1"))
    func actualOfflineRustNamedCheckFailsRepairsPassesAndZeroMatchIsNotProof() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data("""
            [package]
            name = "chipmunk_rust_fixture"
            version = "0.1.0"
            edition = "2021"
            """.utf8).write(to: dir.appendingPathComponent("Cargo.toml"))
        let bad = "pub fn add(a:i32,b:i32)->i32 { a-b }\n#[cfg(test)] mod tests { use super::*; #[test] fn named_test(){assert_eq!(add(2,3),5);} }\n"
        try Data(bad.utf8).write(to: dir.appendingPathComponent("src/lib.rs"))
        let root = try ProjectFolderScope(dir)
        let check = try #require(ProjectCheck.cargo.process(in: root, filter: "named_test"))
        let baseline = try await check.run()
        #expect(baseline.status != 0)
        #expect(observe(.cargo, baseline.text, exit: baseline.status) == .positive(1))
        let file = try root.read("src/lib.rs")
        let updated = try root.replace(ProjectEdit(file: file, replacement: bad.replacingOccurrences(of: "a-b", with: "a+b")))
        #expect(updated.modifiedSeconds != file.modifiedSeconds || updated.modifiedNanos != file.modifiedNanos)
        let verified = try await check.run()
        print("Offline Rust fixture repaired exit:", verified.status, verified.text)
        #expect(verified.status == 0 && observe(.cargo, verified.text) == .positive(1))
        let noMatch = try #require(ProjectCheck.cargo.process(in: root, filter: "not_a_test"))
        let empty = try await noMatch.run()
        #expect(empty.status == 0 && observe(.cargo, empty.text) == .noTests)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_DOTNET_FIXTURE"] == "1"))
    func actualDotnetOfflineBuildFailsThenRepairsWithoutClaimingTests() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("""
            <Project Sdk="Microsoft.NET.Sdk">
              <PropertyGroup><TargetFramework>net9.0</TargetFramework><NuGetAudit>false</NuGetAudit></PropertyGroup>
            </Project>
            """.utf8).write(to: dir.appendingPathComponent("Fixture.csproj"))
        try Data("<configuration><packageSources><clear /></packageSources></configuration>".utf8)
            .write(to: dir.appendingPathComponent("NuGet.Config"))
        let bad = "public static class Calculator { public static int Value() => missing; }"
        try Data(bad.utf8).write(to: dir.appendingPathComponent("Calculator.cs"))
        let root = try ProjectFolderScope(dir)
        let check = try #require(ProjectCheck.dotnetBuild.process(in: root))
        // Disposable fixture only, no package dependencies and explicitly
        // empty package sources. The app's build runner never auto-restores.
        let prepare = ProjectProcess(executable: check.executable,
            arguments: ["restore", "./Fixture.csproj", "--configfile", "./NuGet.Config", "-p:NuGetAudit=false"],
            directory: root.url, projectScope: root)
        let restored = try await prepare.run()
        try #require(restored.status == 0)
        let baseline = try await check.run()
        #expect(baseline.status != 0)
        #expect(baseline.text.contains("missing"))
        let file = try root.read("Calculator.cs")
        _ = try root.replace(ProjectEdit(file: file, replacement: bad.replacingOccurrences(of: "missing", with: "42")))
        let verified = try await check.run()
        #expect(verified.status == 0)
        #expect(observe(.dotnetBuild, verified.text) == .unconfirmed)
    }

}
