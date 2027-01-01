import Foundation
import Testing
@testable import ChipmunkApp

struct CloudStreamReliabilityTests {
    private func turn(_ provider: CloudProvider) -> CloudTurn {
        CloudTurn(provider: provider, model: "fixture", connection: UUID(), chatID: nil, nextEvent: nil,
                  prompt: "Question", context: [], instructions: "Answer", budget: 1024, expires: Date.distantFuture)
    }

    @Test func SSEFramingSupportsCRLFHeartbeatsAndMultilineDataButBoundsEvents() throws {
        var frame = CloudSSEFrame()
        let heartbeat = try frame.feed(": heartbeat\r")
        let eventName = try frame.feed("event: response.output_text.delta\r")
        let first = try frame.feed(#"data: {"type":"response.output_text.delta","# + "\r")
        let second = try frame.feed(#"data: "delta":"hello"}"# + "\r")
        #expect(heartbeat == nil && eventName == nil && first == nil && second == nil)
        let assembled = try frame.feed("\r")
        let event = try #require(assembled)
        var parser = CloudStream(turn: turn(.openAI))
        let text = try parser.consume(event)
        #expect(text == "hello")
        let pending = try frame.feed(#"data: {"type":"response.completed","response":{"status":"completed"}}"#)
        #expect(pending == nil)
        let terminal = frame.finish()
        let finish = try #require(terminal)
        _ = try parser.consume(finish)
        #expect(parser.complete)
        #expect(throws: CloudIssue.tooLarge) {
            _ = try frame.feed("data: " + String(repeating: "a", count: CloudSSEFrame.maximumEventBytes + 1))
        }
    }

    @Test func typedCloudFinishReasonsAndNoToolOrEmptySuccess() throws {
        var openAI = CloudStream(turn: turn(.openAI))
        _ = try openAI.consume(#"data: {"type":"response.output_text.delta","delta":"partial"}"#)
        #expect(throws: CloudIssue.outputLimit) {
            _ = try openAI.consume(#"data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#)
        }
        var grok = CloudStream(turn: turn(.grok))
        #expect(throws: CloudIssue.unsupportedOutput) {
            _ = try grok.consume(#"data: {"type":"response.output_item.added","item":{"type":"function_call"}}"#)
        }
        var anthropic = CloudStream(turn: turn(.anthropic))
        #expect(throws: CloudIssue.contextLimit) {
            _ = try anthropic.consume(#"data: {"type":"message_delta","delta":{"stop_reason":"model_context_window_exceeded"}}"#)
        }
        var overloaded = CloudStream(turn: turn(.anthropic))
        #expect(throws: CloudIssue.overloaded) {
            _ = try overloaded.consume(#"data: {"type":"error","error":{"type":"overloaded_error","message":"private detail"}}"#)
        }
        #expect(!CloudIssue.overloaded.localizedDescription.contains("private detail"))
        var empty = CloudStream(turn: turn(.openAI))
        _ = try empty.consume(#"data: {"type":"response.output_text.delta","delta":" "}"#)
        #expect(throws: CloudIssue.emptyReply) {
            _ = try empty.consume(#"data: {"type":"response.completed","response":{"status":"completed"}}"#)
        }
        var gemini = CloudStream(turn: turn(.gemini))
        let partial = try gemini.consume(#"data: {"candidates":[{"content":{"parts":[{"text":"partial"}]},"finishReason":"MAX_TOKENS"}]}"#)
        #expect(partial == "partial")
        #expect(throws: CloudIssue.outputLimit) { try gemini.endOfStream() }
        #expect(CloudIssue.outputLimit.interruptedReply && !CloudIssue.filtered.interruptedReply)
    }
}
