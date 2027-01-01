import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ChipCompanionTests {
    @Test func coachAndQuizModesAddDifferentInstructionsAndClearResetsMode() throws {
        let chip = ChipConversation()
        #expect(chip.systemPrompt == ChipConversation.instructions)
        #expect(chip.systemPrompt.contains("one short question") && chip.systemPrompt.contains("Wait for their attempt"))
        chip.mode = .coach
        let first = chip.systemPrompt
        #expect(first.hasPrefix(ChipConversation.instructions))
        chip.mode = .quiz
        #expect(chip.systemPrompt != first && chip.systemPrompt.contains("one question"))
        chip.mode = .ideas
        #expect(chip.systemPrompt.contains("three"))
        #expect(chip.attach(title: "Selected text", text: "Hello"))
        chip.clear()
        #expect(chip.excerpt == nil && chip.mode == .chat)
        #expect(chip.systemPrompt == ChipConversation.instructions)
    }

    @Test func excerptsAreVisibleRemovableAndBoundToTheCorrectTurn() throws {
        let chip = ChipConversation()
        #expect(!chip.attach(title: "Blank", text: "\n   "))
        #expect(!chip.attach(title: "Too long", text: String(repeating: "x", count: ChipConversation.excerptLimit + 1)))
        #expect(chip.attach(title: "First", text: "Not shared"))
        chip.removeExcerpt()
        #expect(chip.attach(title: "Report", text: "Line 1\nLine 2"))
        #expect(chip.messages.isEmpty && chip.begin(retry: false) == nil)
        chip.draft = "Explain it"
        let turn = try #require(chip.begin(retry: false)?.first)
        #expect(chip.excerpt == nil && chip.displayText(turn) == "Explain it")
        #expect(turn.content == "Explain it\n\n> Report\n> Line 1\n> Line 2")
        #expect(chip.sharedExcerpt(for: turn.id)?.title == "Report")
        chip.finish(.failed)
        #expect(chip.attach(title: "Future", text: "Next turn only"))
        let retry = try #require(chip.begin(retry: true))
        #expect(retry.map(\.content) == [turn.content])
        #expect(chip.excerpt?.title == "Future")
        chip.finish(.complete)
        chip.clear()
        #expect(chip.sharedExcerpt(for: turn.id) == nil && chip.excerpt == nil)
    }

    @Test func selectedContextIsPrivateUntilSentAndHandoffDoesNotSend() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.draftPrompt = "regular-task"
        model.chip.mode = .quiz
        model.chip.draft = "Start"
        #expect(model.chip.attach(title: "Excerpt", text: "private-plan"))
        #expect(!model.isGenerating)
        model.sendToChip()
        try await fixture.finish()
        let response = try #require(model.chip.messages.last)
        #expect(response.state == .complete && response.content == "first saw-private")
        #expect(model.sessions.isEmpty && model.current == nil)
        model.appendToChat(ComposerReference.quoted(name: "Chip’s reply", content: response.content))
        #expect(model.draftPrompt == "regular-task\n\n> Chip’s reply\n> first saw-private")
        #expect(model.current == nil && !model.isGenerating)
        model.artifacts.create(title: "Answer", body: response.content)
        model.chip.clear()
        #expect(model.artifacts.selected?.body == response.content)
    }
}
