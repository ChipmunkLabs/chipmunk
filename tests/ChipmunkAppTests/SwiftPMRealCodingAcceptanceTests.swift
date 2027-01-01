import Foundation
import Testing
@testable import ChipmunkApp

/// A self-contained package with no package dependencies or user files.
/// Opt-in because the first Swift compiler invocation can be expensive.
@MainActor
struct SwiftPMRealCodingAcceptanceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_SWIFT_FIXTURE"] == "1"))
    func actualLocalSwiftPMNamedFailureReviewedCorrectionPassAndNoMatch() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("Package.swift", """
            // swift-tools-version: 5.9
            import PackageDescription

            let package = Package(
                name: "ChipmunkSwiftFixture",
                targets: [
                    .target(name: "Arithmetic"),
                    .testTarget(name: "ArithmeticTests", dependencies: ["Arithmetic"])
                ]
            )
            """)
        let broken = "public func add(_ a: Int, _ b: Int) -> Int { a - b }\n"
        let corrected = "public func add(_ a: Int, _ b: Int) -> Int { a + b }\n"
        try fixture.write("Sources/Arithmetic/Arithmetic.swift", broken)
        try fixture.write("Tests/ArithmeticTests/ArithmeticTests.swift", """
            import XCTest
            import Arithmetic

            final class ArithmeticTests: XCTestCase {
                func testNamedRegression() {
                    XCTAssertEqual(Arithmetic.add(2, 3), 5)
                }

                func testNotSelected() {
                    XCTFail("A different test must not execute")
                }
            }
            """)

        let root = try ProjectFolderScope(fixture.url)
        let path = "Sources/Arithmetic/Arithmetic.swift"
        let command = try #require(ProjectCheck.swift.process(in: root, filter: "testNamedRegression"))
        #expect(command.arguments == ["test", "--filter", "testNamedRegression"])
        #expect(ProjectCheck.permits(command, in: root))
        func observed(_ result: ProjectProcess.Result) -> ProjectTestObservation.Execution {
            ProjectTestObservation.examine(requestID: UUID(), commandLine: command.commandLine,
                                           runner: .swift, actualExit: result.status, output: result.text).execution
        }

        let baseline = try await command.run()
        print("SwiftPM baseline exit \(baseline.status):\n" + baseline.text)
        #expect(baseline.status != 0)
        #expect(observed(baseline) == .positive(1))
        #expect(baseline.text.contains("testNamedRegression"))
        #expect(!baseline.text.contains("A different test must not execute"))

        let original = try root.read(path)
        let edit = try ProjectEdit(file: original, replacement: corrected)
        #expect(edit.patch.text.contains("-public func add") && edit.patch.text.contains("+public func add"))
        #expect(try root.read(path).sameVersion(as: original))
        let applied = try root.replace(edit)
        #expect(applied.text == corrected && applied.id == path)

        // Rerun exactly the same fixed named check, with no clean/build
        // workaround. This also guards the fresh source-mtime requirement.
        let verified = try await command.run()
        print("SwiftPM verification exit \(verified.status):\n" + verified.text)
        #expect(verified.status == 0)
        #expect(observed(verified) == .positive(1))
        #expect(verified.text.contains("testNamedRegression"))
        #expect(!verified.text.contains("A different test must not execute"))
        #expect(try root.read(path).sameVersion(as: applied))

        let missing = try #require(ProjectCheck.swift.process(in: root, filter: "testDefinitelyNotPresent"))
        let none = try await missing.run()
        print("SwiftPM no-match exit \(none.status):\n" + none.text)
        let execution = ProjectTestObservation.examine(requestID: UUID(), commandLine: missing.commandLine,
                                                       runner: .swift, actualExit: none.status, output: none.text).execution
        #expect(execution == .noTests || execution == .unconfirmed)
        if none.text.localizedCaseInsensitiveContains("no matching test cases") ||
            none.text.localizedCaseInsensitiveContains("Executed 0 tests") {
            #expect(execution == .noTests)
        }
    }
}
