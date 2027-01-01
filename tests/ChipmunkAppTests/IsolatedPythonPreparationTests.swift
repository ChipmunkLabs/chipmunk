import Foundation
import ChipmunkCore
import Testing
@testable import ChipmunkApp

@MainActor
struct IsolatedPythonPreparationTests {
    private let testText = """
        import unittest
        class ExactSuite(unittest.TestCase):
            def test_value(self):
                self.assertEqual(1, 1)
        """

    private func makeSetup(_ project: ScratchProject) async throws -> IsolatedPythonPreparation {
        let index = try await ProjectIndex.load(ProjectFolderScope(project.url))
        let catalog = try ProjectTestCatalog.load(index: index, scope: .init(path: "test_exact.py"))
        let candidate = try #require(catalog.entries.first)
        return try .init(catalog: catalog, candidate: candidate, index: index, session: "fixture")
    }

    @Test func metadataSelectionDoesNotReadExtraFilesUntilReviewAndBuildsExactBoundedCopy() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("test_exact.py", testText)
        try f.write("values.py", "VALUE = 1\n")
        try f.write("later.json", "{\"value\":1}")
        let index = try await ProjectIndex.load(ProjectFolderScope(f.url))
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first)
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("later.json"))
        // Opening the isolated setup and filtering metadata should succeed
        // even though an additional indexed file now fails a fresh read.
        let setup = try IsolatedPythonPreparation(catalog: catalog, candidate: candidate, index: index, session: "fixture")
        #expect(setup.suggestedSuite == "ExactSuite")
        let selected = Set([candidate.path])
        #expect(setup.choices(selected: selected, query: "later.json").entries.map(\.id).contains("later.json"))
        await #expect(throws: ProjectProblem.self) {
            try await setup.prepare(paths: [candidate.path, "later.json"], suite: "ExactSuite")
        }
        let reviewed = try await setup.prepare(paths: [candidate.path, "values.py"], suite: "ExactSuite")
        #expect(reviewed.request.valid && reviewed.request.files.map(\.path) == [candidate.path, "values.py"])
        #expect(reviewed.request.files[0].content == Data(testText.utf8))
        #expect(reviewed.request.sourceDigest == IsolatedPythonLimits.digest(Data(testText.utf8)))
        #expect(reviewed.requestDigest == IsolatedPythonLimits.digest(try IsolatedPythonLimits.encode(reviewed.request)))
        let encoded = try IsolatedPythonLimits.encode(reviewed.request)
        #expect(!String(decoding: encoded, as: UTF8.self).contains(index.root.url.path))
        try await reviewed.validateCurrent(index: index, session: "fixture")
        await #expect(throws: ProjectProblem.self) { try await reviewed.validateCurrent(index: index, session: "other") }
        try f.write("values.py", "VALUE = 2\n")
        await #expect(throws: ProjectProblem.self) { try await reviewed.validateCurrent(index: index, session: "fixture") }
    }

    @Test func fixtureSizeAndCountAreHardBoundsAndNoTestPathCanBeOmitted() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("test_exact.py", testText)
        for n in 0..<25 { try f.write("data_\(n).txt", String(repeating: "a", count: 240 * 1024)) }
        let setup = try await makeSetup(f)
        let test = setup.candidate.path
        await #expect(throws: ProjectProblem.self) {
            try await setup.prepare(paths: ["data_0.txt"], suite: "ExactSuite")
        }
        await #expect(throws: ProjectProblem.self) {
            try await setup.prepare(paths: Set([test] + (0..<24).map { "data_\($0).txt" }), suite: "ExactSuite")
        }
        await #expect(throws: ProjectProblem.self) {
            try await setup.prepare(paths: [test, "data_0.txt", "data_1.txt", "data_2.txt"], suite: "ExactSuite")
        }
        let under = try await setup.prepare(paths: [test, "data_0.txt", "data_1.txt"], suite: "ExactSuite")
        #expect(under.sourceBytes <= IsolatedPythonLimits.maximumSourceBytes && under.request.valid)
    }

    @Test func directSuiteSuggestionIsConservativeAndAsyncDeclarationIsNotOffered() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let text = """
            import unittest
            class Outer(unittest.TestCase):
                def helper(self):
                    def test_nested(self):
                        pass
                async def test_async(self):
                    pass
            class Direct(unittest.TestCase):
                def test_exact(self):
                    pass
            """
        try f.write("test_exact.py", text)
        let index = try await ProjectIndex.load(ProjectFolderScope(f.url))
        let catalog = try ProjectTestCatalog.load(index: index)
        let file = try #require(catalog.snapshots["test_exact.py"])
        let nested = try #require(catalog.entries.first { $0.name == "test_nested" })
        let asyncCandidate = try #require(catalog.entries.first { $0.name == "test_async" })
        let direct = try #require(catalog.entries.first { $0.name == "test_exact" })
        #expect(IsolatedPythonSuiteSuggestion.suggest(source: file, candidate: nested) == nil)
        #expect(!IsolatedPythonPreparation.offers(asyncCandidate, catalog: catalog))
        #expect(IsolatedPythonSuiteSuggestion.suggest(source: file, candidate: direct) == "Direct")
        #expect(IsolatedPythonSuiteSuggestion.suggest(source: file, method: "test_exact") == "Direct")
        #expect(IsolatedPythonSuiteSuggestion.suggest(source: file, method: "test_exact", line: direct.line + 1) == nil)
        #expect(IsolatedPythonPreparation.offers(direct, catalog: catalog))
        try f.write("duplicate.py", "import unittest\nclass One(unittest.TestCase):\n    def test_same(self): pass\nclass Two(unittest.TestCase):\n    def test_same(self): pass\n")
        let duplicate = try index.root.read("duplicate.py")
        #expect(IsolatedPythonSuiteSuggestion.suggest(source: duplicate, method: "test_same") == nil)
        #expect(IsolatedPythonSuiteSuggestion.suggest(source: duplicate, method: "test_same", line: 3) == nil)
    }

    @Test func resultNeedsExactRuntimeReceiptAndCleanupAndCurrentScopeForCurrentObservation() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("test_exact.py", testText)
        let setup = try await makeSetup(f)
        let reviewed = try await setup.prepare(paths: [setup.candidate.path], suite: "ExactSuite")
        let runtime = IsolatedPythonStatus(version: IsolatedPythonLimits.version, runtime: IsolatedPythonLimits.runtimeVersion,
                                           runtimeDigest: String(repeating: "a", count: 64), ready: true, issue: nil)
        let receipt = try self.receipt(reviewed.request, failed: false)
        func presentation(_ outcome: IsolatedPythonObservation.Outcome = .exited, digest: String? = nil,
                          changed: [String] = [], cleanup: Bool = true, current: Bool = true,
                          receipt value: IsolatedPythonTestReceipt? = nil) -> IsolatedPythonResultPresentation {
            .init(reviewed: reviewed, expectedStatus: runtime,
                  observation: .init(id: reviewed.id, runtime: runtime.runtime, runtimeDigest: digest ?? runtime.runtimeDigest,
                                     outcome: outcome, exitCode: 0, output: "synthetic", changedPaths: changed,
                                     receipt: value, cleanupConfirmed: cleanup, issue: nil),
                  currentSource: current, currentIssue: current ? nil : "Current project changed.")
        }
        #expect(presentation(receipt: receipt).exactNamedObservation)
        #expect(presentation(receipt: receipt).title.contains("passed in isolated copy"))
        #expect(presentation(current: false, receipt: receipt).title.contains("Historical"))
        #expect(!presentation(digest: String(repeating: "b", count: 64), receipt: receipt).exactNamedObservation)
        #expect(!presentation(changed: [setup.candidate.path], receipt: receipt).exactNamedObservation)
        #expect(!presentation(cleanup: false, receipt: receipt).exactNamedObservation)
        #expect(!presentation().exactNamedObservation)
        #expect(presentation(.resourceLimit).title.contains("resource limit"))
    }

    private func receipt(_ request: IsolatedPythonRequest, failed: Bool) throws -> IsolatedPythonTestReceipt {
        let object: [String: Any] = ["id": request.id.uuidString.lowercased(), "path": request.selection.path,
            "suite": request.selection.suite, "method": request.selection.method, "sourceDigest": request.sourceDigest ?? "",
            "testsRun": 1, "failures": failed ? 1 : 0, "errors": 0, "skipped": 0, "expectedFailures": 0, "unexpectedSuccesses": 0]
        return try JSONDecoder().decode(IsolatedPythonTestReceipt.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
