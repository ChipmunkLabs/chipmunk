import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectReviewedDeclarationTests {
    @Test func exactReviewedSourceDoesNotDependOnAnInstalledProjectRunner() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let body = "import test from 'node:test';\ntest('ExactCandidate', () => {});\n"
        try f.write("isolated.test.js", body)
        // No package.json: full native Node check intentionally cannot
        // construct an executable recipe, but source review is independent.
        let index = ProjectIndex(root: try ProjectFolderScope(f.url), entries: [.init(id: "isolated.test.js")])
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first)
        let reviewed = try catalog.reviewedDeclaration(candidate, index: index)
        #expect(reviewed.id == "isolated.test.js" && reviewed.text == body)
        #expect(candidate.runner == .nodeTest && candidate.line == 2)
        #expect(throws: ProjectProblem.self) { try catalog.selection(candidate, index: index) }
        let wrong = ProjectTestCatalog.Candidate(path: candidate.path, line: 1, name: candidate.name, runner: candidate.runner)
        #expect(throws: ProjectProblem.self) { try catalog.reviewedDeclaration(wrong, index: index) }
        try f.write(candidate.path, body + "// changed\n")
        #expect(throws: ProjectProblem.self) { try catalog.reviewedDeclaration(candidate, index: index) }
    }

    @Test func duplicateInSameDeclarationHeavyFileRemainsAmbiguousBeyondPageBoundary() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let one = "import test from 'node:test';\ntest('Repeated', () => {});\n"
        let many = (0..<410).map { "test('Unrelated\($0)', () => {});" }.joined(separator: "\n")
        try f.write("many.test.js", one + many + "\ntest('Repeated', () => {});\n")
        let index = ProjectIndex(root: try ProjectFolderScope(f.url), entries: [.init(id: "many.test.js")])
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first { $0.name == "Repeated" })
        #expect(catalog.duplicates(of: candidate) == 1 && catalog.continuation != nil)
        #expect(throws: ProjectProblem.self) { try catalog.reviewedDeclaration(candidate, index: index) }
    }

    @Test func exactPythonDifferentPathsMayShareBasenameAndMethodWhileSameFileRemainsUnique() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let first = "Tests/A/test_values.py", second = "Tests/B/test_values.py"
        try f.write(first, "import unittest\nclass Values(unittest.TestCase):\n    def test_same(self): self.assertEqual(1, 1)\n")
        try f.write(second, "import unittest\nclass Values(unittest.TestCase):\n    def test_same(self): self.fail('other path')\n")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: first), ProjectEntry(id: second)], partial: false)
        let catalog = try ProjectTestCatalog.load(index: index)
        let selected = try #require(catalog.entries.first { $0.path == first })
        #expect(catalog.duplicates(of: selected) == 2)
        #expect(try catalog.reviewedDeclaration(selected, index: index).id == first)
        #expect(try catalog.reviewedDeclaration(selected, index: index).text.contains("assertEqual"))
        #expect(IsolatedPythonSuiteSuggestion.suggest(source: try root.read(first), candidate: selected) == "Values")
    }

}
