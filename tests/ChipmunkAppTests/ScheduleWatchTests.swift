import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct ScheduleWatchTests {
    let day: TimeInterval = 86400
    let first = Date(timeIntervalSince1970: 1_800_000_000) // 08:00 UTC

    func job(_ id: UUID, model: String = "second") -> ScheduledPrompt {
        var task = ScheduledPrompt(title: "Release", prompt: "List changes", modelID: model,
                                   endpoint: "http://localhost:1234/v1", start: first, zoneID: "UTC", cadence: .daily)
        task.scope = ScheduleScope(artifactID: id, rule: .blockers)
        return task
    }

    @Test func checkBaselineQuietUnchangedNewBlockerAndTeamHandoff() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let model = f.model, book = model.schedule, library = model.artifacts
        let id = try #require(library.create(title: "Issues", body: "Open"))
        var task = job(id)
        task.scope?.quiet = .init(start: 22, end: 9)
        task.scope?.preference = .init(text: "private-plan", expires: first + day * 2)
        #expect(task.isQuiet(at: first))
        #expect(!task.isQuiet(at: first + 3600))
        #expect(book.save(task, at: first - day))
        book.tick(using: model, at: first)
        #expect(book.runs.isEmpty)
        book.tick(using: model, at: first + 3600)
        #expect(book.tasks.first?.baseline?.text == "Open")
        #expect(book.runs.count == 1 && book.unread == 0 && !model.isGenerating)
        book.tick(using: model, at: first + day + 3600)
        #expect(book.runs.count == 1 && book.tasks.first?.lastSummary == "No changes since the last check.")
        library.edit(id, body: "Done\n- [x] blocked by tools\nNot blocked")
        library.flush()
        book.tick(using: model, at: first + day * 2 + 3600)
        #expect(book.runs.count == 1 && book.tasks.first?.lastSummary == "No new blockers.")
        library.edit(id, body: "Done\n@Sage BLOCKED regular-task\n@Other")
        library.flush()
        book.tick(using: model, at: first + day * 3 + 3600)
        try await f.finish()
        let run = try #require(book.runs.first)
        #expect(run.change?.blockers == ["@Sage BLOCKED regular-task"])
        #expect(run.state == .complete && run.preference == nil)
        #expect(run.output.contains("saw-chat") && !run.output.contains("saw-private"))
        #expect(book.unread == 1 && book.runs.count == 2)
        model.stageTeamReview(run)
        #expect(try model.miniChips.recipients().map(\.name) == ["Scout", "Sage"])
        #expect(model.miniChips.assignments.isEmpty && model.miniChips.draft.contains("regular-task"))
        #expect(model.sessions.isEmpty)
        book.markRead(run.id)
        #expect(book.unread == 0)
        library.delete(id)
        #expect(book.unavailable(task, model: model)?.contains("missing") == true)
        book.tick(using: model, at: first + day * 4 + 3600)
        #expect(book.runs.count == 2 && !model.isGenerating)
    }

    @Test func failedAttemptKeepsPriorEvidenceAndPreferenceIsScoped() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, book = m.schedule
        let id = try #require(m.artifacts.create(title: "Log", body: "Initial"))
        var task = job(id, model: "first")
        task.scope?.rule = .changes
        task.scope?.preference = .init(text: "private-plan", expires: first + day * 10)
        #expect(book.save(task, at: first - day))
        book.tick(using: m, at: first)
        m.artifacts.edit(id, body: "break-stream")
        m.artifacts.flush()
        book.tick(using: m, at: first + day)
        try await f.finish()
        #expect(book.runs.first?.state == .failed)
        #expect(book.tasks.first?.baseline?.text == "Initial")
        #expect(book.runs.first?.preference == "private-plan")
        m.artifacts.edit(id, body: "Fixed")
        m.artifacts.flush()
        book.tick(using: m, at: first + day * 2)
        try await f.finish()
        #expect(book.runs.first?.change?.old?.text == "Initial")
        #expect(book.runs.first?.output.contains("saw-private") == true)
        #expect(book.tasks.first?.baseline?.text == "Fixed")
        var paused = try #require(book.tasks.first)
        paused.scope?.preference?.paused = true
        #expect(paused.scope?.includedPreference(at: first) == nil)
        #expect(m.draftPrompt.isEmpty && m.chip.draft.isEmpty)
    }
}
