import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct StorageTests {
    @Test func metadataScanCategorizesAndNeverFollowsLinkedFilesOrFolders() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let library = base.appendingPathComponent("Library")
        let external = base.appendingPathComponent("Outside")
        for folder in ["sessions", "Workspace", "MiniChips", "Libraries/copy"] {
            try fm.createDirectory(at: library.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        func write(_ name: String, _ size: Int) throws {
            try Data(repeating: 0xff, count: size).write(to: library.appendingPathComponent(name))
        }
        try write("sessions/bad.json", 31) // damaged JSON still has a size; never decode it.
        try write("Workspace/chats.json", 23)
        try write("Workspace/schedule.json", 43)
        try write("Workspace/artifacts.json", 51)
        try write("MiniChips/team.json", 29)
        try write("Libraries/copy/extra", 17)
        let outside = external.appendingPathComponent("secret")
        try Data(repeating: 0xff, count: 4096).write(to: outside)
        try fm.createSymbolicLink(at: library.appendingPathComponent("Workspace/linked"), withDestinationURL: external)
        try fm.createSymbolicLink(at: library.appendingPathComponent("linked-file"), withDestinationURL: outside)
        try fm.linkItem(at: outside, to: library.appendingPathComponent("hard-link"))
        let scan = StorageSummary.scan(library)
        #expect(scan.total == 194)
        #expect(scan.bytes[.chats] == 54)
        #expect(scan.bytes[.schedules] == 43)
        #expect(scan.bytes[.artifacts] == 51)
        #expect(scan.bytes[.agents] == 29)
        #expect(scan.bytes[.restored] == 17)
        #expect(scan.skipped == 3 && !scan.partial)
        let link = base.appendingPathComponent("LinkedRoot")
        try fm.createSymbolicLink(at: link, withDestinationURL: external)
        #expect(StorageSummary.scan(link).partial)
        #expect(StorageSummary.scan(link).total == 0)
        #expect(try Data(contentsOf: outside).count == 4096)
    }

    @Test func previewRetainsNewestUnreadAndUnfinishedAndRejectsStaleApplication() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let now = Date()
        let task = ScheduledPrompt(title: "Fixture", prompt: "Keep task", modelID: "second",
                                   endpoint: "http://localhost:1234/v1", start: now)
        func run(_ days: Double, state: ScheduleRun.State = .complete, unread: Bool = false) -> ScheduleRun {
            let date = now.addingTimeInterval(-days * 86_400)
            var result = ScheduleRun(task, scheduledFor: nil, now: date)
            result.state = state
            result.finished = date
            result.unread = unread
            result.output = String(repeating: "x", count: 128)
            return result
        }
        let latest = run(100), eligible = run(110), unread = run(120, unread: true), failed = run(130, state: .failed)
        let archive = ScheduleArchive(tasks: [task], runs: [latest, eligible, unread, failed])
        let disk = WorkspaceArchive(directory: dir, filename: "schedule.json")
        try disk.save(archive)
        let book = ScheduleBook(directory: dir)
        let preview = try StorageCleanupPlan(archive: book.archive, days: 90, now: now)
        #expect(preview.count == 1 && preview.expectedBytes > 128)
        #expect(preview.after.runs.map(\.id) == [latest.id, unread.id, failed.id])
        #expect(try disk.load(ScheduleArchive.self) == archive)
        book.markRead(unread.id)
        #expect(!book.applyStorageCleanup(preview))
        let refreshed = try StorageCleanupPlan(archive: book.archive, days: 90, now: now)
        #expect(refreshed.count == 2)
        let path = dir.appendingPathComponent("schedule.json")
        let before = try Data(contentsOf: path).count
        #expect(book.applyStorageCleanup(refreshed))
        let after = try Data(contentsOf: path).count
        #expect(Int64(before - after) == refreshed.expectedBytes)
        #expect(try disk.load(ScheduleArchive.self) == refreshed.after)
        #expect(book.tasks == [task])
    }
}
