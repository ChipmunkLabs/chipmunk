import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectTestCatalogPagingTests {
    private func indexed(_ project: ScratchProject, paths: [String], partial: Bool = false) throws -> ProjectIndex {
        .init(root: try ProjectFolderScope(project.url), entries: paths.map { ProjectEntry(id: $0) }, partial: partial)
    }

    @Test func tailAfter96FilesIsReachableAndQueryScopeReadsOnlyMatchingPaths() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        var paths: [String] = []
        for number in 0..<115 {
            let path = "Tests/test_" + String(format: "%03d", number) + ".py"
            let name = "test_case_" + String(format: "%03d", number)
            try f.write(path, "import unittest\nclass Fixture(unittest.TestCase):\n    def \(name)(self): self.assertEqual(1, 1)\n")
            paths.append(path)
        }
        let index = try indexed(f, paths: paths)
        let first = try ProjectTestCatalog.load(index: index)
        #expect(first.entries.count == 96 && first.inspectedFiles == 96 && first.totalFiles == 115)
        #expect(first.partial && first.startFile == 0 && first.endFile == 96)
        #expect(!first.entries.contains { $0.path == paths.last! })
        let next = try #require(first.continuation)
        let last = try ProjectTestCatalog.load(index: index, cursor: next)
        #expect(last.startFile == 96 && last.endFile == 115 && last.entries.count == 19)
        #expect(last.continuation == nil && !last.partial)
        #expect(Set((first.entries + last.entries).map(\.path)) == Set(paths))
        let selected = try #require(last.entries.last)
        #expect(selected.path == paths.last && selected.name == "test_case_114")
        #expect(try last.source(selected, index: index).id == selected.path)
        #expect(throws: ProjectProblem.self) { try first.source(selected, index: index) }
        let scope = ProjectTestCatalog.Scope(path: "Tests/test_114.py", name: "case_114", language: .python)
        let scoped = try ProjectTestCatalog.load(index: index, scope: scope)
        #expect(scoped.totalFiles == 1 && scoped.attemptedFiles == 1 && scoped.inspectedFiles == 1)
        #expect(scoped.entries == [selected] && scoped.continuation == nil)
        #expect(throws: ProjectProblem.self) { try ProjectTestCatalog.load(index: index, scope: scope, cursor: next) }
        let fresh = try indexed(f, paths: paths)
        #expect(throws: ProjectProblem.self) { try ProjectTestCatalog.load(index: fresh, cursor: next) }
        var altered = index
        altered.entries.removeLast()
        #expect(throws: ProjectProblem.self) { try ProjectTestCatalog.load(index: altered, cursor: next) }
        let outside = try ProjectTestCatalog.load(index: index, scope: .init(path: "../private"))
        #expect(outside.totalFiles == 0 && outside.attemptedFiles == 0 && outside.entries.isEmpty)
    }

    @Test func declarationHeavyFileContinuesAtExactVersionAndNameFilterReachesTail() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let body = "import test from 'node:test';\n" + (0..<450).map {
            "test('Case\($0)', () => {});"
        }.joined(separator: "\n")
        try f.write("many.test.js", body)
        let index = try indexed(f, paths: ["many.test.js"])
        let first = try ProjectTestCatalog.load(index: index)
        #expect(first.entries.count == 400 && first.endFile == 1 && first.totalFiles == 1)
        let next = try #require(first.continuation)
        let last = try ProjectTestCatalog.load(index: index, cursor: next)
        #expect(last.entries.count == 50 && last.entries.first?.name == "Case400")
        #expect(last.entries.last?.name == "Case449" && last.continuation == nil)
        #expect(Set((first.entries + last.entries).map(\.id)).count == 450)
        let name = try ProjectTestCatalog.load(index: index, scope: .init(name: "Case449"))
        #expect(name.entries.map(\.name) == ["Case449"] && name.continuation == nil)
        try f.write("many.test.js", body + "\n// distinct version")
        #expect(throws: ProjectProblem.self) { try ProjectTestCatalog.load(index: index, cursor: next) }
    }

    @Test func byteLimitIsBoundedAndOversizedFilesDoNotPermanentlyHideTail() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let body = "import test from 'node:test';\ntest('GoodCase', () => {});\n// " + String(repeating: "a", count: 62 * 1024)
        var paths: [String] = []
        try f.write("000_large.test.js", body + String(repeating: "b", count: 4 * 1024))
        paths.append("000_large.test.js")
        for n in 1..<16 {
            let path = String(format: "%03d", n) + "_valid.test.js"
            try f.write(path, body); paths.append(path)
        }
        let index = try indexed(f, paths: paths)
        #expect(throws: ProjectProblem.self) { try index.root.read(paths[0], byteLimit: ProjectTestCatalog.maxFileBytes) }
        #expect(try index.root.read(paths[1], byteLimit: ProjectTestCatalog.maxFileBytes).text == body)
        let first = try ProjectTestCatalog.load(index: index)
        #expect(first.sourceBytes <= ProjectTestCatalog.maxSourceBytes && first.skippedFiles == 1)
        let next = try #require(first.continuation)
        let last = try ProjectTestCatalog.load(index: index, cursor: next)
        #expect(last.sourceBytes <= ProjectTestCatalog.maxSourceBytes && last.continuation == nil)
        #expect(last.accumulatedSkippedFiles == 1 && last.partial)
        #expect(Set((first.entries + last.entries).map(\.path)) == Set(paths.dropFirst()))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CATALOG_LIVE"] == "1"))
    func realTailSelectionRunsOnlyReviewedNamedUnittestAfterScopedDiscovery() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        var paths: [String] = []
        for n in 0..<103 {
            let path = String(format: "test_%03d.py", n)
            let expectation = n == 102 ? "self.assertEqual(7, 7)" : "self.fail('unselected file')"
            try f.write(path, "import unittest\nclass Fixture(unittest.TestCase):\n    def test_exact(self): \(expectation)\n")
            paths.append(path)
        }
        let index = try indexed(f, paths: paths)
        let first = try ProjectTestCatalog.load(index: index)
        let next = try #require(first.continuation)
        let tail = try ProjectTestCatalog.load(index: index, cursor: next)
        let candidate = try #require(tail.entries.last)
        #expect(candidate.path == "test_102.py")
        let selected = try tail.selection(candidate, index: index)
        #expect(selected.command.reviewedCheckSource?.sameVersion(as: selected.file) == true)
        let run = try await selected.command.run()
        #expect(run.status == 0 && run.reviewedSourceUnchanged == true && !run.text.contains("unselected file"))
        let observation = ProjectTestObservation.examine(requestID: UUID(), commandLine: selected.command.commandLine,
            runner: candidate.runner, actualExit: run.status, output: run.text,
            reviewedSource: selected.file, reviewedName: candidate.name)
        #expect(observation.execution == .positive(1))
    }
}
