import ChipmunkCore
import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ModelReplyDispositionTests {
    @Test func actualLocalChatAndUsageAgreeOnOutputLimitFilterEmptyAndToolFinish() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        for (prompt, state, title) in [
            ("fixture-output-limit", MessageState.interrupted, "Reply reached the output limit"),
            ("fixture-content-filter", .failed, "Reply filtered"),
            ("fixture-empty-reply", .failed, "Empty reply"),
            ("fixture-unsupported-finish", .failed, "Unsupported model response")
        ] {
            model.draftPrompt = prompt
            model.sendDraft()
            try await fixture.finish()
            #expect(model.current?.messages.last?.state == state)
            #expect(model.errorNotice?.title == title)
        }
        let summary = model.usage.snapshot().day
        #expect(summary.requests == 4 && summary.completed == 0 && summary.interrupted == 1 && summary.failed == 3)
        #expect(model.current?.messages.contains { $0.role == .assistant && $0.state == .interrupted && !$0.content.isEmpty } == true)
    }
}
