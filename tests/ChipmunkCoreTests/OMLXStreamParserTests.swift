import Foundation
import Testing
@testable import ChipmunkCore

struct OMLXStreamParserTests {
    // Fixtures use the shape oMLX actually emits: `data:` chunks of
    // chat.completion.chunk, a finish chunk with a non-null
    // finish_reason, then `data: [DONE]`.
    private func contentChunk(_ content: String) -> String {
        "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(content)\"},\"finish_reason\":null}]}\n\n"
    }
    private func finishChunk(_ reason: String = "stop") -> String {
        "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"\(reason)\"}]}\n\n"
    }
    private let doneSentinel = "data: [DONE]\n\n"

    @Test func validCompletion() {
        let body = Data((contentChunk("Hello") + contentChunk(" world") + finishChunk() + doneSentinel).utf8)
        let result = OMLXStreamParser.parse(body: body)
        #expect(result.fullText == "Hello world")
        #expect(result.completed)
        #expect(result.doneReason == "stop")
        #expect(result.malformed == 0)
    }

    @Test func doneSentinelWithoutFinishChunkIsNotComplete() {
        // [DONE] alone is not a completion record.
        let body = Data((contentChunk("Hello") + contentChunk(" world") + doneSentinel).utf8)
        let result = OMLXStreamParser.parse(body: body)
        #expect(result.fullText == "Hello world") // partial text preserved
        #expect(!result.completed)
        #expect(result.malformed == 0)
    }

    @Test func truncatedMidLineCountsAsMalformed() {
        let body = Data((contentChunk("Hello") + "data: {\"choices\":[{\"delta\":{\"content\":\" wor").utf8)
        let result = OMLXStreamParser.parse(body: body)
        #expect(result.fullText == "Hello")
        #expect(!result.completed)
        #expect(result.malformed == 1)
    }

    @Test func malformedLineCountedButGoodTokensKept() {
        let body = Data((contentChunk("Hi") + "data: not json{\n\n" + finishChunk() + doneSentinel).utf8)
        let result = OMLXStreamParser.parse(body: body)
        #expect(result.fullText == "Hi")
        #expect(result.completed)
        #expect(result.malformed == 1)
    }

    @Test func incrementalFeedReturnsTokens() {
        var parser = OMLXStreamParser()
        #expect(parser.feed(contentChunk("Hello").trimmingCharacters(in: .newlines)) == "Hello")
        #expect(parser.feed(finishChunk().trimmingCharacters(in: .newlines)) == nil)
        #expect(parser.completed)
        #expect(parser.result().fullText == "Hello")
    }

    @Test func utf8TokenPreserved() {
        let body = Data([contentChunk("🐿️ hi"), finishChunk(), doneSentinel].joined().utf8)
        let result = OMLXStreamParser.parse(body: body)
        #expect(result.fullText == "🐿️ hi")
        #expect(result.completed)
    }
    @Test func reportedUsageEventsAreCountedWithoutInventingMissingAmounts() {
        var parser = OMLXStreamParser()
        _ = parser.feed(#"data: {"choices":[{"delta":{"content":"Hi"}}]}"#)
        _ = parser.feed(#"data: {"choices":[{"finish_reason":"stop"}]}"#)
        #expect(parser.result().inputTokens == nil && parser.result().outputTokens == nil)
        _ = parser.feed(#"data: {"choices":[],"usage":{"prompt_tokens":23,"completion_tokens":4}}"#)
        #expect(parser.result().inputTokens == 23 && parser.result().outputTokens == 4)
        _ = parser.feed(#"data: {"choices":[],"usage":{"prompt_tokens":true,"completion_tokens":-1}}"#)
        #expect(parser.result().inputTokens == 23 && parser.result().outputTokens == 4)
        var bad = OMLXStreamParser()
        _ = bad.feed(#"data: {"choices":[],"usage":{"prompt_tokens":2.3,"completion_tokens":"4"}}"#)
        #expect(bad.result().inputTokens == nil && bad.result().outputTokens == nil)
    }
}
