import Foundation
import Testing
@testable import ChipmunkApp

struct CatalogQualifiedIdentityTests {
    @Test func unrelatedRustModuleAndSwiftSuiteCannotSatisfyASelectedIdentity() {
        for wrong in ["test other::named ... ok", "test named ... ok", "test tests::named_extra ... ok"] {
            #expect(CatalogCheckReceipt.execution(.positive(1), runner: .cargo, sourcePath: "src/lib.rs",
                name: "named", output: wrong, rustQualified: "tests::named") == .unconfirmed)
        }
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .cargo, sourcePath: "src/lib.rs", name: "named",
            output: "test tests::named ... ok", rustQualified: "tests::named") == .positive(1))
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .cargo, sourcePath: "src/lib.rs", name: "named",
            output: "test tests::named ... ok") == .unconfirmed)
        for wrong in ["Test Case '-[OtherTarget.OtherSuite testExact]' passed (0.1 seconds).",
                      "✔ Test testExact() passed after 0.1 seconds."] {
            #expect(CatalogCheckReceipt.execution(.positive(1), runner: .swift, sourcePath: "Tests/SelectedTests/SelectedTests.swift",
                name: "testExact", output: wrong, swiftSuite: "SelectedTests.SelectedTests") == .unconfirmed)
        }
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .swift, sourcePath: "Tests/SelectedTests/SelectedTests.swift",
            name: "testExact", output: "Test Case '-[SelectedTests.SelectedTests testExact]' passed (0.1 seconds).",
            swiftSuite: "SelectedTests.SelectedTests") == .positive(1))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_QUALIFIED_CATALOG_LIVE"] == "1"))
    func actualRustSelectedTargetRefusesUndiscoveredNamesakeAndVerifiesExactRepair() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("Cargo.toml", "[package]\nname=\"qualified_fixture\"\nversion=\"0.1.0\"\nedition=\"2021\"\n")
        try f.write("src/lib.rs", "pub fn value() -> i32 { 1 }\n")
        for n in 0..<97 { try f.write("tests/aaa_\(n).rs", "// synthetic excluded candidate path\n") }
        try f.write("tests/zzz_namesake.rs", "#[test]\nfn named() { assert_eq!(1, 1); }\n")
        let selectedPath = "tests/selected.rs"
        let inactive = "#[cfg(any())]\n#[test]\nfn named() { assert_eq!(qualified_fixture::value(), 2); }\n"
        try f.write(selectedPath, inactive)
        let root = try ProjectFolderScope(f.url)
        let selected = try root.read(selectedPath)
        let check = try #require(ProjectCheck.cargo.catalogProcess(in: root, filter: "named", source: selected))
        #expect(check.arguments == ["test", "--offline", "--package", "qualified_fixture", "--test", "selected", "--", "named", "--exact"])
        #expect(ProjectCheck.permits(check, in: root))
        let empty = try await check.run()
        print("QUALIFIED RUST inactive selected exit=\(empty.status)\n\(empty.text)")
        let noProof = ProjectTestObservation.examine(requestID: UUID(), commandLine: check.commandLine, runner: .cargo,
            actualExit: empty.status, output: empty.text, reviewedSource: selected, reviewedName: "named")
        #expect(empty.status == 0 && noProof.execution != .positive(1))
        // Fresh source selection of the now active exact declaration.
        try f.write(selectedPath, inactive.replacingOccurrences(of: "#[cfg(any())]\n", with: ""))
        let active = try root.read(selectedPath)
        let activeCheck = try #require(ProjectCheck.cargo.catalogProcess(in: root, filter: "named", source: active))
        let failed = try await activeCheck.run()
        #expect(failed.status != 0)
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: activeCheck.commandLine, runner: .cargo,
            actualExit: failed.status, output: failed.text, reviewedSource: active, reviewedName: "named").execution == .positive(1))
        _ = try root.replace(ProjectEdit(file: root.read("src/lib.rs"), replacement: "pub fn value() -> i32 { 2 }\n"))
        let success = try await activeCheck.run()
        print("QUALIFIED RUST verified exit=\(success.status)\n\(success.text)")
        #expect(success.status == 0 && success.reviewedSourceUnchanged == true)
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: activeCheck.commandLine, runner: .cargo,
            actualExit: success.status, output: success.text, reviewedSource: active, reviewedName: "named").execution == .positive(1))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_QUALIFIED_CATALOG_LIVE"] == "1"))
    func actualSwiftPMExactXCTestSuiteRejectsUnselectedNamesake() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("Package.swift", """
            // swift-tools-version: 5.9
            import PackageDescription
            let package = Package(name: "QualifiedFixture", targets: [
                .target(name: "Fixture"),
                .testTarget(name: "SelectedTests", dependencies: ["Fixture"]),
                .testTarget(name: "OtherTests", dependencies: ["Fixture"])
            ])
            """)
        try f.write("Sources/Fixture/Fixture.swift", "public func fixtureValue() -> Int { 1 }\n")
        let path = "Tests/SelectedTests/SelectedTests.swift"
        try f.write(path, """
            import XCTest
            import Fixture
            final class SelectedTests: XCTestCase {
                func testExact() { XCTAssertEqual(Fixture.fixtureValue(), 2) }
            }
            """)
        try f.write("Tests/OtherTests/OtherTests.swift", """
            import XCTest
            final class OtherTests: XCTestCase {
                func testExact() { XCTFail("unselected namesake") }
            }
            """)
        let root = try ProjectFolderScope(f.url), source = try root.read(path)
        let check = try #require(ProjectCheck.swift.catalogProcess(in: root, filter: "testExact", source: source))
        #expect(check.arguments.last == #"^SelectedTests\.SelectedTests\/testExact$"#)
        #expect(ProjectCheck.permits(check, in: root))
        let failed = try await check.run()
        print("QUALIFIED SWIFT baseline exit=\(failed.status)\n\(failed.text)")
        #expect(failed.status != 0 && !failed.text.contains("unselected namesake"))
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: check.commandLine, runner: .swift,
            actualExit: failed.status, output: failed.text, reviewedSource: source, reviewedName: "testExact").execution == .positive(1))
        _ = try root.replace(ProjectEdit(file: root.read("Sources/Fixture/Fixture.swift"), replacement: "public func fixtureValue() -> Int { 2 }\n"))
        let fixed = try await check.run()
        print("QUALIFIED SWIFT verified exit=\(fixed.status)\n\(fixed.text)")
        #expect(fixed.status == 0 && fixed.reviewedSourceUnchanged == true)
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: check.commandLine, runner: .swift,
            actualExit: fixed.status, output: fixed.text, reviewedSource: source, reviewedName: "testExact").execution == .positive(1))
    }
}
