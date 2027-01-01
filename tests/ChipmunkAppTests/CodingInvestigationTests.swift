import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private final class InvestigationFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        stream.open(); defer { stream.close() }
        guard let object = try? JSONSerialization.jsonObject(with: stream) as? [String: Any],
              let messages = object["messages"] as? [[String: String]], let prompt = messages.last?["content"],
              !prompt.contains("UNSEEN_A_SENTINEL"), !prompt.contains("UNSEEN_B_SENTINEL"), !prompt.contains("EXCLUDED_FILE_SENTINEL") else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        let reply: String
        if prompt.contains("Call 1 of 5"), !prompt.contains("target_token") {
            reply = #"{"kind":"search","files":[1,2],"literal":"target_token","reason":"Locate the implementation"}"#
        } else if prompt.contains("Call 2 of 5"), prompt.contains("Observation 1"), prompt.contains("target_token"), !prompt.contains("return value") {
            reply = #"{"kind":"read","file":2,"firstLine":2,"lastLine":3,"reason":"Inspect the exact nearby implementation"}"#
        } else if prompt.contains("Call 3 of 5"), prompt.contains("Observation 2"), prompt.contains("return value") {
            reply = #"{"kind":"plan","summary":"Review the two observed matches","steps":[{"title":"Correct value","description":"Review exact observed implementation","evidence":[1,2]}],"checks":["Run a named regression in a separate Guided task"],"risks":["Other paths were not observed"]}"#
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": reply]]]]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        let sse = "data: " + String(decoding: payload, as: UTF8.self) + "\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(sse.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct CodingInvestigationTests {
    private func setup(_ disk: ScratchProject) throws -> (ProjectIndex, CodingInvestigationRequest) {
        let padding = String(repeating: "# UNSEEN_A_SENTINEL synthetic local padding\n", count: 3000)
        let longLine = "# " + String(repeating: "x", count: 900) + "target_token" + String(repeating: "z", count: 900) + "\n"
        try disk.write("a.py", padding + longLine)
        try disk.write("b.py", "# UNSEEN_B_SENTINEL\ndef target_token(value):\n    return value\n")
        try disk.write("excluded.txt", "EXCLUDED_FILE_SENTINEL target_token\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id:"a.py"),ProjectEntry(id:"b.py"),ProjectEntry(id:"excluded.txt")])
        return (index, try CodingInvestigationRequest(goal: "Investigate selected behavior", candidates: ["a.py","b.py"], index: index))
    }

    @Test func actualMockLocalTransportExplicitSearchReadAndCitedPlanNeverReadOrSendAutomatically() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (index, request) = try setup(disk)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [InvestigationFixtureProtocol.self]
        let urlSession = URLSession(configuration: config); defer { urlSession.invalidateAndCancel() }
        let client = OMLXClient(endpoint: endpoint, session: urlSession)
        let session = CodingInvestigationSession(request: request, endpoint: endpoint, modelName: "investigator", sessionID: nil, clientID: client.reviewedClientID)
        let before = try index.root.read("a.py"), beforeB = try index.root.read("b.py"), excluded = try index.root.read("excluded.txt")
        #expect(before.byteCount > 100 * 1024)
        func approve() async throws {
            let exact = try session.preparedRequest(index: index)
            let authorized = try #require(CodingModelConsent(reviewed: exact).consume(exact))
            await session.submit(authorized: authorized, client: client, currentIndex: { index })
        }
        #expect(session.calls == 0 && session.observedFiles.isEmpty)
        let first = try session.preparedRequest(index: index)
        #expect(!first.prompt.contains("target_token") && !first.prompt.contains("UNSEEN_A_SENTINEL"))
        try await approve()
        #expect(session.calls == 1 && session.phase == .needsLocalReview && session.pending == nil && session.observations.isEmpty)
        await session.prepareRequested(index: index)
        let search = try #require(session.pending)
        #expect(session.calls == 1 && session.phase == .reviewObservation && session.observations.isEmpty)
        #expect(search.text.contains("target_token") && search.text.contains("line 3001 (line excerpt)"))
        #expect(!search.text.contains("UNSEEN_A_SENTINEL") && !search.text.contains("UNSEEN_B_SENTINEL"))
        #expect(search.byteCount <= CodingInvestigationRequest.maxObservationBytes)
        try await approve()
        #expect(session.calls == 2 && session.phase == .needsLocalReview && session.pending == nil && session.observations.count == 1)
        await session.prepareRequested(index: index)
        let read = try #require(session.pending)
        #expect(read.id == 2 && read.text.contains("def target_token(value):\n    return value\n"))
        #expect(!read.text.contains("UNSEEN_B_SENTINEL"))
        try await approve()
        #expect(session.phase == .complete && session.calls == 3 && session.finalPlan?.steps.first?.evidence == [1,2])
        let report = try #require(session.report())
        #expect(report.contains("No files were edited, commands executed or tests run"))
        #expect(!report.contains("UNSEEN_A_SENTINEL") && !report.contains("EXCLUDED_FILE_SENTINEL"))
        #expect(try index.root.read("a.py").sameVersion(as: before))
        #expect(try index.root.read("b.py").sameVersion(as: beforeB))
        #expect(try index.root.read("excluded.txt").sameVersion(as: excluded))
        await #expect(throws: ProjectProblem.self) { try await session.handoff(goal: "Fresh", files: [3], index: index) }
        let guided = try await session.handoff(goal: "Fresh", files: [1,2], index: index)
        #expect(guided.names == ["a.py","b.py"])
        try disk.write("a.py", "new competing owner bytes\n")
        await #expect(throws: ProjectProblem.self) { try await session.handoff(goal: "Fresh", files: [1], index: index) }
    }

    @Test func invalidRequestsDeniedRepeatsAndSourceDriftRemainFailClosed() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (index, request) = try setup(disk)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let session = CodingInvestigationSession(request: request, endpoint: endpoint, modelName: "investigator", sessionID: nil, clientID: UUID())
        let invalid = [#"{"kind":"read","file":3,"firstLine":1,"lastLine":1,"reason":"outside"}"#,
                       #"{"kind":"read","file":1,"firstLine":1,"lastLine":1000000,"reason":"too broad"}"#,
                       #"{"kind":"read","file":1.0,"firstLine":1,"lastLine":2,"reason":"decimal"}"#,
                       #"{"kind":"search","files":[1,1],"literal":"target","reason":"duplicate"}"#,
                       #"{"kind":"search","files":[1],"literal":"\n","reason":"control"}"#,
                       #"{"kind":"search","files":[1],"literal":"x","reason":"bad","command":"ls"}"#,
                       #"{"kind":"plan","summary":"claim","steps":[{"title":"guess","description":"no evidence","evidence":[1]}],"checks":["test"],"risks":[]}"#]
        let insufficient = #"{"kind":"insufficient","summary":"No reviewed observations were supplied","risks":["Owner declined further source disclosure"]}"#
        #expect(try CodingInvestigationReply.decode(insufficient, request: request, observationIDs: [], used: [], allowAction: false)
            == .insufficient(.init(summary: "No reviewed observations were supplied", risks: ["Owner declined further source disclosure"])))
        for value in invalid {
            #expect(throws: ProjectProblem.self) { try CodingInvestigationReply.decode(value, request: request, observationIDs: [], used: [], allowAction: true) }
        }
        let read = #"{"kind":"read","file":2,"firstLine":2,"lastLine":3,"reason":"why"}"#
        guard case .action(let action) = try CodingInvestigationReply.decode(read, request: request, observationIDs: [], used: [], allowAction: true) else { Issue.record("Valid action rejected"); return }
        #expect(throws: ProjectProblem.self) { try CodingInvestigationReply.decode(read, request: request, observationIDs: [], used: [action.signature], allowAction: true) }
        #expect(throws: ProjectProblem.self) { try CodingInvestigationReply.decode(read, request: request, observationIDs: [], used: [], allowAction: false) }
        await session.prepareInitialRead(file: 2, first: 2, last: 3, index: index)
        #expect(session.phase == .reviewObservation && session.calls == 0)
        session.declineRequested()
        #expect(session.phase == .ready && session.observedFiles.isEmpty && session.pending == nil)
        await session.prepareInitialRead(file: 2, first: 2, last: 3, index: index)
        #expect(session.pending == nil && session.issue != nil)
        session.declineRequested()
        await session.prepareInitialRead(file: 2, first: 1, last: 2, index: index)
        #expect(session.phase == .reviewObservation)
        let displayed = try session.preparedRequest(index: index)
        #expect(displayed.prompt.contains("UNSEEN_B_SENTINEL")) // explicitly chosen initial lines only
        try disk.write("b.py", "competing replacement\n")
        #expect(throws: ProjectProblem.self) { try session.validate(index: index) }
        session.pause()
        #expect(session.phase == .stopped && session.pending == nil && session.observations.isEmpty && session.calls == 0)
    }

    @Test func newlyIgnoredManifestNeverDisclosesEvenOnPreviouslyApprovedExactRequest() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("a.py", "value = 1\n")
        _ = try await disk.git(["init", "-q"])
        let root = try ProjectFolderScope(disk.url), index = try await ProjectIndex.load(root)
        let request = try CodingInvestigationRequest(goal: "Investigate", candidates: ["a.py"], index: index)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InvestigationFixtureProtocol.self]
        let transport = URLSession(configuration: config); defer { transport.invalidateAndCancel() }
        let client = OMLXClient(endpoint: endpoint, session: transport)
        let session = CodingInvestigationSession(request: request, endpoint: endpoint, modelName: "investigator", sessionID: nil, clientID: client.reviewedClientID)
        let exact = try session.preparedRequest(index: index)
        let approved = try #require(CodingModelConsent(reviewed: exact).consume(exact))
        let before = try root.read("a.py")
        try disk.write(".gitignore", "a.py\n")
        await session.submit(authorized: approved, client: client, currentIndex: { index })
        #expect(session.phase == .stopped && session.calls == 0 && session.observations.isEmpty)
        #expect(session.issue?.contains("ignored") == true)
        #expect(try root.read("a.py").sameVersion(as: before))
        let localOnly = CodingInvestigationSession(request: request, endpoint: endpoint, modelName: "investigator", sessionID: nil, clientID: client.reviewedClientID)
        await localOnly.prepareInitialRead(file: 1, first: 1, last: 1, index: index)
        #expect(localOnly.pending == nil && localOnly.observedFiles.isEmpty && localOnly.calls == 0)
        #expect(localOnly.issue?.contains("ignored") == true)
    }

}
