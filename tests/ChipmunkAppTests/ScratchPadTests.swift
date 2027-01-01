import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct ScratchPadTests {
    private func setup(_ pad: ScratchPad) {
        pad.document = "🐿 Soil\nWater\nSun\nShade"
        pad.selection = (pad.document as NSString).range(of: "Water\nSun")
        pad.instruction = "Turn the selected lines into a checklist."
    }

    @Test func previewAppliesToUTF16SelectionAndCanUndoExactlyOnce() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let pad = fixture.model.scratch
        setup(pad)
        let original = pad.document
        pad.propose(window: 2, model: fixture.model)
        let edit = try #require(pad.preview)
        #expect(edit.patch.files.first?.additions == 2)
        #expect(pad.document == original && !pad.canUndo && !pad.audio.recording)
        pad.apply(edit.id, window: 2)
        #expect(pad.document == "🐿 Soil\n- [ ] Water\n- [ ] Sun\nShade")
        #expect(pad.selectedText == "- [ ] Water\n- [ ] Sun")
        pad.apply(edit.id, window: 2)
        #expect(pad.recent.count == 1)
        pad.undo(window: 3)
        #expect(pad.canUndo)
        pad.undo(window: 2)
        #expect(pad.document == original && !pad.canUndo)
        #expect(!pad.recent.joined().contains("Water"))
    }

    @Test func staleWindowSelectionRevisionAndExpiryNeverApply() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let pad = f.model.scratch
        setup(pad)
        let start = Date()
        let original = pad.document
        for i in 0...5 {
            setup(pad)
            pad.propose(window: 3, model: f.model, now: start)
            let id = try #require(pad.preview?.id)
            switch i {
            case 0: pad.focusLost(window: 3)
            case 1: pad.selection = (pad.document as NSString).range(of: "Shade")
            case 2: pad.document += "!"; pad.document = original
            case 3: pad.instruction = "Sort lines"
            default: break
            }
            pad.apply(id, window: i == 4 ? 7 : 3, now: start + (i == 5 ? 121 : 0))
            #expect(pad.document == original && pad.grant == nil)
        }
    }

    @Test func lateTranscriptsAndModelCompletionsAreIgnoredAfterStop() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, pad = m.scratch
        setup(pad)
        let old = try #require(pad.begin(window: 5))
        let before = pad.instruction
        pad.stop()
        pad.transcribed("replace everything", for: old)
        pad.received("ignore", for: old)
        #expect(pad.instruction == before && pad.preview == nil)
        let valid = try #require(pad.begin(window: 5))
        pad.transcribed("Stop!", for: valid)
        #expect(pad.grant == nil && pad.instruction.isEmpty)
        pad.route = .local
        pad.instruction = "Simplify"
        pad.propose(window: 5, model: m)
        #expect(pad.planning)
        pad.focusLost(window: 5)
        try await f.finish()
        #expect(pad.preview == nil && !pad.planning)
        pad.propose(window: 5, model: m)
        try await f.finish()
        #expect(pad.preview != nil)
        #expect(!pad.audio.enabled && !pad.audio.recording && m.current == nil)
        pad.reset()
        #expect(pad.grant == nil && pad.document.isEmpty)
    }

    @Test func unsupportedInstructionsHaveNoEffect() {
        #expect(ScratchPad.transform("email this to someone", text: "x") == nil)
        #expect(ScratchPad.transform("number lines", text: "- item\n\n* next\n") == "1. item\n\n2. next\n")
        #expect(ScratchPad.transform("sort lines", text: "B\nA\n") == "A\nB\n")
        #expect(ScratchPad.transform("checklist", text: "- [x] one\n  - two") == "- [x] one\n  - [ ] two")
    }
}
