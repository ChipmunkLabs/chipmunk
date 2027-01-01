import Foundation
import Testing
@testable import ChipmunkApp

struct CodingDiagnosticsReceiptTests {
    @Test func originalIndexMappingAndExactCurrentSourceRejectStaleLine() async throws {
        let f = ScratchProject(), other = ScratchProject()
        defer { f.cleanup(); other.cleanup() }
        try f.write("src/Main.swift", "let a = 1\nlet b = 2\nlet c = 3\n")
        try f.write("src/Repeat.swift", "let x = 1\n")
        try f.write("tests/Repeat.swift", "let y = 1\n")
        try f.write(".env", "synthetic excluded data")
        try other.write("src/Main.swift", "different project\n")
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let request = UUID()
        let output = "src/Main.swift:2:5: error: synthetic failure\nRepeat.swift:1: warning: ambiguous\n.env:1: error: excluded\n\(other.url.path)/src/Main.swift:1: error: outside\n"
        let receipt = CodingDiagnosticsReceipt.capture(requestID: request, root: root, session: "session", dispatchIndex: index,
                                                       status: "Exit 1 · Fixture check", observationSummary: "Observed test output", output: output)
        #expect(receipt.indexSnapshot == index.snapshot && receipt.capturedCount == 1)
        #expect(receipt.matches(requestID: request, root: root, session: "session", output: output))
        #expect(!receipt.matches(requestID: UUID(), root: root, session: "session", output: output))
        #expect(!receipt.matches(requestID: request, root: root, session: "other", output: output))
        #expect(!receipt.matches(requestID: request, root: root, session: "session", output: output + "\n"))
        #expect(receipt.report.diagnostics.count == 4 && receipt.report.unresolved == 3)
        let diagnostic = try #require(receipt.report.diagnostics.first { $0.entryID == "src/Main.swift" })
        let checked = receipt.inspect(diagnostic, index: index)
        let target = try #require(checked.location)
        #expect(target.line == 2 && target.path == "src/Main.swift")
        #expect(try receipt.validate(target, index: index, session: "session").id == target.path)
        #expect(throws: ProjectProblem.self) { try receipt.validate(target, index: index, session: "other") }
        let ambiguous = try #require(receipt.report.diagnostics.first { $0.reportedPath == "Repeat.swift" })
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("tests/Repeat.swift"))
        let refreshed = try await ProjectIndex.load(root)
        #expect(receipt.inspect(ambiguous, index: refreshed).currentFile == nil)
        #expect(throws: ProjectProblem.self) { try receipt.validate(target, index: refreshed, session: "session") }
        // Atomic same-text replacement changes the exact inode/time version.
        try f.write("src/Main.swift", "let a = 1\nlet b = 2\nlet c = 3\n")
        let changed = receipt.inspect(diagnostic, index: index)
        #expect(changed.location == nil && changed.description.contains("changed"))
        let current = try #require(changed.currentFile)
        #expect(current.line == nil && current.version != target.version)
        #expect(throws: ProjectProblem.self) { try receipt.validate(target, index: index, session: "session") }
        #expect(try receipt.validate(current, index: index, session: "session").id == current.path)
        let otherIndex = try await ProjectIndex.load(ProjectFolderScope(other.url))
        #expect(receipt.inspect(diagnostic, index: otherIndex).currentFile == nil)
        let wrongScope = CodingDiagnosticsReceipt.capture(requestID: request, root: root, session: nil,
            dispatchIndex: otherIndex, status: "", observationSummary: "", output: output)
        #expect(wrongScope.indexSnapshot == nil && wrongScope.capturedCount == 0 && wrongScope.report.unresolved == 4)
    }

    @Test func terminalReceiptDoesNotFingerprintNewlyIgnoredPathAndHistoricalLineNeverBecomesImplicitlyTrusted() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("draft.swift", "one\ntwo\n")
        _ = try await f.git(["init", "--quiet"])
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let output = "draft.swift:2: error: synthetic"
        let good = await CodingDiagnosticsReceipt.captureReviewed(requestID: UUID(), root: root, session: "original", dispatchIndex: index,
            status: "Exit 1", observationSummary: "Synthetic", output: output)
        let diagnostic = try #require(good.report.diagnostics.first)
        let exact = try #require((await good.inspectReviewed(diagnostic, index: index)).location)
        #expect(good.capturedCount == 1 && exact.line == 2)
        try f.write(".gitignore", "draft.swift\n")
        await #expect(throws: ProjectProblem.self) { _ = try await good.validateReviewed(exact, index: index, session: "original") }
        let unavailable = await CodingDiagnosticsReceipt.captureReviewed(requestID: UUID(), root: root, session: "original", dispatchIndex: index,
            status: "Exit 1", observationSummary: "Synthetic", output: output)
        let historic = try #require(unavailable.report.diagnostics.first)
        #expect(historic.entryID == "draft.swift" && unavailable.capturedCount == 0)
        #expect(unavailable.sources["draft.swift"] == .notEligible)
        #expect((await unavailable.inspectReviewed(historic, index: index)).currentFile == nil)
        try f.write(".gitignore", "")
        let currentOnly = await unavailable.inspectReviewed(historic, index: index)
        #expect(currentOnly.location == nil && currentOnly.currentFile?.line == nil)
        #expect(currentOnly.currentFile?.path == "draft.swift")
    }

    @Test func canonicallyEquivalentSourceCaptureLookupDoesNotAlias() {
        let a = "Café.swift", b = "Cafe\u{301}.swift"
        var captures = CodingDiagnosticsReceipt.Captures()
        captures[a] = .unavailable
        #expect(captures[b] == nil)
        captures[b] = .budget
        #expect(captures.count == 2 && captures[a] == .unavailable && captures[b] == .budget)
    }

    @Test func reviewedSourceOriginOutOfRangeAndCaptureLimitAreExplicit() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("test_case.py", "test line one\ntest line two\n")
        for i in 0..<70 { try f.write("sample\(i).swift", "let x = \(i)\n") }
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root), reviewed = try root.read("test_case.py")
        let output = "test_case.py:2:1: error: synthetic assertion\ntest_case.py:99: error: out of range\n"
        let receipt = CodingDiagnosticsReceipt.capture(requestID: UUID(), root: root, session: nil, dispatchIndex: index,
            status: "Exit 1", observationSummary: "Fixture", output: output, reviewedSource: reviewed, reviewedSourceUnchanged: true)
        if case .captured(let pin)? = receipt.sources[reviewed.id] {
            #expect(pin.origin == .reviewedUnchanged)
        } else { Issue.record("Expected reviewed-test source fingerprint") }
        let outOfRange = try #require(receipt.report.diagnostics.first { $0.line == 99 })
        let out = receipt.inspect(outOfRange, index: index)
        #expect(out.location == nil && out.currentFile?.line == nil && out.description.contains("outside"))
        let changed = CodingDiagnosticsReceipt.capture(requestID: UUID(), root: root, session: nil, dispatchIndex: index,
            status: "", observationSummary: "", output: output, reviewedSource: reviewed, reviewedSourceUnchanged: false)
        #expect(changed.sources[reviewed.id] == .reviewedSourceChanged && changed.capturedCount == 0)
        let first = try #require(changed.report.diagnostics.first)
        #expect(changed.inspect(first, index: index).location == nil && changed.inspect(first, index: index).currentFile?.line == nil)
        let large = (0..<70).map { "sample\($0).swift:1: error: synthetic" }.joined(separator: "\n")
        let bounded = CodingDiagnosticsReceipt.capture(requestID: UUID(), root: root, session: nil, dispatchIndex: index,
            status: "", observationSummary: "", output: large)
        #expect(bounded.sources.count == 70 && bounded.capturedCount == CodingDiagnosticsReceipt.maxCapturedPaths)
        #expect(bounded.sources["sample69.swift"] == .budget)
        let limited = try #require(bounded.report.diagnostics.last)
        #expect(bounded.inspect(limited, index: index).location == nil)
        #expect(CodingDiagnosticsFilter.matches(first, query: "test_case.py synthetic ERROR"))
        #expect(!CodingDiagnosticsFilter.matches(first, query: "test_case.py completely-unrelated"))
    }
}

@MainActor
struct CodingDiagnosticsActualReceiptTests {
    @Test func terminalApprovedPythonCheckBindsDispatchIndexAndHistoricalSource() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("test_demo.py", """
        import unittest
        class Demo(unittest.TestCase):
            def test_failure(self):
                self.assertEqual(1, 2)
        """)
        let model = fixture.model, actions = model.projectActions, work = model.coding
        await model.newSession()
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let dispatch = try #require(work.index), command = try #require(ProjectCheck.python.process(in: dispatch.root))
        let before = model.usage.snapshot().day.requests
        try actions.request(.check(command), root: dispatch.root, session: model.current?.id)
        let id = try #require(actions.pending?.id)
        #expect(actions.outputDiagnosticsReceipt == nil)
        try #require(await actions.approve(id, model: model))
        for _ in 0..<500 where actions.busy || work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!actions.busy && !work.reading)
        let receipt = try #require(actions.outputDiagnosticsReceipt), current = try #require(work.index)
        #expect(receipt.requestID == id && receipt.indexSnapshot == dispatch.snapshot && current.snapshot != dispatch.snapshot)
        #expect(receipt.matches(requestID: actions.lastTestObservation?.requestID, root: current.root,
                                session: model.current?.id, output: actions.output))
        #expect(receipt.status.contains("Exit 1") && receipt.capturedCount >= 1)
        let diagnostic = try #require(receipt.report.diagnostics.first { $0.entryID == "test_demo.py" })
        let exact = try #require(receipt.inspect(diagnostic, index: current).location)
        #expect(exact.line != nil)
        let presentation = try #require(CodingDiagnosticsPresentation(model: model, root: current.root))
        #expect(presentation.isCurrent(model: model) && presentation.receipt?.requestID == id)
        try f.write("test_demo.py", "# changed after actual process\n")
        #expect(receipt.inspect(diagnostic, index: current).location == nil)
        #expect(throws: ProjectProblem.self) { try receipt.validate(exact, index: current, session: model.current?.id) }
        actions.invalidate()
        #expect(actions.outputDiagnosticsReceipt == nil && !presentation.isCurrent(model: model))
        #expect(model.usage.snapshot().day.requests == before && !model.isGenerating)
    }
}
