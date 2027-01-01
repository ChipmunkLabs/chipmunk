import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ScheduleQueueControlTests {
    @Test func globalHoldPreservesTaskStateAndManualExecution() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let book = f.model.schedule
        let now = Date()
        var due = book.draft(model: f.model, prompt: "First task", title: "First", at: now)
        due.cadence = .daily
        var paused = book.draft(model: f.model, prompt: "Intentionally paused", title: "Paused", at: now)
        paused.paused = true
        #expect(book.save(due, at: now) && book.save(paused, at: now))
        let fire = try #require(book.tasks.first?.nextFire)
        let initialTasks = book.tasks
        let hold = ScheduleHold(since: now, until: nil)
        #expect(book.setHold(hold, replacing: nil))
        #expect(book.tasks == initialTasks && book.archive.hold == hold)
        book.tick(using: f.model, at: fire)
        #expect(book.runs.isEmpty && book.queue(using: f.model).isEmpty)
        #expect(!book.run(due.id, using: f.model, at: fire, automatic: true))
        // Explicit manual run during the hold claims the due occurrence.
        #expect(book.run(due.id, using: f.model, at: fire))
        try await f.finish()
        #expect(book.runs.count == 1 && book.archive.hold == hold)
        let afterManual = book.tasks
        #expect(!book.setHold(nil, replacing: nil))
        #expect(book.setHold(nil, replacing: hold))
        #expect(book.tasks == afterManual && book.tasks.first { $0.id == paused.id }?.paused == true)
        book.tick(using: f.model, at: fire)
        #expect(book.runs.count == 1)
    }

    @Test func expiredHoldReleasesDurablyAndCatchesUpOnlyOnce() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let book = f.model.schedule
        let now = Date()
        var job = book.draft(model: f.model, prompt: "Daily", title: "Daily", at: now)
        job.cadence = .daily
        #expect(book.save(job, at: now))
        let fire = try #require(book.tasks.first?.nextFire)
        let hold = ScheduleHold(since: now, until: fire.addingTimeInterval(1800))
        #expect(book.setHold(hold, replacing: nil))
        let disk = WorkspaceArchive(directory: f.directory.appendingPathComponent("workspace"), filename: "schedule.json")
        #expect(try disk.load(ScheduleArchive.self)?.hold == hold)
        book.tick(using: f.model, at: fire)
        #expect(book.runs.isEmpty)
        let release = try #require(hold.until)
        book.tick(using: f.model, at: release)
        #expect(book.archive.hold == nil)
        #expect(try disk.load(ScheduleArchive.self)?.hold == nil)
        try await f.finish()
        book.tick(using: f.model, at: release)
        #expect(book.runs.count == 1 && book.runs.first?.scheduledFor == fire)
    }

    @Test func rejectsMalformedHoldAndDecodesOldArchiveWithoutOne() throws {
        let now = Date()
        #expect(!ScheduleHold(since: now, until: now).valid)
        #expect(!ScheduleHold(since: now, until: now.addingTimeInterval(90_000)).valid)
        let existing = Data(#"{"version":1,"tasks":[],"runs":[]}"#.utf8)
        let decoded = try JSONDecoder().decode(ScheduleArchive.self, from: existing)
        #expect(decoded.valid && decoded.hold == nil)
        var invalid = decoded
        invalid.hold = ScheduleHold(since: now, until: now)
        #expect(!invalid.valid)
    }
}
