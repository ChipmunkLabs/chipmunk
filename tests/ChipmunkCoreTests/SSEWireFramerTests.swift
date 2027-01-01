import Foundation
import Testing
@testable import ChipmunkCore

struct SSEWireFramerTests {
    private func body(_ ending: String) -> String {
        [
            ": heartbeat",
            "event: ignored",
            #"data: {"choices":[{"delta":{"content":"안녕 🐿️"},"#,
            #"data: "finish_reason":null}]}"#,
            "",
            #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#,
            "",
            "data: [DONE]",
            "",
            ""
        ].joined(separator: ending)
    }
    @Test func allSpecLineEndingsAndMultilineDataAreEquivalentAndComplete() {
        for newline in ["\n", "\r\n", "\r"] {
            let result = OMLXStreamParser.parse(body: Data(body(newline).utf8))
            #expect(result.fullText == "안녕 🐿️")
            #expect(result.completed && result.disposition == .complete && result.malformed == 0)
        }
        var parser = OMLXStreamParser()
        #expect(parser.feed("data: [DONE]\r") == nil)
        #expect(parser.result().malformed == 0)
    }

    @Test func truncatedTerminalAndMalformedUTF8CannotCertifyCompletion() {
        let partial = #"data: {"choices":[{"delta":{"content":"visible"}}]}"# + "\r\r"
        let terminal = #"data: {"choices":[{"finish_reason":"stop"}]}"#
        let truncated = OMLXStreamParser.parse(body: Data((partial + terminal).utf8))
        #expect(truncated.fullText == "visible" && !truncated.completed && truncated.malformed == 1)
        var corrupt = Data(partial.utf8)
        corrupt += Data([0xff, 13, 13])
        corrupt += Data((terminal + "\r\r").utf8)
        let bad = OMLXStreamParser.parse(body: corrupt)
        #expect(bad.fullText == "visible" && bad.completed && bad.disposition == .malformed)
    }
    @Test func exactFramingLimitsAndBOMAreBounded() throws {
        var wire = SSEWireFramer(maximumLineBytes: 64, maximumEventBytes: 8, maximumStreamBytes: 128)
        var events: [SSEWireFramer.Output] = []
        for byte in "\u{FEFF}data: abc\r\ndata: de\r\n\r\n".utf8 {
            if let event = try wire.feed(byte) { events.append(event) }
        }
        #expect(events == [.event("data:abc\nde")])
        var tooLong = SSEWireFramer(maximumLineBytes: 3, maximumEventBytes: 8, maximumStreamBytes: 128)
        #expect(throws: SSEWireFramer.Issue.self) {
            for byte in "abcd".utf8 { _ = try tooLong.feed(byte) }
        }
    }

    @Test func actualLocalClientPreservesFragmentedCRLFUnicodeAndMultilineEvents() async throws {
        let id = UUID().uuidString
        let payload = Data(body("\r\n").utf8)
        // One-byte chunks split both CRLF and all multibyte Unicode scalars.
        ChunkedURLProtocol.register(id: id, chunks: payload.map { Data([$0]) }, stallAfterChunks: false)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ChunkedURLProtocol.unregister(id: id) }
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:9876/\(id)/v1"))
        let client = OMLXClient(endpoint: endpoint, session: session)
        let result = try await client.streamChat(model: "fixture", messages: [.init(position: 0, role: .user, content: "Synthetic", state: .complete)]) { _ in }
        #expect(result.fullText == "안녕 🐿️" && result.disposition == .complete && result.malformed == 0)
    }
}
