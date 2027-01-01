import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct WorkspaceActivityTests {
    @Test func exactScheduleAndTeamNavigationNeverRunsAnotherModel() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let m = f.model
        let task = m.schedule.draft(model: m, prompt: "Private fixture prompt", title: "Morning review")
        #expect(m.schedule.save(task))
        #expect(m.schedule.run(task.id, using: m))
        try await f.finish()
        let result = try #require(m.schedule.runs.first)
        m.miniChips.draft = "@Scout private-plan"
        try m.miniChips.send(using: m)
        try await f.finish()
        let teamTask = try #require(m.miniChips.assignments.last)
        m.scratch.document = "private example"
        m.scratch.selection = NSRange(location: 0, length: 7)
        m.scratch.instruction = "Uppercase"
        m.scratch.propose(window: 3, model: m)
        let before = m.usage.snapshot().day.requests
        let snapshot = WorkspaceActivitySnapshot(model: m)
        let target = try #require(snapshot.entries.first { $0.anchor == .result(result.id) })
        #expect(target.isUnread && target.category == .unread)
        #expect(snapshot.rows(query: "Morning review", category: .unread).count == 1)
        #expect(!snapshot.entries.contains { $0.detail.contains("private-plan") || $0.detail.contains("private example") })
        let router = WorkspaceRouter()
        #expect(router.openActivity(target, model: m))
        #expect(router.page == .schedule && router.scheduleLookup == .result(result.id))
        let mini = try #require(snapshot.entries.first { $0.anchor == .team(room: MiniChipArchive.teamID, task: teamTask.id) })
        #expect(router.openActivity(mini, model: m))
        #expect(router.page == .miniChips && m.miniChips.focusedAssignment == teamTask.id)
        let review = try #require(snapshot.entries.first { $0.category == .review && $0.page == .scratch })
        #expect(router.openActivity(review, model: m))
        #expect(router.page == .scratch && m.scratch.document == "private example")
        m.scratch.stop()
        #expect(!router.openActivity(review, model: m))
        m.schedule.removeRun(result.id)
        #expect(!router.openActivity(target, model: m))
        #expect(m.usage.snapshot().day.requests == before)
    }

    @Test func commandAndSidebarExposeActivityAsOptionalLocalPage() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let router = WorkspaceRouter()
        #expect(WorkspaceCommand.typed(in: "/activity") == .activity)
        router.perform(.activity, model: f.model)
        #expect(router.page == .activity)
        var pins = SidebarPins()
        #expect(pins.more.contains(.activity))
        pins.pin(.activity)
        let restored = SidebarPins(rawValue: pins.rawValue)
        #expect(restored.pinned.contains(.activity) && !restored.more.contains(.activity))
        #expect(!f.model.isGenerating)
    }
    @Test func digestSelectsOnlyReviewedMetadataAndNeverSendsOrOverwritesDraft() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let model = f.model
        model.chip.draft = "Existing private draft"
        let a = WorkspaceActivityEntry(id: "a", category: .review, title: "Selected review", detail: "Pending",
                                       date: nil, page: .code, anchor: .codeEvent(UUID()))
        let b = WorkspaceActivityEntry(id: "b", category: .recent, title: "Unselected private title", detail: "History",
                                       date: nil, page: .schedule, anchor: .result(UUID()))
        let request = WorkspaceActivityDigestRequest(rows: [a,b], at: Date(), model: model)
        let text = try #require(request.text(selected: ["a"]))
        #expect(text.contains("Selected review") && !text.contains("Unselected private title"))
        #expect(request.text(selected: ["invalid"]) == nil && request.text(selected: []) == nil)
        let before = model.usage.snapshot().day.requests
        model.chip.draft += " changed"
        #expect(!request.stage(selected: ["a"], in: model))
        model.chip.draft = "Existing private draft"
        #expect(request.stage(selected: ["a"], in: model))
        #expect(model.chip.draft.hasPrefix("Existing private draft"))
        #expect(model.chip.draft.contains("> - [Review] Selected review"))
        #expect(!model.chip.draft.contains("Unselected private title"))
        #expect(model.usage.snapshot().day.requests == before && !model.isGenerating)
        #expect(!request.stage(selected: ["a"], in: model)) // One exact draft snapshot.
    }

}
