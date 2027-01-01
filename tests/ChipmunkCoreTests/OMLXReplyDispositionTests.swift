import Foundation
import Testing
@testable import ChipmunkCore

struct OMLXReplyDispositionTests {
    @Test func terminalReasonsDoNotMisrepresentCompleteText() {
        #expect(OMLXStreamResult(fullText: "partial", completed: true, doneReason: "length").disposition == .outputLimit)
        #expect(OMLXStreamResult(fullText: "partial", completed: true, doneReason: "content_filter").disposition == .filtered)
        #expect(OMLXStreamResult(fullText: " ", completed: true, doneReason: "stop").disposition == .empty)
        #expect(OMLXStreamResult(fullText: "partial", completed: true, doneReason: "tool_calls").disposition == .unsupportedFinish)
        #expect(OMLXStreamResult(fullText: "partial", completed: true, doneReason: "stop", malformed: 1).disposition == .malformed)
        #expect(OMLXStreamResult(fullText: "partial", completed: false).disposition == .incomplete)
        #expect(OMLXStreamResult(fullText: "answer", completed: true, doneReason: "stop").disposition == .complete)
    }

    @Test func unexpectedToolChoiceAndTextAfterFinishAreNeverAcceptedAsComplete() {
        var parser = OMLXStreamParser()
        _ = parser.feed(#"data: {"choices":[{"index":0,"delta":{"content":"safe"}}]}"#)
        #expect(parser.feed(#"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"function":{"name":"unexpected"}}]}}]}"#) == nil)
        _ = parser.feed(#"data: {"choices":[{"index":0,"finish_reason":"stop"}]}"#)
        #expect(parser.feed(#"data: {"choices":[{"index":0,"delta":{"content":"late"}}]}"#) == nil)
        #expect(parser.result().fullText == "safe" && parser.result().disposition == .malformed)
        var multi = OMLXStreamParser()
        #expect(multi.feed(#"data: {"choices":[{"index":0,"delta":{"content":"a"}},{"index":1,"delta":{"content":"b"}}]}"#) == nil)
        _ = multi.feed(#"data: {"choices":[{"index":0,"finish_reason":"stop"}]}"#)
        #expect(multi.result().disposition == .malformed)
        var rawError = OMLXStreamParser()
        _ = rawError.feed(#"data: {"choices":[{"delta":{"content":"answer"}}]}"#)
        _ = rawError.feed(#"data: {"choices":[{"finish_reason":"stop"}]}"#)
        _ = rawError.feed(#"data: {"error":{"message":"private provider detail"}}"#)
        #expect(rawError.result().disposition == .malformed)
    }
}
