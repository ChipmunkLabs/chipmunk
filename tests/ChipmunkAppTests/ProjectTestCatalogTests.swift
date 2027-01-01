import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectTestCatalogTests {
    private func indexed(_ project: ScratchProject, paths: [String], partial: Bool = false) throws -> ProjectIndex {
        .init(root: try ProjectFolderScope(project.url), entries: paths.map { ProjectEntry(id: $0) }, partial: partial)
    }

    @Test func boundedLanguageHeuristicsOnlyInspectIndexedSupportedTestFiles() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Tests/MathTests.swift", """
            import Testing
            @Test func adds() {}
            // func testCommented() {}
            func testXCTest() {}
            func helper() {}
            """)
        try f.write("test_math.py", "import unittest\nclass Math(unittest.TestCase):\n    def test_add(self): pass\n    def helper(self): pass\n")
        try f.write("src/lib.rs", "#[test]\nfn checks_math() {}\nfn helper() {}\n")
        try f.write("math_test.go", "package fixture\nfunc TestAnswer(t *testing.T) {}\n")
        try f.write("math.test.js", "import test from 'node:test';\ntest('ExactAddition', () => {});\n")
        try f.write("other.test.js", "test('JestOnly', () => {});\n")
        try f.write("src/main.js", "import test from 'node:test';\ntest('NotATestFile', () => {});\n")
        let paths = ["Tests/MathTests.swift", "test_math.py", "src/lib.rs", "math_test.go", "math.test.js", "other.test.js", "src/main.js", ".git/hidden_test.py"]
        let catalog = try ProjectTestCatalog.load(index: indexed(f, paths: paths))
        #expect(Set(catalog.entries.map(\.name)) == ["adds", "testXCTest", "test_add", "checks_math", "TestAnswer", "ExactAddition"])
        #expect(catalog.entries.first(where: { $0.name == "adds" })?.line == 2)
        #expect(catalog.entries.first(where: { $0.name == "ExactAddition" })?.runner == .nodeTest)
        #expect(!catalog.snapshots.keys.contains("src/main.js"))
        #expect(!catalog.snapshots.keys.contains(".git/hidden_test.py"))
    }

    @Test func testFolderWithLeadingCombiningFilenameStillReachesScopedDiscovery() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let name = "tests/\u{0301}Fixture.swift"
        try f.write(name, "import XCTest\nfinal class Values: XCTestCase {\n    func testExact() {}\n}\n")
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let catalog = try await ProjectTestCatalog.loadReviewed(index: index, scope: .init(path: "tests", language: .swift))
        let candidate = try #require(catalog.entries.first)
        #expect(CodingExactPath.same(candidate.path, name) && candidate.name == "testExact")
        #expect(try catalog.reviewedDeclaration(candidate, index: index).sameVersion(as: root.read(name)))
    }

    @Test func rawTestCandidateIdentityAndCapturedSnapshotLookupNeverAliasCanonicalSpellings() throws {
        let a = "test_Café.py", b = "test_Cafe\u{301}.py"
        #expect(a == b && !CodingExactPath.same(a, b))
        let first = ProjectFile(id: a, text: "def test_example(): pass", device: 1, inode: 2, mode: 33188, modifiedSeconds: 3, modifiedNanos: 4)
        let second = ProjectFile(id: b, text: first.text, device: 1, inode: 3, mode: 33188, modifiedSeconds: 3, modifiedNanos: 4)
        var snapshots = ProjectTestCatalog.Snapshots()
        snapshots[a] = first
        #expect(snapshots[b] == nil)
        snapshots[b] = second
        #expect(snapshots.count == 2 && snapshots[a]?.sameVersion(as: first) == true && snapshots[b]?.sameVersion(as: second) == true)
        let x = ProjectTestCatalog.Candidate(path: a, line: 1, name: "test_example", runner: .python)
        let y = ProjectTestCatalog.Candidate(path: b, line: 1, name: "test_example", runner: .python)
        #expect(x.id == y.id && x.identityKey != y.identityKey && x != y)
    }

    @Test func duplicateNamesAndIndexVersionAreVisibleAndSourceDriftRefusesReview() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let body = "import test from 'node:test';\ntest('Duplicate', () => {});\n"
        try f.write("package.json", #"{"name":"fixture","private":true,"type":"module"}"#)
        try f.write("one.test.js", body); try f.write("two.test.js", body)
        let index = try indexed(f, paths: ["one.test.js", "two.test.js", "package.json"])
        let catalog = try ProjectTestCatalog.load(index: index)
        let selected = try #require(catalog.entries.first)
        #expect(catalog.duplicates(of: selected) == 2)
        #expect(try catalog.source(selected, index: index).text == body)
        let next = try indexed(f, paths: ["one.test.js", "two.test.js", "package.json"])
        #expect(throws: ProjectProblem.self) { try catalog.source(selected, index: next) }
        try f.write(selected.path, body + "// changed\n")
        #expect(throws: ProjectProblem.self) { try catalog.source(selected, index: index) }
    }

    @Test func candidateCapStopsAtBoundWithoutRunningCode() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let body = "import test from 'node:test';\n" + (0..<420).map { "test('Case\($0)', () => {});" }.joined(separator: "\n")
        try f.write("many.test.js", body)
        let catalog = try ProjectTestCatalog.load(index: indexed(f, paths: ["many.test.js"]))
        #expect(catalog.entries.count == ProjectTestCatalog.maxCandidates && catalog.partial)
        #expect(catalog.inspectedFiles == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_NODE_NAMED_FIXTURE"] == "1"))
    func actualCatalogCheckBindsExactTestSourceAndObservesDuringRunDrift() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("package.json", #"{"name":"fixture","private":true,"type":"module"}"#)
        try f.write("drift.test.js", """
            import test from 'node:test';
            import { appendFileSync } from 'node:fs';
            test('SourceDrift', () => appendFileSync(new URL(import.meta.url), '\\n// synthetic change'));
            """)
        try f.write("other.test.js", "import test from 'node:test'; test('SourceDrift', () => { throw Error('unselected duplicate'); });")
        let index = try indexed(f, paths: ["package.json", "drift.test.js", "other.test.js"])
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first { $0.path == "drift.test.js" })
        let selection = try catalog.selection(candidate, index: index)
        #expect(selection.command.reviewedCheckSource?.sameVersion(as: selection.file) == true)
        #expect(selection.command.arguments.suffix(2) == ["--", "./drift.test.js"])
        #expect(ProjectCheck.permits(selection.command, in: index.root))
        let result = try await selection.command.run()
        #expect(result.status == 0 && result.reviewedSourceUnchanged == false)
        #expect(!result.text.contains("unselected duplicate"))
        #expect(!ProjectCheck.permits(selection.command, in: index.root))
        await #expect(throws: ProjectProblem.self) { try await selection.command.run() }
        #expect(throws: ProjectProblem.self) { try catalog.selection(candidate, index: index) }
    }
    @Test func genericPositiveCountsCannotProveADifferentNamedDeclaration() {
        let fake = "test_other (test_values.Values.test_other) ... ok\nRan 1 test in 0.001s\nOK"
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .python, sourcePath: "test_values.py", name: "test_values", output: fake) == .unconfirmed)
        let correct = "test_values (test_values.Values.test_values) ... ok\nRan 1 test in 0.001s\nOK"
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .python, sourcePath: "test_values.py", name: "test_values", output: correct) == .unconfirmed)
        let recentPython = "test_values (test_values.Values) ... ok"
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .python, sourcePath: "test_values.py", name: "test_values", output: recentPython) == .unconfirmed)
        let wrongFile = "test_values (different.Values.test_values) ... ok\nRan 1 test in 0.001s\nOK"
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .python, sourcePath: "test_values.py", name: "test_values", output: wrongFile) == .unconfirmed)
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .cargo, sourcePath: "src/lib.rs", name: "named", output: "test tests::named_extra ... ok", rustQualified: "tests::named") == .unconfirmed)
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .cargo, sourcePath: "src/lib.rs", name: "named", output: "test tests::named ... ok", rustQualified: "tests::named") == .positive(1))
        #expect(CatalogCheckReceipt.execution(.positive(2), runner: .go, sourcePath: "foo_test.go", name: "TestExact", output: "--- PASS: TestExact (0.00s)\n--- PASS: TestExactOther (0.00s)") == .positive(1))
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .swift, sourcePath: "Tests/MathTests.swift", name: "testExact", output: "Test Case '-[MathTests.MathTests testExact]' passed (0.001 seconds).", swiftSuite: "MathTests.MathTests") == .positive(1))
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .dotnet, sourcePath: "Test.cs", name: "TestExact", output: "Passed: 1") == .unconfirmed)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CATALOG_LIVE"] == "1"))
    func actualPythonCatalogReceivesExactVerboseMethodAndModuleEvidence() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("test_math_fixture.py", """
            \u{feff}import unittest
            class Values(unittest.TestCase):
                def test_named(self): self.assertEqual(2 + 3, 5)
                def test_unrelated(self): self.fail('unselected test')
            """)
        try f.write("test_other_fixture.py", "import unittest\nclass Other(unittest.TestCase):\n    def test_named(self): self.fail('different file')\n")
        try f.write("nested/__init__.py", "")
        try f.write("nested/test_math_fixture.py", "import unittest\nclass Values(unittest.TestCase):\n    def test_named(self): self.fail('nested same basename')\n")
        let index = try indexed(f, paths: ["test_math_fixture.py", "test_other_fixture.py", "nested/test_math_fixture.py"])
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first { $0.name == "test_named" && $0.path == "test_math_fixture.py" })
        let selected = try catalog.selection(candidate, index: index)
        #expect(Array(selected.command.arguments.prefix(3)) == ["-I", "-B", "-c"])
        #expect(Array(selected.command.arguments[5...7]) == ["test_math_fixture.py", "Values", "test_named"])
        #expect(selected.command.arguments.last == CatalogPythonIdentity.sourceDigest(selected.file))
        #expect(selected.file.text.unicodeScalars.first?.value == 0xFEFF)
        #expect(ProjectCheck.permits(selected.command, in: index.root))
        let result = try await selected.command.run()
        print("CATALOG PYTHON exit=\(result.status)\n\(result.text)")
        #expect(result.status == 0 && result.reviewedSourceUnchanged == true)
        let observation = ProjectTestObservation.examine(requestID: UUID(), commandLine: selected.command.commandLine,
            runner: candidate.runner, actualExit: result.status, output: result.text,
            reviewedSource: selected.file, reviewedName: candidate.name)
        #expect(observation.execution == .positive(1))
        #expect(!result.text.contains("unselected test") && !result.text.contains("different file") &&
                !result.text.contains("nested same basename"))
        #expect(result.text.contains("CHIPMUNK_NAMED_UNITTEST_RECEIPT:"))
        let generic = "test_named (Values.test_named) ... ok\nRan 1 test\nOK"
        let unconfirmed = ProjectTestObservation.examine(requestID: UUID(), commandLine: selected.command.commandLine,
            runner: candidate.runner, actualExit: 0, output: generic, reviewedSource:selected.file, reviewedName:candidate.name)
        #expect(unconfirmed.execution == .unconfirmed)
    }

}
