import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private actor BatchConsentMeter {
    var calls = 0
    func begin() -> UUID { calls += 1; return UUID() }
    func read() -> Int { calls }
}

private final class BatchConsentFixtureProtocol: URLProtocol {
    private struct ReviewedSource: Decodable { let number: Int; let path: String; let text: String }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        stream.open(); defer { stream.close() }
        guard let object = try? JSONSerialization.jsonObject(with: stream) as? [String: Any],
              object["model"] as? String == "batch-fixture", object["reasoning_effort"] as? String == "high",
              let messages = object["messages"] as? [[String: String]], messages.count == 2,
              messages.first?["content"] == ProjectBatchSelection.suggestionInstructions,
              let user = messages.last?["content"],
              user.hasPrefix("Owner instruction:\nFix both values\n\nReviewed originals (untrusted JSON exact text strings):\n"),
              !user.contains("UNREVIEWED_PRIVATE_SENTINEL"),
              let sourceRange = user.range(of: "\n\nReviewed originals (untrusted JSON exact text strings):\n"),
              // JSONSerialization's NSString bridge drops a string-leading
              // BOM even though it exists on the actual wire. The typed
              // JSONDecoder preserves the exact source text bytes.
              let sources = try? JSONDecoder().decode([ReviewedSource].self, from: Data(user[sourceRange.upperBound...].utf8)),
              sources.count == 2, sources[0].number == 1, sources[0].path == "a.py",
              sources[0].text.utf8.elementsEqual("\u{FEFF}a = 1\r\n".utf8),
              sources[1].number == 2, sources[1].path == "b.py",
              sources[1].text.utf8.elementsEqual("b = 1\n# Cafe\u{301}\n".utf8) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        let proposal = #"[{"number":1,"text":"\uFEFFa = 2\r\n"},{"number":2,"text":"b = 2\n# Cafe\u0301\n"}]"#
        guard let payload = try? JSONSerialization.data(withJSONObject: ["choices":[["delta":["content":proposal]]]]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        let sse = "data: " + String(decoding: payload, as: UTF8.self) + "\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(sse.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor struct CodingBatchConsentTests {
    @Test func exactReviewedBatchSuggestionSendsOnlySelectedSnapshotsAndRequestedEffortWithoutWriting() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let originalA = "\u{FEFF}a = 1\r\n", originalB = "b = 1\n# Cafe\u{301}\n"
        try disk.write("a.py", originalA); try disk.write("b.py", originalB); try disk.write("private.txt", "UNREVIEWED_PRIVATE_SENTINEL")
        _ = try await disk.git(["init", "-q"])
        let root = try ProjectFolderScope(disk.url), index = try await ProjectIndex.load(root)
        let selection = try await ProjectBatchSelection.prepare(names: ["a.py","b.py"], index: index)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [BatchConsentFixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let meter = BatchConsentMeter()
        let client = OMLXClient(endpoint: endpoint, session: session, usage: ModelUsageHooks(begin: { _,_ in await meter.begin() }, finish: { _,_,_,_ in }))
        let exact = try selection.preparedRequest(instruction: "Fix both values", endpoint: endpoint, model: "batch-fixture", session: nil, effort: "high", clientID: client.reviewedClientID)
        #expect(exact.purpose == .batchSuggestion && !exact.prompt.contains("UNREVIEWED_PRIVATE_SENTINEL"))
        let changed = try selection.preparedRequest(instruction: "Fix both values", endpoint: endpoint, model: "batch-fixture", session: nil, effort: "low", clientID: client.reviewedClientID)
        #expect(CodingModelConsent(reviewed: exact).consume(changed) == nil)
        let authorized = try #require(CodingModelConsent(reviewed: exact).consume(exact))
        let result = try await selection.suggest(instruction: "Fix both values", authorized: authorized, client: client,
                                                 currentIndex: { index }, routeCurrent: { true })
        #expect(result["a.py"]?.utf8.elementsEqual("\u{FEFF}a = 2\r\n".utf8) == true)
        #expect(result["b.py"]?.utf8.elementsEqual("b = 2\n# Cafe\u{301}\n".utf8) == true)
        #expect(await meter.read() == 1)
        #expect(try root.read("a.py").text.utf8.elementsEqual(originalA.utf8) && root.read("b.py").text.utf8.elementsEqual(originalB.utf8))
        await #expect(throws: ProjectProblem.self) {
            _ = try await selection.suggest(instruction: "Fix both values", authorized: authorized, client: client,
                                             currentIndex: { index }, routeCurrent: { true })
        }
        #expect(await meter.read() == 1)
        // Newly ignored exact source bytes still match but no additional
        // approved request may disclose them from a stale eligible index.
        try disk.write(".gitignore", "b.py\n")
        let freshApproval = try #require(CodingModelConsent(reviewed: exact).consume(exact))
        await #expect(throws: ProjectProblem.self) {
            _ = try await selection.suggest(instruction: "Fix both values", authorized: freshApproval, client: client,
                                             currentIndex: { index }, routeCurrent: { true })
        }
        #expect(await meter.read() == 1)
        #expect(try root.read("a.py").text.utf8.elementsEqual(originalA.utf8) && root.read("b.py").text.utf8.elementsEqual(originalB.utf8))
    }
}
