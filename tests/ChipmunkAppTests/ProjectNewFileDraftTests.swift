import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct ProjectNewFileDraftTests {
    @Test func exactSingleContentFieldAndBoundedTextOnly() throws {
        let content = "def clamp(value, low, high):\n    return min(high, max(low, value))\n"
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: ["content": content]), as: UTF8.self)
        #expect(try ProjectNewFileDraftRequest.decode(encoded) == content)
        let fence = String(repeating: String(UnicodeScalar(96)!), count: 3)
        #expect(try ProjectNewFileDraftRequest.decode(fence + "json\r\n" + encoded + "\r\n" + fence) == content)
        for bad in [
            "Here is your file " + encoded,
            "{\"content\":\"a\",\"content\":\"b\"}",
            "{\"content\":\"a\",\"path\":\"evil.py\"}",
            "{\"path\":\"evil.py\",\"content\":\"a\"}",
            "[{\"content\":\"a\"}]", "{\"content\":123}", "{\"content\":\"\"}", "{\"content\":\"abc\\u0000def\"}",
            "{\"content\":\"-----BEGIN PRIVATE KEY-----\"}", encoded + "\n" + encoded,
            "{\"content\":\"" + String(repeating: "x", count: ProjectNewFileDraftRequest.maxDraftBytes + 1) + "\"}"
        ] {
            #expect(throws: ProjectProblem.self) { try ProjectNewFileDraftRequest.decode(bad) }
        }
    }

    @Test func selectedReferencesAndDestinationMustRemainExactBeforeExclusiveCreation() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("Sources/reference.py", "visible = 1\n")
        try disk.write("Sources/hidden.py", "never disclose me\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Sources/reference.py"), ProjectEntry(id: "Sources/hidden.py")])
        let request = try ProjectNewFileDraftRequest(goal: "Create a small pure function", path: "Sources/new.py",
            names: ["Sources/reference.py"], index: index, session: nil)
        #expect(request.prompt.contains("visible = 1"))
        #expect(!request.prompt.contains("never disclose me") && !request.prompt.contains("hidden.py"))
        #expect(!request.prompt.contains(root.url.path))
        #expect(throws: ProjectProblem.self) { _ = try root.read("Sources/new.py") }
        try disk.write("Sources/reference.py", "visible = 2\n")
        #expect(throws: ProjectProblem.self) { try request.plan(text: "result = 2\n") }
        #expect(throws: ProjectProblem.self) { _ = try root.read("Sources/new.py") }
        let fresh = try ProjectNewFileDraftRequest(goal: "Create function", path: "Sources/new.py", names: [],
                                                  index: index, session: nil)
        try disk.write("Sources/new.py", "owner data\n")
        #expect(throws: ProjectProblem.self) { try fresh.plan(text: "never overwrite\n") }
        #expect(try root.read("Sources/new.py").text == "owner data\n")
    }

    @Test func movedParentAndExpiredReviewNeverGrantCreation() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("Sources/ref.py", "x = 1\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Sources/ref.py")])
        let now = Date()
        let draft = try ProjectNewFileDraftRequest(goal: "New code", path: "Sources/new.py", names: [], index: index, session: nil, now: now)
        #expect(throws: ProjectProblem.self) { try draft.plan(text: "x = 2\n", now: now.addingTimeInterval(301)) }
        try FileManager.default.moveItem(at: disk.url.appendingPathComponent("Sources"), to: disk.url.appendingPathComponent("Previous"))
        try disk.write("Sources/fresh.py", "nothing to overwrite\n")
        #expect(throws: ProjectProblem.self) { try draft.plan(text: "x = 2\n", now: now) }
        #expect(throws: ProjectProblem.self) { _ = try root.read("Sources/new.py") }
    }

    @Test func actualApprovedNewFileCanStartFreshNamedVerificationWithoutWritingReference() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let test = """
            import unittest
            from arithmetic import multiply
            class Arithmetic(unittest.TestCase):
                def test_multiply(self):
                    self.assertEqual(multiply(3, 4), 12)
            """
        try disk.write("test_arithmetic.py", test)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let request = try await ProjectNewFileDraftRequest.prepare(goal: "Implement exact integer multiplication", path: "arithmetic.py",
            names: ["test_arithmetic.py"], index: index, session: nil)
        // Synthetic model proposal; exact approved bytes and real local test.
        let text = try ProjectNewFileDraftRequest.decode("{\"content\":\"def multiply(a, b):\\n    return a * b\\n\"}")
        let plan = try request.plan(text: text)
        try request.validate()
        let result = try await actions.createFile(plan, model: model)
        guard case .created(let file) = result else { throw ProjectProblem(result.message) }
        try request.validateReferenceVersions()
        #expect(file.text == text)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let refreshed = try #require(model.coding.index)
        let handoff = ProjectCodePlanHandoff(goal: "Verify actual multiplication", root: root, indexID: refreshed.snapshot, sources: [.init(id: 1, file: file)], verificationOnly: true)
        try handoff.validate(in: refreshed)
        let guided = try CodingWorkflowDraft(goal: handoff.goal, names: handoff.names, index: refreshed,
            runner: .python, filter: "test_multiply", protectedNames: ["test_arithmetic.py"], mode: .verifyOnly)
        #expect(handoff.verificationOnly && guided.mode == .verifyOnly && actions.checking == nil)
        let history = CodingWorkflowRecovery(directory: nil)
        let record = CodingWorkflowRecoveryRecord(draft: guided, runner: .python, filter: "test_multiply", bindPrimaryChecks: true)
        try history.begin(record)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.check(guided.command), root: root, session: nil)
        let pending = try #require(actions.pending)
        #expect(actions.checking == nil)
        try history.checkpoint(record.id, root: root, step: .verificationStarted, requestID: pending.id)
        try #require(await actions.approve(pending.id, model: model))
        for _ in 0..<600 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!actions.busy && !model.coding.reading)
        let evidence = try #require(CodingWorkflowEvidence.capture(request: pending.id, command: guided.command,
            events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
        #expect(evidence.confirmedSuccess && evidence.execution == .positive(1))
        try history.checkpoint(record.id, root: root, step: .verificationObserved, status: evidence.status, execution: evidence.execution, requestID: pending.id)
        try history.close(record.id, root: root, completed: true)
        #expect(history.records.first?.verificationOnly == true && history.records.first?.phase == .completed)
        #expect(try root.read("test_arithmetic.py").text == test)
        try guided.validateSources()
    }
}
