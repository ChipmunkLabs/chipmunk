import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// The model response is deterministic but travels through the actual local
/// model client and numbered-file proposal parser. Test code runs for real
/// only in a fresh disposable project.
private final class CodingTaskProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body: String
        if request.httpMethod == "GET" {
            body = #"{"data":[{"id":"coding-fixture"}]}"#
        } else {
            let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream
            stream?.open()
            defer { stream?.close() }
            let json = stream.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String:Any] }
            let messages = json?["messages"] as? [[String: String]] ?? []
            let prompt = messages.last?["content"] ?? ""
            guard prompt.contains("invoice.py"), prompt.contains("fees.py"),
                  prompt.contains("FAILED"), prompt.contains("def total"), prompt.contains("def fee"),
                  !prompt.contains("untouched marker") else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
            }
            // Index order is deterministic; only reviewed source numbers are accepted.
            let replacements: [[String: Any]] = [
                ["number": 1, "text": "def fee(amount):\n    return amount * 0.10\n"],
                ["number": 2, "text": "from fees import fee\ndef total(amount):\n    return amount + fee(amount)\n"]
            ]
            let text = String(decoding: (try! JSONSerialization.data(withJSONObject: replacements)), as: UTF8.self)
            let chunk = ["choices": [["delta": ["content": text]]]]
            let delta = String(decoding: (try! JSONSerialization.data(withJSONObject: chunk)), as: UTF8.self)
            body = "data: " + delta + "\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        }
        let reply = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct RealCodingWorkflowTests {
    private func waitForIndex(_ model: ChatViewModel) async throws -> ProjectIndex {
        for _ in 0..<400 where model.coding.reading || model.coding.index == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.coding.reading)
        return try #require(model.coding.index)
    }

    private func approvedCheck(_ model: ChatViewModel, root: ProjectFolderScope, runner: ProjectCheck) async throws -> String {
        let action = try #require(runner.process(in: root))
        let actions = model.projectActions
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.check(action), root: root, session: model.current?.id)
        let approval = try #require(actions.pending)
        #expect(actions.checking == nil)
        #expect(await actions.approve(approval.id, model: model))
        for _ in 0..<1500 where actions.busy || model.coding.reading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!actions.busy && !model.coding.reading)
        try #require(!actions.busy)
        return actions.output
    }

    /// Synthetic fixture's explicit exact model approval: the real app
    /// transport route is pinned even when the fixture uses a mock provider.
    private func approvedBatchSuggestion(_ selection: ProjectBatchSelection, instruction: String,
                                         endpoint: LocalAPIEndpoint, client: OMLXClient, modelName: String,
                                         index: ProjectIndex, workspace: ChatViewModel) async throws -> [String: String] {
        let session = workspace.current?.id
        let prepared = try selection.preparedRequest(instruction: instruction, endpoint: endpoint, model: modelName,
            session: session, effort: nil, clientID: client.reviewedClientID)
        let authorized = try #require(CodingModelConsent(reviewed: prepared).consume(prepared))
        return try await selection.suggest(instruction: instruction, authorized: authorized, client: client, currentIndex: {
            guard let current = workspace.coding.index, current.snapshot == index.snapshot, current.root == index.root else {
                throw ProjectProblem("Fixture project changed before exact suggestion")
            }
            return current
        }, routeCurrent: { workspace.coding.root == index.root && workspace.current?.id == session && !workspace.coding.reading })
    }

    @Test func realFailingPythonProjectThroughModelProposalReviewAndPassingTests() async throws {
        let disk = ScratchProject()
        let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CodingTaskProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); disk.cleanup(); workspace.cleanup() }
        // Two independent faults; a passing test must fix both, not edit tests.
        try disk.write("fees.py", "def fee(amount):\n    return amount * 0.10 + 1\n")
        try disk.write("invoice.py", "from fees import fee\ndef total(amount):\n    return amount + fee(amount) + 1\n")
        let tests = """
        import unittest
        from fees import fee
        from invoice import total
        class InvoiceTests(unittest.TestCase):
            def test_fee(self): self.assertAlmostEqual(fee(20), 2)
            def test_total(self): self.assertAlmostEqual(total(20), 22)
            def test_zero(self): self.assertAlmostEqual(total(0), 0)
        """
        try disk.write("test_invoice.py", tests)
        try disk.write("unrelated.txt", "untouched marker")
        let model = workspace.model
        model.coding.open(disk.url)
        let initial = try await waitForIndex(model)
        let root = initial.root
        let baseline = try await approvedCheck(model, root: root, runner: .python)
        #expect(model.projectActions.status.hasPrefix("Exit 1"))
        #expect(baseline.contains("FAILED") && baseline.contains("Ran 3 tests"))
        let fresh = try await waitForIndex(model)
        let selection = try ProjectBatchSelection(names: ["fees.py", "invoice.py"], index: fresh)
        #expect(selection.files.map(\.id) == ["fees.py", "invoice.py"])
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:1234/coding"))
        let client = OMLXClient(endpoint: endpoint, session: session)
        let result = try await approvedBatchSuggestion(selection, instruction: "Fix fees and invoice calculation. Test result:\n" + baseline,
            endpoint: endpoint, client: client, modelName: "coding-fixture", index: fresh, workspace: model)
        let plan = try ProjectBatchPlan(selection: selection, replacements: result, session: model.current?.id)
        #expect(plan.edits.count == 2)
        await #expect(throws: ProjectProblem.self) { try await model.projectActions.applyBatch(plan, reviewed: ["fees.py"], model: model) }
        #expect(try root.read("fees.py").text.contains("+ 1"))
        #expect(try await model.projectActions.applyBatch(plan, reviewed: ["fees.py", "invoice.py"], model: model) == .applied(["fees.py", "invoice.py"]))
        _ = try await waitForIndex(model)
        let passing = try await approvedCheck(model, root: root, runner: .python)
        #expect(model.projectActions.status.hasPrefix("Exit 0"))
        #expect(passing.contains("Ran 3 tests") && passing.contains("OK"))
        #expect(try root.read("test_invoice.py").text == tests)
        #expect(try root.read("unrelated.txt").text == "untouched marker")
        #expect(model.projectActions.events.contains { $0.label == "Failed" })
        #expect(model.projectActions.events.contains { $0.label == "Finished" })
        #expect(model.projectActions.events.contains { $0.label == "Applied" })
    }

    /// Optional real model qualification. The model must propose the exact
    /// two replacements; the actual Python suite still decides correctness.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_LIVE"] == "1"))
    func appleOnDeviceProposesTwoFilesAndPassesRealPythonChecks() async throws {
        try #require(AppleOnDevice.available)
        let disk = ScratchProject()
        let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        try disk.write("alpha.py", "ALPHA = 1\n")
        try disk.write("beta.py", "BETA = 2\n")
        let testSource = """
        import unittest
        from alpha import ALPHA
        from beta import BETA
        class Values(unittest.TestCase):
            def test_alpha(self): self.assertEqual(ALPHA, 10)
            def test_beta(self): self.assertEqual(BETA, 20)
        """
        try disk.write("test_values.py", testSource)
        let model = workspace.model
        model.coding.open(disk.url)
        let initial = try await waitForIndex(model)
        var result = try await approvedCheck(model, root: initial.root, runner: .python)
        try #require(model.projectActions.status.hasPrefix("Exit 1"))
        let client = OMLXClient(endpoint: .onDevice)
        for attempt in 1...3 {
            let current = try await waitForIndex(model)
            let selection = try ProjectBatchSelection(names: ["alpha.py","beta.py"], index: current)
            let proposal = try await approvedBatchSuggestion(selection, instruction: "Make ALPHA equal 10 and BETA equal 20. Change only those constants. Preserve trailing newlines. Return both complete numbered file replacements. Actual failing Python test output:\n" + String(result.prefix(2400)),
                endpoint: .onDevice, client: client, modelName: AppleOnDevice.modelID, index: current, workspace: model)
            let edits = try selection.files.compactMap { file -> ProjectEdit? in
                guard let proposed = proposal[file.id], proposed != file.text else { return nil }
                return try ProjectEdit(file: file, replacement: proposed)
            }
            print("Apple fixture round \(attempt), proposal:", proposal)
            if edits.count == 1 {
                try model.projectActions.request(.edit(edits[0]), root: current.root, session: model.current?.id)
                #expect(await model.projectActions.approve(try #require(model.projectActions.pending?.id), model: model))
            } else if edits.count > 1 {
                let plan = try ProjectBatchPlan(selection: selection, replacements: proposal, session: model.current?.id)
                #expect(try await model.projectActions.applyBatch(plan, reviewed: Set(edits.map { $0.file.id }), model: model) == .applied(edits.map { $0.file.id }))
            }
            _ = try await waitForIndex(model)
            result = try await approvedCheck(model, root: initial.root, runner: .python)
            print("Apple fixture round \(attempt):", model.projectActions.status, result)
            if model.projectActions.status.hasPrefix("Exit 0") { break }
        }
        #expect(model.projectActions.status.hasPrefix("Exit 0"))
        #expect(result.contains("Ran 2 tests") && result.contains("OK"))
        #expect(try initial.root.read("test_values.py").text == testSource)
    }

    @Test func approvedNodeCheckRunsRealProjectTestsAndPreservesExitCode() async throws {
        let disk = ScratchProject()
        let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let model = workspace.model
        try disk.write("package.json", #"{"name":"chipmunk-fixture","private":true,"scripts":{"test":"node --test"}}"#)
        try disk.write("math.test.js", """
        const test = require('node:test'); const assert = require('node:assert/strict');
        test('actual arithmetic', () => assert.equal(1 + 1, 2));
        """)
        model.coding.open(disk.url)
        let root = try await waitForIndex(model).root
        // Node is local; a missing tool is an environment blocker, not a pass.
        try #require(ProjectCheck.npm.process(in: root) != nil)
        let result = try await approvedCheck(model, root: root, runner: .npm)
        #expect(model.projectActions.status.hasPrefix("Exit 0"))
        #expect(result.contains("pass 1"))
    }
}
