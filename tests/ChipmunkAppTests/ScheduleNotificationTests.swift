import Foundation
import Testing
import UserNotifications
@testable import ChipmunkApp

@MainActor
private final class NoticeFixture: ScheduleNoticeCenter {
    var state = UNAuthorizationStatus.notDetermined
    var requests = 0
    var queries = 0
    var added: [ScheduleNotice] = []
    var canceledPrefixes: [String] = []
    var canceledIDs: [String] = []
    var grant = true
    var fail = false
    func authorization() async -> UNAuthorizationStatus { queries += 1; return state }
    func requestAuthorization() async throws -> Bool {
        requests += 1; state = grant ? .authorized : .denied; return grant
    }
    func add(_ notice: ScheduleNotice) async throws {
        if fail { throw CocoaError(.fileWriteUnknown) }
        added.append(notice)
    }
    func clear(prefix: String) async { canceledPrefixes.append(prefix) }
    func clear(id: String) { canceledIDs.append(id) }
}

@MainActor
struct ScheduleNotificationTests {
    private func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func result(_ state: ScheduleRun.State, unread: Bool = true) -> ScheduleRun {
        let task = ScheduledPrompt(title: "Private task name", prompt: "SECRET prompt", modelID: "SECRET model",
                                    endpoint: "http://localhost:1234/v1", start: Date())
        var run = ScheduleRun(task, scheduledFor: Date(), now: Date())
        run.state = state; run.finished = Date(); run.unread = unread
        run.output = "SECRET output"; run.problem = "SECRET path"
        return run
    }

    @Test func unbundledRunnerNeverActivatesSystemNotificationBackend() {
        #expect(!SystemScheduleNoticeCenter.supported)
    }

    @Test func explicitAuthorizationAndPrivatePayloadNeverReplaysOldResults() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let center = NoticeFixture()
        var settings: ScheduleNotifications? = ScheduleNotifications(directory: dir, center: center)
        let before = try #require(settings)
        #expect(before.mode == .off && center.requests == 0 && center.queries == 0)
        let complete = result(.complete)
        await before.consider(complete, automatic: true, persisted: true)
        #expect(center.added.isEmpty && center.requests == 0)
        #expect(await before.configure(.all))
        #expect(center.requests == 1 && before.mode == .all)
        await before.consider(complete, automatic: false, persisted: true)
        await before.consider(complete, automatic: true, persisted: false)
        await before.consider(result(.complete, unread: false), automatic: true, persisted: true)
        #expect(center.added.isEmpty)
        await before.consider(complete, automatic: true, persisted: true)
        await before.consider(complete, automatic: true, persisted: true)
        #expect(center.added.count == 1)
        let notice = try #require(center.added.first)
        #expect(notice.identifier.hasSuffix(complete.id.uuidString))
        #expect(!String(describing: notice).contains("SECRET"))
        #expect(!String(describing: notice).contains("Private task name"))
        await before.consider(result(.stopped), automatic: true, persisted: true)
        await before.consider(result(.interrupted), automatic: true, persisted: true)
        #expect(center.added.count == 1)
        // Current OS state can block future results without prompting again.
        center.state = .denied
        await before.consider(result(.failed), automatic: true, persisted: true)
        #expect(center.added.count == 1 && center.requests == 1)
        #expect(await before.configure(.off))
        #expect(center.canceledPrefixes.count == 1)
        #expect(!center.canceledPrefixes[0].isEmpty)
        settings = nil
        _ = settings
    }

    @Test func persistenceRequiresConsentAndRestartsDoNotSendOrPrompt() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let center = NoticeFixture()
        do {
            let settings = ScheduleNotifications(directory: dir, center: center)
            center.grant = false
            #expect(!(await settings.configure(.attention)))
            #expect(settings.mode == .off && center.requests == 1)
            center.state = .authorized
            #expect(await settings.configure(.attention))
            await settings.consider(result(.complete), automatic: true, persisted: true)
            #expect(center.added.isEmpty)
            await settings.consider(result(.failed), automatic: true, persisted: true)
            #expect(center.added.count == 1)
            // Explicitly end the simulated previous library owner's lease;
            // lexical do-scope is not a deterministic ARC shutdown.
            #expect(settings.closeStorage())
            #expect(!settings.enabledForLibrary)
            #expect(!(await settings.configure(.off)))
            #expect(throws: CocoaError.self) { try settings.reset() }
        }
        let restarted = ScheduleNotifications(directory: dir, center: center)
        #expect(restarted.mode == .attention)
        #expect(center.requests == 1 && center.added.count == 1)
        try restarted.reset()
        #expect(restarted.mode == .off)
    }

    @Test func actualAutomaticRunNotifiesOnlyAfterResultIsPersisted() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let dir = f.directory.appendingPathComponent("notice-tests")
        let center = NoticeFixture()
        let book = ScheduleBook(directory: dir, notificationCenter: center)
        #expect(await book.notifications.configure(.all))
        let now = Date()
        let task = book.draft(model: f.model, prompt: "private schedule prompt", title: "private schedule title", at: now)
        #expect(book.save(task, at: now))
        let due = try #require(book.tasks.first?.nextFire)
        book.tick(using: f.model, at: due)
        try await f.finish()
        let stored = WorkspaceArchive(directory: dir, filename: "schedule.json")
        let saved = try #require(try stored.load(ScheduleArchive.self)?.runs.first)
        #expect(saved.state == .complete && saved.finished != nil)
        #expect(center.added.count == 1 && center.added.first?.identifier.hasSuffix(saved.id.uuidString) == true)
        #expect(book.run(task.id, using: f.model, at: due.addingTimeInterval(60)))
        try await f.finish()
        #expect(center.added.count == 1)
        #expect(book.runs.count == 2 && book.runs.allSatisfy { $0.state == .complete })
    }
}
