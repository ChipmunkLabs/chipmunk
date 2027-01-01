import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private final class InvestigationCheckFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let stream = request.httpBodyStream else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        stream.open(); defer { stream.close() }
        guard let object = try? JSONSerialization.jsonObject(with: stream) as? [String: Any],
              let messages = object["messages"] as? [[String: String]], let prompt = messages.last?["content"],
              !prompt.contains("PRIVATE_TEST_OUTPUT_SENTINEL"), !prompt.contains("PRIVATE_TEST_SOURCE_SENTINEL") else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        let reply: String
        if prompt.contains("Call 1 of 5"), prompt.contains("Owner-selected named check offers"), !prompt.contains("Actual exit:") {
            reply = #"{"kind":"check","check":1,"reason":"Verify the observed arithmetic behavior"}"#
        } else if prompt.contains("Call 2 of 5"), prompt.contains("Actual exit: 0"), prompt.contains("At least 1 test(s)"), prompt.contains("Raw output withheld.") {
            reply = #"{"kind":"plan","summary":"The actual selected check passed","steps":[{"title":"Review boundaries","description":"Compare the source and actual check receipt","evidence":[1,2]}],"checks":["Other tests remain unconfirmed"],"risks":[]}"#
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: ["choices":[["delta":["content":reply]]]]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        let sse = "data: " + String(decoding: payload, as: UTF8.self) + "\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(sse.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor struct CodingInvestigationCheckTests {
    private func fixture(_ disk: ScratchProject, driftingDeclaration: Bool = false) throws {
        try disk.write("main.py", "value = 5\n")
        let body = driftingDeclaration ? "        with open(__file__, 'a') as handle:\n            handle.write('\\n# changed during test\\n')\n" : ""
        try disk.write("test_values.py", "import unittest\nfrom main import value\nclass Values(unittest.TestCase):\n    def test_target(self):\n"
            + body + "        print('PRIVATE_TEST_OUTPUT_SENTINEL')\n        self.assertEqual(value, 5)\n"
            + "    def test_unrelated(self): self.fail('must never run')\n# PRIVATE_TEST_SOURCE_SENTINEL\n")
    }

    private func bound(index: ProjectIndex) throws -> CodingVerificationSpec {
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first { $0.name == "test_target" })
        let selected = try catalog.selection(candidate, index: index)
        return .init(runner: candidate.runner, filter: candidate.name, declaration: try CodingGuidedDeclaration(selection: selected, catalog: catalog))
    }

    private func submit(_ session: CodingInvestigationSession, client: OMLXClient, index: ProjectIndex) async throws {
        let exact = try session.preparedRequest(index: index)
        let approved = try #require(CodingModelConsent(reviewed: exact).consume(exact))
        await session.submit(authorized: approved, client: client, currentIndex: { index })
    }

    @Test func actualNamedCheckRequiresSeparateOwnerApprovalAndDefaultReceiptDisclosure() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        try fixture(disk)
        let model = workspace.model, actions = model.projectActions, work = model.coding
        await model.newSession()
        work.open(disk.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(work.index), root = index.root, spec = try bound(index: index)
        let initial = try root.read("main.py"), originalTest = try root.read("test_values.py")
        let request = try CodingInvestigationRequest(goal: "Investigate arithmetic", candidates: ["main.py", "test_values.py"], index: index, checks: [spec])
        let endpoint = try #require(model.endpoint)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [InvestigationCheckFixtureProtocol.self]
        let url = URLSession(configuration: config); defer { url.invalidateAndCancel() }
        let client = OMLXClient(endpoint: endpoint, session: url)
        let session = CodingInvestigationSession(request: request, endpoint: endpoint, modelName: "investigator", sessionID: model.current?.id, clientID: client.reviewedClientID)
        // Owner explicitly previews source, then approves model request.
        await session.prepareInitialRead(file: 1, first: 1, last: 1, index: index)
        try await submit(session, client: client, index: index)
        #expect(session.phase == .needsLocalReview && actions.pending == nil && !actions.busy && session.checkResults.isEmpty)
        // Model request not enough; even exact local review runs nothing.
        await session.prepareRequested(index: index)
        #expect(session.phase == .reviewCheckApproval && actions.pending == nil && !actions.busy)
        let (_, offer) = try #require(session.reviewedCheckOffer)
        try actions.request(.check(offer.check.command), root: root, session: model.current?.id, requiredEndpoint: endpoint)
        let pending = try #require(actions.pending)
        try session.beginCheck(pending, index: index)
        try #require(await actions.approve(pending.id, model: model))
        for _ in 0..<500 where actions.busy || work.reading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!actions.busy && !work.reading)
        let refreshed = try #require(work.index)
        #expect(refreshed.snapshot != index.snapshot)
        await session.finishCheck(actions: actions, index: refreshed)
        #expect(session.phase == .reviewCheckDisclosure && session.calls == 1 && session.pending == nil)
        let result = try #require(session.pendingCheckResult)
        #expect(result.dispatch.requestID == pending.id && result.evidence.confirmedSuccess && result.evidence.execution == .positive(1))
        #expect(result.evidence.output.contains("PRIVATE_TEST_OUTPUT_SENTINEL") && !result.evidence.output.contains("must never run"))
        #expect(!(try result.disclosure()).contains("PRIVATE_TEST_OUTPUT_SENTINEL"))
        #expect(throws: ProjectProblem.self) { try result.disclosure(includeOutputLines: 1000...1000) }
        session.previewCheckDisclosure()
        #expect(session.phase == .reviewObservation && session.calls == 1 && session.pending?.text.contains("Raw output withheld.") == true)
        try await submit(session, client: client, index: refreshed)
        #expect(session.phase == .complete && session.finalPlan?.steps.first?.evidence == [1,2] && session.calls == 2)
        let report = try #require(session.report())
        #expect(report.contains("actual exit 0") && !report.contains("PRIVATE_TEST_OUTPUT_SENTINEL") && !report.contains("PRIVATE_TEST_SOURCE_SENTINEL"))
        #expect(try root.read("main.py").sameVersion(as: initial) && root.read("test_values.py").sameVersion(as: originalTest))
        let next = try await session.handoff(goal: "Fresh Guided", files: [1], index: refreshed)
        #expect(next.names == ["main.py"])
    }

    @Test func checkOfferRejectsManualFiltersExternalPathsAndModelProvidedCommands() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try fixture(disk)
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id:"main.py"), ProjectEntry(id:"test_values.py")])
        let spec = try bound(index: index)
        #expect(throws: ProjectProblem.self) { try CodingInvestigationRequest(goal: "Test", candidates: ["main.py"], index: index, checks: [spec]) }
        #expect(throws: ProjectProblem.self) {
            try CodingInvestigationRequest(goal: "Test", candidates: ["main.py","test_values.py"], index: index, checks: [.init(runner: .python, filter: "test_target")])
        }
        let request = try CodingInvestigationRequest(goal: "Test", candidates: ["main.py","test_values.py"], index: index, checks: [spec])
        let valid = #"{"kind":"check","check":1,"reason":"Verify"}"#
        #expect(try CodingInvestigationReply.decode(valid, request: request, observationIDs: [], used: [], allowAction: true, allowChecks: true) == .action(.check(number: 1, reason: "Verify")))
        for invalid in [#"{"kind":"check","check":2,"reason":"No offer"}"#, #"{"kind":"check","check":1,"reason":"Run","command":"sh"}"#,
                        #"{"kind":"check","check":1,"check":1,"reason":"Duplicate"}"#, #"{"kind":"check","check":true,"reason":"Boolean"}"#] {
            #expect(throws: ProjectProblem.self) { _ = try CodingInvestigationReply.decode(invalid, request: request, observationIDs: [], used: [], allowAction: true, allowChecks: true) }
        }
        #expect(throws: ProjectProblem.self) {
            _ = try CodingInvestigationReply.decode(valid, request: request, observationIDs: [], used: [CodingInvestigationAction.check(number:1,reason:"Earlier").signature], allowAction: true, allowChecks: true)
        }
    }

    @Test func actualSourceChangingCheckCannotDiscloseOrRebind() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        try fixture(disk, driftingDeclaration: true)
        let model = workspace.model, actions = model.projectActions, work = model.coding
        await model.newSession(); work.open(disk.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(work.index), spec = try bound(index: index), endpoint = try #require(model.endpoint)
        let request = try CodingInvestigationRequest(goal: "Investigate", candidates: ["main.py","test_values.py"], index: index, checks: [spec])
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [InvestigationCheckFixtureProtocol.self]
        let url = URLSession(configuration: config); defer { url.invalidateAndCancel() }
        let client = OMLXClient(endpoint: endpoint, session: url)
        let session = CodingInvestigationSession(request: request, endpoint: endpoint, modelName: "investigator", sessionID: model.current?.id, clientID: client.reviewedClientID)
        try await submit(session, client: client, index: index)
        await session.prepareRequested(index: index)
        let (_, offer) = try #require(session.reviewedCheckOffer)
        try actions.request(.check(offer.check.command), root: index.root, session: model.current?.id)
        let pending = try #require(actions.pending)
        try session.beginCheck(pending, index: index)
        try #require(await actions.approve(pending.id, model: model))
        for _ in 0..<500 where actions.busy || work.reading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!actions.busy && !work.reading)
        let refreshed = try #require(work.index)
        await session.finishCheck(actions: actions, index: refreshed)
        #expect(session.phase == .stopped && session.calls == 1 && session.pendingCheckResult == nil)
        #expect(session.checkResults.first?.evidence.status == 0 && session.checkResults.first?.evidence.execution == .reviewedSourceChanged)
        #expect(session.report(includeIncomplete: true)?.contains("no test execution proof") == true)
        #expect(session.report(includeIncomplete: true)?.contains("PRIVATE_TEST_OUTPUT_SENTINEL") == false)
    }
}
