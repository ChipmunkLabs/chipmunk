import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

struct TranscriptFindTests {
    func message(_ content: String, role: MessageRole = .user) -> ChatMessage {
        ChatMessage(position: 1, role: role, content: content, state: .complete)
    }

    @Test func matchesAreLocalLiteralAndConversationOrdered() async throws {
        let first = message("🌰 A café appears twice: CAFÉ.")
        let second = message("No match")
        let third = message("Another cafe\nwith a line break", role: .assistant)
        let results = try await TranscriptSearch.load([first, second, third], term: "CAFE")
        #expect(results.map(\.id) == [first.id, third.id])
        #expect(results[0].match == "café")
        #expect(results[0].before.contains("🌰"))
        #expect(results[1].role == .assistant)
        #expect(TranscriptSearch.matches([first], term: ".*").isEmpty)
        #expect(TranscriptSearch.matches([first], term: "").isEmpty)
    }

    @Test func boundedExcerptRetainsMatch() {
        let entry = message(String(repeating: "x", count: 1000) + "🌰 needle " + String(repeating: "x", count: 1000))
        let result = TranscriptSearch.matches([entry], term: "needle").first
        #expect(result?.match == "needle")
        #expect(result?.before.hasPrefix("…") == true)
        #expect(result?.after.hasSuffix("…") == true)
        #expect((result?.before.count ?? 1000) <= 36)
        #expect((result?.after.count ?? 1000) <= 66)
    }

    @Test func navigationWrapsAndKeepsSelectedMessageOnRefresh() {
        let items = [message("needle"), message("with needle"), message("needle again")]
        let matches = TranscriptSearch.matches(items, term: "needle")
        var state = TranscriptFindSelection()
        state.replace(with: matches)
        #expect(state.selected?.id == items[0].id)
        state.move(forward: false)
        #expect(state.selected?.id == items[2].id)
        state.move(forward: true)
        #expect(state.selected?.id == items[0].id)
        state.move(forward: true)
        #expect(state.selected?.id == items[1].id)
        state.replace(with: Array(matches.dropFirst()), preserveSelection: true)
        #expect(state.position == 0 && state.selected?.id == items[1].id)
        state.replace(with: matches)
        #expect(state.selected?.id == items[0].id)
        state.replace(with: [])
        state.move(forward: false)
        #expect(state.selected == nil && state.position == 0)
    }

    @Test func requestIdentityIncludesExactConversationAndTrimmedQuery() {
        let first = Session(id: "first", messages: [message("needle")])
        var changed = first
        changed.messages.append(message("needle"))
        let other = Session(id: "other", updatedAt: first.updatedAt, messages: first.messages)
        #expect(TranscriptFindRequest(session: first, term: " needle ") == TranscriptFindRequest(session: first, term: "needle"))
        #expect(TranscriptFindRequest(session: first, term: "needle") != TranscriptFindRequest(session: changed, term: "needle"))
        #expect(TranscriptFindRequest(session: first, term: "needle") != TranscriptFindRequest(session: other, term: "needle"))
    }
}
