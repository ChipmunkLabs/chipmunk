import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ScheduleTests {
    private let zone = "America/New_York"
    private let address = "http://localhost:1234/v1"

    private func time(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: zone),
                       year: 2026, month: month, day: day, hour: hour, minute: minute).date!
    }
    private func task(_ cadence: ScheduledPrompt.Cadence, _ start: Date) -> ScheduledPrompt {
        ScheduledPrompt(title: "Check", prompt: "Give me a puzzle", modelID: "second",
                        endpoint: address, start: start, zoneID: zone, cadence: cadence)
    }

    @Test func calendarHandlesWeekendsWeeklyAndOneTimeJobs() {
        let friday = time(3, 6, 9)
        #expect(task(.weekdays, friday).next(after: friday) == time(3, 9, 9))
        #expect(task(.weekly, friday).next(after: friday) == time(3, 13, 9))
        #expect(task(.once, friday).next(after: friday) == nil)
        #expect(task(.once, friday).next(after: time(3, 5, 9)) == friday)
        #expect(task(.weekdays, time(3, 7, 9)).next(after: friday) == time(3, 9, 9))
        #expect(task(.daily, friday).next(after: time(3, 1, 0)) == friday)
    }

    @Test func daylightSavingSkipsGapsAndNeverReplaysTheRepeatedHour() {
        let spring = task(.daily, time(3, 7, 2, 30))
        #expect(spring.next(after: spring.start) == time(3, 8, 3))
        #expect(spring.next(after: time(3, 8, 3)) == time(3, 9, 2, 30))
        let fall = task(.daily, time(10, 31, 1, 30))
        let first = fall.start.addingTimeInterval(86_400)
        #expect(fall.next(after: fall.start) == first)
        #expect(fall.next(after: first) == time(11, 2, 1, 30))
        var second = task(.daily, first.addingTimeInterval(3600))
        second.prepare(at: first)
        #expect(second.nextFire == first.addingTimeInterval(3600))
        #expect(second.next(after: second.start) == time(11, 2, 1, 30))
    }

    @Test func changeZonePreservesCalendarSelectionAndHandlesSkippedHour() {
        var prompt = task(.weekly, time(3, 6, 9, 15))
        prompt.prepare(at: time(3, 1, 0))
        prompt.selectZone("Asia/Seoul")
        #expect(prompt.nextFire == nil && prompt.zoneID == "Asia/Seoul")
        let parts = prompt.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: prompt.start)
        #expect(parts == DateComponents(year: 2026, month: 3, day: 6, hour: 9, minute: 15))
        prompt.selectZone("no-such-region")
        #expect(prompt.zoneID == "Asia/Seoul")
        prompt.selectZone(zone)
        #expect(prompt.start == time(3, 6, 9, 15))

        prompt.selectZone("UTC")
        prompt.start = prompt.calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 2, minute: 30))!
        prompt.selectZone(zone)
        #expect(prompt.start == time(3, 8, 3))
    }

    @Test func duplicateKeepsConfigurationAndDropsRunState() throws {
        var prompt = task(.daily, time(3, 6, 9))
        prompt.title = String(repeating: "A", count: 100)
        prompt.paused = true
        prompt.scope = ScheduleScope(artifactID: UUID(), rule: .blockers, quiet: .init(),
                                     preference: .init(text: "Use bullets", expires: time(4, 3, 9)))
        prompt.lastSummary = "Previous check"
        prompt.lastCheck = prompt.start
        prompt.prepare(at: time(3, 1, 9))
        let copy = prompt.duplicate(at: time(3, 9, 12))
        #expect(copy.id != prompt.id && copy.valid && copy.title.hasSuffix(" copy"))
        #expect(copy.start == time(3, 10, 9) && copy.zoneID == zone && copy.paused)
        #expect(copy.scope == prompt.scope && copy.cadence == prompt.cadence)
        #expect(copy.endpoint == prompt.endpoint && copy.modelID == prompt.modelID)
        #expect(copy.nextFire == nil && copy.lastSummary == nil && copy.lastCheck == nil)
    }

    @Test func catchesUpOnlyOnceAndKeepsRunsSeparateFromChatAndChip() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let model = fixture.model, book = model.schedule
        let start = time(3, 3, 8), late = time(3, 12, 13)
        let job = task(.daily, start)
        #expect(book.save(job, at: time(3, 1, 0)))
        model.draftPrompt = "regular-task"
        model.chip.draft = "private-plan"
        model.sendToChip()
        try await fixture.finish()
        book.tick(using: model, at: late)
        #expect(book.active?.taskID == job.id && book.active?.scheduledFor == start)
        #expect(!model.canUseEndpoint && !model.canSendToChip)
        let disk = WorkspaceArchive(directory: fixture.directory.appendingPathComponent("workspace"), filename: "schedule.json")
        let claimed = try #require(try disk.load(ScheduleArchive.self))
        #expect(claimed.tasks.first?.nextFire == time(3, 13, 8))
        #expect(claimed.runs.first?.state == .running)
        try await fixture.finish()
        book.tick(using: model, at: late)
        #expect(book.runs.count == 1 && book.runs.first?.output == "second")
        #expect(model.selectedModel == "first" && model.current == nil && model.draftPrompt == "regular-task")
        #expect(book.unread == 1 && book.runs.first?.state == .complete)
        book.markRead()
        let saved = try #require(try disk.load(ScheduleArchive.self))
        #expect(saved.runs.first?.unread == false && saved == book.archive)
        try await model.fullReset()
        #expect(book.tasks.isEmpty && book.runs.isEmpty)
        #expect(try disk.load(ScheduleArchive.self) == nil)
    }

    @Test func oneTimePauseManualRunAndEditDoNotDuplicateOrResurrect() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model, book = model.schedule
        let before = time(3, 5, 7), due = time(3, 5, 8)
        let job = task(.once, due)
        #expect(book.save(job, at: before))
        let original = try #require(book.tasks.first)
        book.togglePause(job.id, at: before)
        book.tick(using: model, at: due)
        #expect(book.runs.isEmpty)
        #expect(book.run(job.id, using: model, at: before))
        try await fixture.finish()
        #expect(book.tasks.first?.nextFire == due && book.tasks.first?.paused == true)
        book.togglePause(job.id, at: due)
        book.tick(using: model, at: due)
        #expect(!book.run(job.id, using: model, at: due))
        book.delete(job.id)
        #expect(!book.tasks.isEmpty)
        try await fixture.finish()
        #expect(book.tasks.first?.nextFire == nil)
        book.tick(using: model, at: due.addingTimeInterval(30))
        #expect(book.runs.count == 2 && book.runs.first?.scheduledFor == due)
        book.delete(job.id)
        #expect(book.tasks.isEmpty && book.runs.isEmpty)
        #expect(!book.save(original, replacing: original, at: before))
    }

    @Test func blockedServerMissingModelAndBusyClientWaitWithoutConsumingRuns() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model, book = model.schedule
        let before = time(2, 4, 7), due = time(2, 4, 8)
        var other = task(.once, due)
        other.endpoint = "http://127.0.0.1:1234/v1"
        var missing = task(.once, due)
        missing.modelID = "other"
        let job = task(.once, due)
        for item in [other, missing, job] { #expect(book.save(item, at: before)) }
        model.chip.draft = "First"
        model.sendToChip()
        book.tick(using: model, at: due)
        #expect(book.runs.isEmpty && book.tasks.allSatisfy { $0.nextFire == due })
        try await fixture.finish()
        book.tick(using: model, at: due)
        try await fixture.finish()
        #expect(book.runs.map(\.taskID) == [job.id])
        #expect(!book.run(missing.id, using: model, at: due))
        #expect(!book.run(other.id, using: model, at: due))
        #expect(book.tasks.prefix(2).allSatisfy { $0.nextFire == due })
        let old = try #require(book.tasks.first)
        var edit = old
        edit.endpoint = address
        edit.start = time(2, 4, 10)
        #expect(book.save(edit, replacing: old, at: due))
        #expect(book.tasks.first?.nextFire == edit.start)
    }

    @Test func failedAndStoppedRunsCanBeRetried() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model, book = model.schedule
        var job = task(.daily, time(5, 1, 9))
        job.modelID = "first"
        job.prompt = "break-stream"
        #expect(book.save(job, at: time(5, 1, 8)))
        book.tick(using: model, at: job.start)
        try await fixture.finish()
        #expect(book.runs.first?.state == .failed && book.runs.first?.problem != nil)
        #expect(book.run(job.id, using: model, at: job.start))
        model.stopWorkspaceTask(for: .schedule)
        try await fixture.finish()
        #expect(book.runs.first?.state == .stopped && book.unread == 2)
        #expect(book.tasks.first?.nextFire == time(5, 2, 9))
        let id = try #require(book.runs.first?.id)
        book.removeRun(id)
        #expect(book.unread == 1 && book.tasks.count == 1)
    }

    @Test func repairedRoutesKeepOverdueOccurrencesAndQueueInClaimOrder() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let model = fixture.model, book = model.schedule
        let before = time(3, 5, 9), due = time(3, 7, 2, 30), wake = time(3, 8, 9)
        // Deliberately put the older saved task after the newer one in UUID
        // sort order. Equal-time scheduling must use stable insertion order.
        let once = ScheduledPrompt(id: UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!, title: "Check", prompt: "Give me a puzzle", modelID: "missing", endpoint: address, start: due, zoneID: zone, cadence: .once)
        let daily = ScheduledPrompt(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, title: "Check", prompt: "Give me a puzzle", modelID: "missing", endpoint: address, start: due, zoneID: zone, cadence: .daily)
        let later = task(.daily, time(3, 7, 12))
        for job in [later, once, daily] { #expect(book.save(job, at: before)) }
        model.chip.draft = "Use the model first"
        model.sendToChip()
        book.tick(using: model, at: wake)
        #expect(book.queue(using: model).map(\.id) == [later.id])
        for original in book.tasks where original.modelID == "missing" {
            var repair = original
            repair.modelID = "second"
            #expect(book.save(repair, replacing: original, at: wake))
        }
        #expect(book.queue(using: model).map(\.id) == [once.id, daily.id, later.id])
        #expect(book.runs.isEmpty)
        try await fixture.finish()
        for job in [once, daily, later] {
            book.tick(using: model, at: wake)
            #expect(book.active?.taskID == job.id && book.active?.scheduledFor == job.start)
            try await fixture.finish()
        }
        #expect(book.tasks[1].nextFire == nil)
        #expect(book.tasks[2].nextFire == time(3, 9, 2, 30))
        // A backward clock and a pause/resume never rearm the claimed run.
        book.togglePause(daily.id, at: before)
        book.togglePause(daily.id, at: before)
        book.tick(using: model, at: wake)
        #expect(book.runs.count == 3 && book.queue(using: model).isEmpty)
    }

    @Test func failedClaimAndResultWritesKeepTheOccurrenceAndAllowRetry() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let model = fixture.model, book = model.schedule
        let directory = fixture.directory.appendingPathComponent("workspace")
        let file = directory.appendingPathComponent("schedule.json")
        let saved = directory.appendingPathComponent("saved.json")
        let disk = WorkspaceArchive(directory: directory, filename: "schedule.json")
        let fm = FileManager.default
        func blockWrite() throws {
            try fm.moveItem(at: file, to: saved)
            try fm.createDirectory(at: file, withIntermediateDirectories: false)
        }
        func unblock() throws {
            try fm.removeItem(at: file)
            try fm.moveItem(at: saved, to: file)
        }
        let job = task(.once, time(4, 12, 9))
        #expect(book.save(job, at: time(4, 12, 8)))
        try blockWrite()
        book.tick(using: model, at: job.start)
        #expect(!model.isGenerating && book.runs.isEmpty && book.issue != nil)
        #expect(book.tasks.first?.nextFire == job.start)
        try unblock()
        book.tick(using: model, at: job.start)
        let claimed = try #require(book.active)
        try blockWrite()
        try await fixture.finish()
        #expect(book.needsFlush && book.issue != nil && book.active == nil)
        #expect(book.runs.first?.output == "second")
        #expect(!book.run(job.id, using: model, at: job.start))
        await #expect(throws: LibraryBackup.Issue.busy) { _ = try await model.librarySnapshot() }
        try unblock()
        #expect(try disk.load(ScheduleArchive.self)?.runs.first?.state == .running)
        book.retryStorage()
        #expect(!book.needsFlush && book.issue == nil)
        #expect(try disk.load(ScheduleArchive.self) == book.archive)
        book.tick(using: model, at: job.start)
        #expect(book.runs.map(\.id) == [claimed.id] && book.runs.first?.state == .complete)
    }

    @Test func restartDoesNotReplayAnInterruptedRunAndAnotherWriterIsExcluded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = WorkspaceArchive(directory: dir, filename: "schedule.json")
        let job = task(.once, time(4, 13, 11))
        let running = ScheduleRun(job, scheduledFor: job.start, now: job.start)
        try disk.save(ScheduleArchive(tasks: [job], runs: [running]))
        // Model a real owner shutdown, including Foundation's autoreleased
        // FileHandle lifetime. Keep the first writer alive until the blocked
        // reset attempt, then drain its nested pool before retrying.
        weak var formerOwner: ScheduleBook?
        let second = autoreleasepool {
            let first = ScheduleBook(directory: dir)
            formerOwner = first
            #expect(first.runs.first?.state == .interrupted && first.unread == 1)
            let blocked = ScheduleBook(directory: dir)
            #expect(blocked.loadFailed)
            #expect(throws: (any Error).self) { try blocked.reset() }
            withExtendedLifetime(first) {}
            return blocked
        }
        #expect(formerOwner == nil)
        second.retryStorage()
        #expect(!second.loadFailed && second.runs.count == 1)
        #expect(second.tasks.first?.nextFire == nil)
        let recovered = try #require(try disk.load(ScheduleArchive.self))
        #expect(recovered.runs.first?.state == .interrupted && recovered.runs.first?.id == running.id)
    }

    @Test func recoveryAdvancesOnlyTheInterruptedOccurrenceAndPreservesTheQueue() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let disk = WorkspaceArchive(directory: f.directory.appendingPathComponent("recovery"), filename: "schedule.json")
        let before = time(3, 5, 9), wake = time(3, 8, 9)
        var missed = task(.daily, time(3, 7, 2, 30))
        var waiting = task(.once, time(3, 8, 8))
        missed.prepare(at: before)
        waiting.prepare(at: before)
        let claim = ScheduleRun(missed, scheduledFor: missed.start, now: wake)
        try disk.save(ScheduleArchive(tasks: [missed, waiting], runs: [claim]))
        let book = ScheduleBook(directory: disk.directory)
        #expect(book.runs.first?.state == .interrupted && book.unread == 1)
        #expect(book.tasks[0].nextFire == time(3, 9, 2, 30))
        #expect(try disk.load(ScheduleArchive.self) == book.archive)
        book.tick(using: f.model, at: wake)
        #expect(book.active?.taskID == waiting.id)
        try await f.finish()
        book.tick(using: f.model, at: wake)
        #expect(book.runs.map(\.taskID) == [waiting.id, missed.id] && book.active == nil)
    }

    @Test func newerArchivesStayUntouched() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = WorkspaceArchive(directory: dir, filename: "schedule.json")
        let future = ScheduleArchive(version: 99)
        try disk.save(future)
        let book = ScheduleBook(directory: dir)
        #expect(book.loadFailed)
        #expect(!book.save(task(.once, time(5, 3, 9)), at: time(5, 1, 8)))
        #expect(try disk.load(ScheduleArchive.self) == future)
    }
}
