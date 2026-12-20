import Foundation
import Testing
@testable import ChipmunkCore

struct OllamaStreamParserTests {
    private func tokenLine(_ content: String) -> String {
        "{\"message\":{\"role\":\"assistant\",\"content\":\"\(content)\"}}\n"
    }
    private func doneLine(_ reason: String = "stop") -> String {
        "{\"done\":true,\"done_reason\":\"\(reason)\"}\n"
    }

    @Test func validCompletion() {
        let body = Data((tokenLine("Hello") + tokenLine(" world") + doneLine()).utf8)
        let result = OllamaStreamParser.parse(body: body)
        #expect(result.fullText == "Hello world")
        #expect(result.completed)
        #expect(result.doneReason == "stop")
        #expect(result.malformed == 0)
    }

    @Test func truncatedStreamWithoutDoneRecordIsNotComplete() {
        let body = Data((tokenLine("Hello") + tokenLine(" world")).utf8)
        let result = OllamaStreamParser.parse(body: body)
        #expect(result.fullText == "Hello world") // partial text preserved
        #expect(!result.completed)
        #expect(result.malformed == 0)
    }

    @Test func truncatedMidLineCountsAsMalformed() {
        let body = Data((tokenLine("Hello") + "{\"message\":{\"content\":\" wor").utf8)
        let result = OllamaStreamParser.parse(body: body)
        #expect(result.fullText == "Hello")
        #expect(!result.completed)
        #expect(result.malformed == 1)
    }

    @Test func malformedLineCountedButGoodTokensKept() {
        let body = Data((tokenLine("Hi") + "not json{\n" + doneLine()).utf8)
        let result = OllamaStreamParser.parse(body: body)
        #expect(result.fullText == "Hi")
        #expect(result.completed)
        #expect(result.malformed == 1)
    }

    @Test func incrementalFeedReturnsTokens() {
        var parser = OllamaStreamParser()
        #expect(parser.feed(tokenLine("Hello").trimmingCharacters(in: .newlines)) == "Hello")
        #expect(parser.feed(doneLine().trimmingCharacters(in: .newlines)) == nil)
        #expect(parser.completed)
        #expect(parser.result().fullText == "Hello")
    }

    @Test func utf8TokenPreserved() {
        let body = Data([tokenLine("🐿️ hi"), doneLine()].joined().utf8)
        let result = OllamaStreamParser.parse(body: body)
        #expect(result.fullText == "🐿️ hi")
        #expect(result.completed)
    }
}
