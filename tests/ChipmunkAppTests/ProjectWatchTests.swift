import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectWatchTests {
    let day: TimeInterval = 86_400
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func setup(_ f: WorkspaceModelFixture) throws -> (URL, URL, ScheduledPrompt) {
        let folder = f.directory.appendingPathComponent("Example")
        let file = folder.appendingPathComponent("Status.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "Open".write(to: file, atomically: true, encoding: .utf8)
        f.model.projects.create("Release", folder: .local(path: folder.path))
        let project = try #require(f.model.projects.folders.first)
        let (source, preview) = try ProjectWatch.choose(file, project: project)
        #expect(preview.text == "Open" && source.relative == "Status.md")
        var task = ScheduledPrompt(title: "changes", prompt: "Check blockers", modelID: "second",
                                   endpoint: "http://localhost:1234/v1", start: start, zoneID: "UTC", cadence: .daily)
        task.scope = ScheduleScope(file: source, rule: .blockers)
        try #require(f.model.schedule.save(task, at: start - day))
        return (folder, file, task)
    }

    @Test func copiedTaskNeedsAFreshFileGrant() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let (_, _, task) = try setup(f)
        let copy = task.duplicate(at: start)
        #expect(copy.scope?.file?.authorized == false && copy.sourceIssue(in: f.model) != nil)
        #expect(task.scope?.file?.authorized == true && task.sourceIssue(in: f.model) == nil)
        #expect(copy.baseline == nil)
    }

    @Test func detectOneChangedFilePreserveEvidenceAndStageReview() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let m = f.model, book = m.schedule
        let (folder, file, task) = try setup(f)
        try "Blocked private-plan".write(to: folder.appendingPathComponent("Other.md"), atomically: true, encoding: .utf8)
        book.tick(using: m, at: start)
        try await f.finish()
        #expect(book.tasks.first?.baseline?.text == "Open" && book.unread == 0)
        book.tick(using: m, at: start + day)
        try await f.finish()
        #expect(book.runs.count == 1 && book.unread == 0)
        try "Open\nBlocked regular-task".write(to: file, atomically: true, encoding: .utf8)
        book.tick(using: m, at: start + day * 2)
        book.tick(using: m, at: start + day * 2)
        try await f.finish()
        let run = try #require(book.runs.first)
        #expect(book.unread == 1 && book.runs.count == 2 && run.state == .complete)
        #expect(run.change?.blockers == ["Blocked regular-task"])
        #expect(run.output.contains("saw-chat") && !run.output.contains("saw-private"))
        m.stageTeamReview(run)
        #expect(try m.miniChips.recipients().count == 2)
        #expect(m.miniChips.assignments.isEmpty)
        try m.miniChips.send(using: m)
        try await f.finish()
        let feedback = try #require(m.miniChips.assignments.first?.turns.last)
        #expect(feedback.state == .complete && feedback.text.contains("received-handoff"))
        #expect(m.projectActions.stage(feedback))
        #expect(!m.projectActions.stage(feedback))
        let watch = try #require(task.scope?.file)
        try m.coding.open(watch, projects: m.projects)
        for _ in 0..<250 where m.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(m.coding.file?.id == watch.relative && m.coding.file?.text == run.change?.new.text)
        #expect(!m.projectActions.waiting && !m.projectActions.busy && m.draftPrompt.isEmpty)
        let selected = try #require(m.coding.file)
        m.projectActions.prepareBrief(for: selected, root: try #require(m.coding.root), session: m.current?.id)
        #expect(m.projectActions.showingEditor && m.projectActions.instruction.contains(feedback.text))
        #expect(m.projectActions.pending == nil && !m.isGenerating)
        #expect(try String(contentsOf: file, encoding: .utf8) == selected.text)
        m.projectActions.discard()
        let backup = try await m.librarySnapshot()
        #expect(backup.schedule.tasks.first?.scope?.file?.authorized == false)
        #expect(backup.schedule.tasks.first?.baseline == book.tasks.first?.baseline)
        let copy = try #require(backup.schedule.tasks.first)
        #expect(book.unavailable(copy, model: m) != nil)
    }

    @Test func rejectsOutsideLinksLargeContentAndReplacedRoot() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let (folder, file, task) = try setup(f)
        let m = f.model, book = m.schedule, fm = FileManager.default
        let project = try #require(m.projects.folders.first)
        let outside = f.directory.appendingPathComponent("Private.txt")
        try "Blocked private-plan".write(to: outside, atomically: true, encoding: .utf8)
        #expect(throws: ProjectProblem.self) { try ProjectWatch.choose(outside, project: project) }
        let link = folder.appendingPathComponent("linked.md")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(throws: ProjectProblem.self) { try ProjectWatch.choose(link, project: project) }
        try String(repeating: "a", count: 24 * 1024 + 1).write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: ProjectProblem.self) { try ProjectWatch.choose(file, project: project) }
        let prior = f.directory.appendingPathComponent("old")
        try fm.moveItem(at: folder, to: prior)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try "Blocked private-plan".write(to: file, atomically: true, encoding: .utf8)
        book.tick(using: m, at: start)
        try await f.finish()
        #expect(book.tasks.first?.paused == true && book.runs.first?.state == .failed)
        #expect(book.runs.first?.change == nil && book.runs.first?.output.isEmpty == true)
        #expect(book.tasks.first?.baseline == nil)
        let watch = try #require(task.scope?.file)
        #expect(throws: ProjectProblem.self) { try watch.openRoot(folder.path) }
        var invalid = task
        invalid.scope?.artifactID = UUID()
        #expect(!invalid.valid)
    }
}
