import Foundation
import ChipmunkCore
import Testing
@testable import ChipmunkApp

private actor LocalAgendaFixture: LocalAgendaBackend {
    private(set) var connects: [LocalAgendaKind] = []
    private(set) var queries: [(LocalAgendaDestination, LocalAgendaRange)] = []
    private(set) var attempts: [LocalAgendaCreatePlan] = []
    private(set) var commits: [LocalAgendaCreatePlan] = []
    var denied = false
    var failAfterCommit = false
    var wrongReadback = false
    var heldCommit = false
    var releaseCommit = false
    var heldQuery = false
    var hasSecond = false

    static func writable(_ kind: LocalAgendaKind) -> LocalAgendaDestination {
        .init(id: kind.rawValue + "-chosen", kind: kind, title: "Synthetic destination", sourceID: "fixture-source",
              sourceTitle: "Fixture account", writable: true)
    }
    static func readOnly(_ kind: LocalAgendaKind) -> LocalAgendaDestination {
        .init(id: kind.rawValue + "-other", kind: kind, title: "Other synthetic destination", sourceID: "fixture-other",
              sourceTitle: "Other fixture source", writable: false)
    }
    func deny() { denied = true }
    func failAfter() { failAfterCommit = true }
    func mismatchReadback() { wrongReadback = true }
    func holdCommit() { heldCommit = true; releaseCommit = false }
    func release() { releaseCommit = true }
    func holdQuery() { heldQuery = true }
    func includeSecondItem() { hasSecond = true }

    func connect(_ kind: LocalAgendaKind) async throws -> [LocalAgendaDestination] {
        connects.append(kind)
        guard !denied else { throw LocalAgendaIssue.permission }
        return [Self.writable(kind), Self.readOnly(kind)]
    }
    func query(_ destination: LocalAgendaDestination, range: LocalAgendaRange) async throws -> LocalAgendaResult {
        queries.append((destination, range))
        guard !denied else { throw LocalAgendaIssue.permission }
        if heldQuery { try await Task.sleep(for: .seconds(60)) }
        let start = range.start.addingTimeInterval(60)
        let end = destination.kind == .calendar ? start.addingTimeInterval(600) : nil
        let valid = LocalAgendaItem(title: "Fixture item", start: start, end: end, allDay: false)
        let outside = LocalAgendaItem(title: "Outside range", start: range.end.addingTimeInterval(3600),
                                      end: end.map { _ in range.end.addingTimeInterval(7200) }, allDay: false)
        if hasSecond {
            let second = LocalAgendaItem(title: "Second selected item", start: start.addingTimeInterval(1800),
                                         end: destination.kind == .calendar ? start.addingTimeInterval(2400) : nil, allDay: false)
            return .init(items: [valid, second, outside], truncated: false)
        }
        return .init(items: [valid, outside], truncated: false)
    }
    func create(_ plan: LocalAgendaCreatePlan, beforeCommit: @escaping @Sendable () async -> Bool) async throws -> LocalAgendaCreateReceipt {
        attempts.append(plan)
        guard !denied else { throw LocalAgendaIssue.permission }
        if heldCommit {
            while !releaseCommit { try await Task.sleep(for: .milliseconds(10)) }
        }
        guard await beforeCommit() else { throw LocalAgendaIssue.stale }
        commits.append(plan)
        if failAfterCommit { throw LocalAgendaIssue.unreadable }
        return .init(identifier: "synthetic-item-identifier", destination: plan.destination,
                     title: wrongReadback ? "Different synthetic title" : plan.title,
                     start: plan.start, end: plan.end, timeZoneID: plan.timeZoneID, extraFieldsAbsent: true)
    }
}

/// Only synthetic model discovery is allowed by this fixture. A model
/// request during agenda handoff or cloud review is a test failure.
private final class AgendaCloudCatalogFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "api.openai.com", url.path == "/v1/models",
              request.httpMethod == "GET", request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-agenda"
        else {
            Issue.record("Agenda draft unexpectedly contacted a provider")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"fixture-model"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct LocalAgendaTests {
    @Test func nothingConnectsBeforeExplicitGrantAndQueriesOnlyExactSelectedDestination() async throws {
        let fixture = LocalAgendaFixture()
        let registry = LocalAgendaRegistry(backend: fixture)
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let range = try LocalAgendaRange(start: start, end: start.addingTimeInterval(86400))
        let calendar = LocalAgendaFixture.writable(.calendar)
        #expect(registry.destinations.isEmpty)
        #expect(await fixture.connects.isEmpty)
        await #expect(throws: LocalAgendaIssue.self) {
            try await registry.query(calendar, range: range, scope: .workspace, allowed: { _ in true })
        }
        #expect(await fixture.queries.isEmpty)
        try await registry.connect(.calendar, allowed: { true })
        #expect(await fixture.connects == [.calendar])
        #expect(await fixture.queries.isEmpty)
        #expect(registry.destinations[.calendar]?.count == 2 && registry.destinations[.reminders] == nil)
        try await registry.query(calendar, range: range, scope: .workspace, allowed: { $0 == .workspace })
        let calls = await fixture.queries
        #expect(calls.count == 1 && calls.first?.0 == calendar && calls.first?.1 == range)
        #expect(registry.result?.items.map(\.title) == ["Fixture item"])
        let item = try #require(registry.result?.items.first)
        let quoted = try registry.quotedSelection([item.id], scope: .workspace)
        #expect(quoted.contains("> Fixture item") && !quoted.contains("Outside range"))
        #expect(await fixture.attempts.isEmpty)
        registry.forget(.calendar)
        #expect(registry.destinations[.calendar] == nil && registry.result == nil)
        #expect(throws: LocalAgendaIssue.self) { _ = try registry.quotedSelection([item.id], scope: .workspace) }
    }

    @Test func reviewedEventAndReminderCreateOnlyExactDestinationOnce() async throws {
        let fixture = LocalAgendaFixture()
        let registry = LocalAgendaRegistry(backend: fixture)
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let project = CustomMCPScope.project(UUID())
        try await registry.connect(.calendar, allowed: { true })
        try await registry.connect(.reminders, allowed: { true })
        let calendar = LocalAgendaFixture.writable(.calendar)
        let list = LocalAgendaFixture.writable(.reminders)
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.reviewCreate(destination: LocalAgendaFixture.readOnly(.calendar), scope: project, title: "Read-only",
                                          start: start, end: start.addingTimeInterval(1800))
        }
        let event = try registry.reviewCreate(destination: calendar, scope: project, title: "Fixture event", start: start,
                                             end: start.addingTimeInterval(1800), timeZoneID: "America/Detroit")
        #expect(await fixture.attempts.isEmpty)
        guard case .notSent = await registry.confirm(UUID(), allowed: { _ in true }) else { Issue.record("Wrong preview must not send"); return }
        guard case .notSent = await registry.confirm(event.id, allowed: { $0 == .workspace }) else { Issue.record("Wrong project must not send"); return }
        #expect(await fixture.commits.isEmpty)
        #expect(await registry.confirm(event.id, allowed: { $0 == project }) == .created)
        #expect(await fixture.commits == [event])
        guard case .notSent = await registry.confirm(event.id, allowed: { _ in true }) else { Issue.record("Replay must not send"); return }
        let reminder = try registry.reviewCreate(destination: list, scope: .workspace, title: "Fixture reminder",
                                                start: start, end: nil, timeZoneID: "America/Detroit")
        #expect(await registry.confirm(reminder.id, allowed: { $0 == .workspace }) == .created)
        #expect(await fixture.commits == [event, reminder])
        #expect(registry.outcomeID == reminder.id)
    }

    @Test func changedScopePreventsCommitAndPostCommitFailureIsUncertainNeverRetried() async throws {
        let fixture = LocalAgendaFixture()
        let registry = LocalAgendaRegistry(backend: fixture)
        let scope = CustomMCPScope.project(UUID())
        try await registry.connect(.reminders, allowed: { true })
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let list = LocalAgendaFixture.writable(.reminders)
        let plan = try registry.reviewCreate(destination: list, scope: scope, title: "Synthetic reminder", start: start, end: nil)
        var allowed = true
        await fixture.holdCommit()
        let pending = Task { await registry.confirm(plan.id, allowed: { _ in allowed }) }
        for _ in 0..<100 { if await !fixture.attempts.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        allowed = false
        await fixture.release()
        guard case .notSent = await pending.value else { Issue.record("Changed scope must not commit"); return }
        #expect(await fixture.commits.isEmpty)
        await fixture.failAfter()
        let uncertain = try registry.reviewCreate(destination: list, scope: scope, title: "Synthetic uncertain", start: start, end: nil)
        #expect(await registry.confirm(uncertain.id, allowed: { _ in true }) == .uncertain)
        #expect(await fixture.commits == [uncertain])
        guard case .notSent = await registry.confirm(uncertain.id, allowed: { _ in true }) else { Issue.record("Uncertain action cannot replay"); return }
        #expect(await fixture.commits.count == 1)
    }

    @Test func resettingClearsLocalAgendaAndRevokesPendingCreate() async throws {
        let fixture = LocalAgendaFixture()
        let registry = LocalAgendaRegistry(backend: fixture)
        let list = LocalAgendaFixture.writable(.reminders)
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let range = try LocalAgendaRange(start: start, end: start.addingTimeInterval(86400))
        try await registry.connect(.reminders, allowed: { true })
        try await registry.connect(.calendar, allowed: { true })
        try await registry.query(list, range: range, scope: .workspace, origin: .chat("fixture"), allowed: { _ in true })
        let item = try #require(registry.result?.items.first)
        _ = try registry.reviewDraft([item.id], origin: .chat("fixture"), scope: .workspace,
                                     destination: list, range: range, draft: "")
        registry.resetSession()
        #expect(registry.destinations.isEmpty && registry.result == nil && registry.draftReview == nil)
        #expect(throws: LocalAgendaIssue.self) { try registry.quotedSelection([item.id], scope: .workspace) }
        try await registry.connect(.reminders, allowed: { true })
        let plan = try registry.reviewCreate(destination: list, scope: .workspace, title: "Synthetic",
                                             start: start, end: nil)
        await fixture.holdCommit()
        let pending = Task { await registry.confirm(plan.id, allowed: { _ in true }) }
        for _ in 0..<100 { if await !fixture.attempts.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        registry.resetSession()
        await fixture.release()
        guard case .notSent = await pending.value else { Issue.record("Reset must prevent a pending write"); return }
        #expect(await fixture.commits.isEmpty)
        #expect(registry.destinations.isEmpty && registry.outcome == nil && registry.outcomeID == nil)
    }

    @Test func permissionDenialAndCancelledQueryDoNotExposeResults() async throws {
        let fixture = LocalAgendaFixture()
        let registry = LocalAgendaRegistry(backend: fixture)
        try await registry.connect(.reminders, allowed: { true })
        let list = LocalAgendaFixture.writable(.reminders)
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let range = try LocalAgendaRange(start: start, end: start.addingTimeInterval(86400))
        await fixture.holdQuery()
        let task = Task { try await registry.query(list, range: range, scope: .workspace, allowed: { _ in true }) }
        for _ in 0..<100 { if await !fixture.queries.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        do { try await task.value; Issue.record("Expected cancelled query") } catch {}
        #expect(registry.result == nil && registry.operation == nil)
        await fixture.deny()
        await #expect(throws: LocalAgendaIssue.self) {
            try await registry.query(list, range: range, scope: .workspace, allowed: { _ in true })
        }
        #expect(registry.destinations[.reminders] == nil && registry.result == nil)
        await #expect(throws: LocalAgendaIssue.self) { try await registry.connect(.calendar, allowed: { true }) }
        #expect(registry.destinations[.calendar] == nil)
    }

    @Test func rejectsUnboundedRangesMalformedTitlesAndInvalidDates() throws {
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        #expect(throws: LocalAgendaIssue.self) { try LocalAgendaRange(start: start, end: start) }
        #expect(throws: LocalAgendaIssue.self) { try LocalAgendaRange(start: start, end: start.addingTimeInterval(32 * 86400)) }
        let calendar = LocalAgendaFixture.writable(.calendar), list = LocalAgendaFixture.writable(.reminders)
        #expect(throws: LocalAgendaIssue.self) {
            try LocalAgendaCreatePlan(destination: calendar, scope: .workspace, title: "Fixture", start: start, end: start)
        }
        #expect(throws: LocalAgendaIssue.self) {
            try LocalAgendaCreatePlan(destination: calendar, scope: .workspace, title: "Fixture", start: start, end: start.addingTimeInterval(8 * 86400))
        }
        #expect(throws: LocalAgendaIssue.self) {
            try LocalAgendaCreatePlan(destination: list, scope: .workspace, title: "  ", start: start, end: nil)
        }
        #expect(throws: LocalAgendaIssue.self) {
            try LocalAgendaCreatePlan(destination: list, scope: .workspace, title: "One\nTwo", start: start, end: nil)
        }
        #expect(throws: LocalAgendaIssue.self) {
            try LocalAgendaCreatePlan(destination: list, scope: .workspace, title: "Fixture", start: start, end: start.addingTimeInterval(500))
        }
    }

    @Test func draftHandoffBindsExactQueryOriginSelectionAndOriginalDraft() async throws {
        let fixture = LocalAgendaFixture()
        await fixture.includeSecondItem()
        let registry = LocalAgendaRegistry(backend: fixture)
        let list = LocalAgendaFixture.writable(.reminders)
        let scope = CustomMCPScope.project(UUID()), origin = CustomMCPResultOrigin.chat("fixture-chat")
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let range = try LocalAgendaRange(start: start, end: start.addingTimeInterval(86400))
        let wrongRange = try LocalAgendaRange(start: start, end: start.addingTimeInterval(3600))
        try await registry.connect(.reminders, allowed: { true })
        try await registry.query(list, range: range, scope: scope, origin: origin, allowed: { $0 == scope })
        let selected = try #require(registry.result?.items.last)
        #expect(selected.title == "Second selected item")
        let first = try registry.reviewDraft([selected.id], origin: origin, scope: scope, destination: list, range: range, draft: "Original")
        let plan = try registry.reviewDraft([selected.id], origin: origin, scope: scope, destination: list, range: range, draft: "Original")
        #expect(plan.addition.contains("> Second selected item"))
        #expect(!plan.addition.contains("Fixture item") && !plan.addition.contains("Fixture account") &&
                !plan.addition.contains("Synthetic destination") && !plan.addition.contains("fixture-source"))
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimDraft(first.id, origin: origin, scope: scope, destination: list, range: range, draft: "Original")
        }
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimDraft(plan.id, origin: .chat("wrong"), scope: scope, destination: list, range: range, draft: "Original")
        }
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimDraft(plan.id, origin: origin, scope: .workspace, destination: list, range: range, draft: "Original")
        }
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimDraft(plan.id, origin: origin, scope: scope, destination: LocalAgendaFixture.readOnly(.reminders),
                                        range: range, draft: "Original")
        }
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimDraft(plan.id, origin: origin, scope: scope, destination: list, range: wrongRange, draft: "Original")
        }
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimDraft(plan.id, origin: origin, scope: scope, destination: list, range: range, draft: "Original edited")
        }
        #expect(try registry.claimDraft(plan.id, origin: origin, scope: scope, destination: list, range: range, draft: "Original") ==
                "Original" + plan.addition)
        #expect(registry.draftReview == nil)
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimDraft(plan.id, origin: origin, scope: scope, destination: list, range: range, draft: "Original")
        }
        #expect(await fixture.queries.count == 1)
        #expect(await fixture.commits.isEmpty)
        // Requerying (even the same calendar/range) changes the snapshot and
        // invalidates any pending review. No-origin queries have copy only.
        let stale = try registry.reviewDraft([selected.id], origin: origin, scope: scope, destination: list, range: range, draft: "")
        try await registry.query(list, range: range, scope: scope, allowed: { _ in true })
        #expect(registry.draftReview == nil)
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimDraft(stale.id, origin: origin, scope: scope, destination: list, range: range, draft: "")
        }
        let manual = try #require(registry.result?.items.first)
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.reviewDraft([manual.id], origin: origin, scope: scope, destination: list, range: range, draft: "")
        }
    }

    @Test func directAgendaDraftChangesNoMessagesAndRequiresFreshOrdinaryCloudReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AgendaCloudFixture-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AgendaCloudCatalogFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let model = ChatViewModel(store: SessionStore(directory: root), cloudSession: session, autoLoad: false)
        await model.newSession()
        model.draftPrompt = "Original draft"
        await model.accounts.connect(.openAI, key: "fixture-agenda")?.value
        let oldCloud = try model.previewCloud(.openAI, modelID: "fixture-model", include: [], budget: 1024)
        let fixture = LocalAgendaFixture()
        await fixture.includeSecondItem()
        let registry = LocalAgendaRegistry(backend: fixture)
        let calendar = LocalAgendaFixture.writable(.calendar)
        let scope = CustomMCPScope.workspace, origin = CustomMCPResultOrigin.chat(model.current?.id)
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let range = try LocalAgendaRange(start: start, end: start.addingTimeInterval(86400))
        try await registry.connect(.calendar, allowed: { true })
        try await registry.query(calendar, range: range, scope: scope, origin: origin, allowed: { _ in true })
        let selected = try #require(registry.result?.items.last)
        let plan = try registry.reviewDraft([selected.id], origin: origin, scope: scope, destination: calendar,
                                            range: range, draft: model.draftPrompt)
        #expect(model.draftPrompt == "Original draft" && model.current?.messages.isEmpty == true)
        #expect(try model.insertLocalAgendaDraft(plan.id, registry: registry, destination: calendar, range: range))
        #expect(model.draftPrompt == "Original draft" + plan.addition)
        #expect(model.current?.messages.isEmpty == true && !model.isGenerating)
        #expect(model.usage.snapshot().day.requests == 0)
        #expect(throws: CloudIssue.expired) { try model.confirmCloud(oldCloud) }
        let fresh = try model.previewCloud(.openAI, modelID: "fixture-model", include: [], budget: 1024)
        #expect(fresh.prompt == model.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(fresh.prompt.contains("> Second selected item") && !fresh.prompt.contains("Fixture item") &&
                !fresh.prompt.contains("Fixture account"))
        #expect(model.current?.messages.isEmpty == true && model.usage.snapshot().day.requests == 0)
        #expect(await fixture.commits.isEmpty)
    }

    @Test func timingHandoffIsOncePausedUnsavedAndSummaryInclusionIsOptIn() async throws {
        let workspace = await WorkspaceModelFixture()
        defer { workspace.cleanup() }
        let model = workspace.model
        let fixture = LocalAgendaFixture()
        let registry = LocalAgendaRegistry(backend: fixture)
        let calendar = LocalAgendaFixture.writable(.calendar)
        let scope = CustomMCPScope.workspace, origin = CustomMCPResultOrigin.chat(model.current?.id)
        let start = Date.now.addingTimeInterval(3600)
        let range = try LocalAgendaRange(start: start, end: start.addingTimeInterval(86400))
        try await registry.connect(.calendar, allowed: { true })
        try await registry.query(calendar, range: range, scope: scope, origin: origin, allowed: { _ in true })
        let item = try #require(registry.result?.items.first), endpoint = try #require(model.endpoint)
        let plan = try registry.reviewScheduleIntent(item.id, origin: origin, scope: scope, destination: calendar, range: range,
            modelID: model.selectedModel, endpoint: endpoint.url.absoluteString, zoneID: "America/Detroit")
        #expect(!plan.includeSummary && plan.prompt.isEmpty && plan.start <= item.start && plan.start > Date.now)
        #expect(model.schedule.tasks.isEmpty)
        #expect(throws: LocalAgendaIssue.self) {
            _ = try registry.claimScheduleIntent(plan.id, origin: origin, scope: scope, destination: calendar, range: range,
                                                 modelID: "not-reviewed", endpoint: endpoint.url.absoluteString)
        }
        let task = try model.agendaScheduleDraft(plan.id, registry: registry, destination: calendar, range: range)
        #expect(task.paused && task.cadence == .once && task.start == plan.start)
        #expect(task.prompt.isEmpty && task.nextFire == nil && task.scope == nil && task.baseline == nil)
        #expect(!task.title.contains(item.title) && model.schedule.tasks.isEmpty)
        #expect(throws: LocalAgendaIssue.self) {
            _ = try model.agendaScheduleDraft(plan.id, registry: registry, destination: calendar, range: range)
        }
        let withText = try registry.reviewScheduleIntent(item.id, origin: origin, scope: scope, destination: calendar,
            range: range, modelID: model.selectedModel, endpoint: endpoint.url.absoluteString, includeSummary: true)
        #expect(withText.prompt.contains("> Fixture item") && !withText.prompt.contains("Fixture account") &&
                !withText.prompt.contains("Synthetic destination"))
        let quotedTask = try model.agendaScheduleDraft(withText.id, registry: registry, destination: calendar, range: range)
        #expect(quotedTask.prompt == withText.prompt && quotedTask.paused && quotedTask.scope == nil && quotedTask.nextFire == nil)
        #expect(model.schedule.tasks.isEmpty && model.usage.snapshot().day.requests == 0)
        #expect(await fixture.queries.count == 1)
        #expect(await fixture.commits.isEmpty)
        let allDay = LocalAgendaItem(title: "Date-only", start: start, end: nil, allDay: true)
        let past = LocalAgendaItem(title: "Past", start: Date.now.addingTimeInterval(-60), end: nil, allDay: false)
        #expect(LocalAgendaScheduleIntent.timing(for: allDay, zoneID: "UTC") == nil)
        #expect(LocalAgendaScheduleIntent.timing(for: past, zoneID: "UTC") == nil)
        #expect(!LocalAgendaScheduleIntent.localRoute(endpoint: "https://example.com/v1", modelID: "fixture"))
    }

}


@MainActor
extension LocalAgendaTests {
    @Test func localAgendaVerifiedReceiptPersistsOnlyMetadataAndMismatchedReadbackIsUncertain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AgendaReceipt-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = LocalAgendaFixture(), journal = LocalAgendaWriteJournal(directory: root)
        let registry = LocalAgendaRegistry(backend: fixture, journal: journal)
        let scope = CustomMCPScope.project(UUID()), start = Date(timeIntervalSinceReferenceDate: 900_000_001.25)
        try await registry.connect(.calendar, allowed: { true })
        try await registry.connect(.reminders, allowed: { true })
        let event = try registry.reviewCreate(destination: LocalAgendaFixture.writable(.calendar), scope: scope,
            title: "Private event sentinel", start: start, end: start.addingTimeInterval(1800), timeZoneID: "America/Detroit")
        #expect(event.start == Date(timeIntervalSinceReferenceDate: 900_000_000))
        #expect(await registry.confirm(event.id, allowed: { $0 == scope }) == .created)
        #expect(journal.records.first?.state == .verified)
        let raw = String(decoding: try Data(contentsOf: root.appendingPathComponent("local-agenda-write-audit.json")), as: UTF8.self)
        for sentinel in ["Private event sentinel", "fixture-source", "Fixture account", "Synthetic destination", "calendar-chosen", "synthetic-item-identifier", "America/Detroit"] {
            #expect(!raw.contains(sentinel))
        }
        await fixture.mismatchReadback()
        let reminder = try registry.reviewCreate(destination: LocalAgendaFixture.writable(.reminders), scope: .workspace,
            title: "Private reminder sentinel", start: start, end: nil, timeZoneID: "America/Detroit")
        #expect(await registry.confirm(reminder.id, allowed: { $0 == .workspace }) == .uncertain)
        #expect(await fixture.commits.count == 2)
        #expect(journal.entries(scope: .workspace).first?.state == .uncertain)
        let reopened = LocalAgendaWriteJournal(directory: root)
        #expect(reopened.entries(scope: scope).first?.state == .verified)
        #expect(reopened.entries(scope: .workspace).first?.state == .uncertain)
        #expect(await fixture.commits.count == 2)
    }

    @Test func agendaDurableGateAndTerminalStorageFailureDoNotMutateOrRetry() async throws {
        for fault: PluginProviderWriteState in [.dispatching, .verified] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("AgendaFault-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = LocalAgendaFixture(), journal = LocalAgendaWriteJournal(directory: root, beforeSave: { rows in
                if rows.first?.state == fault { throw LocalAgendaWriteJournal.Issue.unavailable }
            })
            let registry = LocalAgendaRegistry(backend: fixture, journal: journal)
            try await registry.connect(.reminders, allowed: { true })
            let plan = try registry.reviewCreate(destination: LocalAgendaFixture.writable(.reminders), scope: .workspace,
                title: "Synthetic", start: Date(timeIntervalSinceReferenceDate: 900_000_000), end: nil)
            let outcome = await registry.confirm(plan.id, allowed: { $0 == .workspace })
            if fault == .dispatching {
                guard case .notSent = outcome else { Issue.record("Gate failure must not dispatch"); continue }
                #expect(await fixture.commits.isEmpty)
            } else {
                #expect(outcome == .uncertain)
                #expect(await fixture.commits.count == 1)
                #expect(journal.issue != nil)
            }
            let reopened = LocalAgendaWriteJournal(directory: root)
            #expect(reopened.records.first?.state == (fault == .dispatching ? .notSent : .uncertain))
            guard case .notSent = await registry.confirm(plan.id, allowed: { _ in true }) else { Issue.record("Old approval replayed"); continue }
            #expect(await fixture.commits.count == (fault == .dispatching ? 0 : 1))
        }
    }

    @Test func validSubstituteAgendaReceiptAtPublicationNeverCommitsOrFalselyVerifies() async throws {
        for fault: PluginProviderWriteState in [.approved,.dispatching,.verified] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("AgendaReadbackFault-\(UUID())")
            defer { try? FileManager.default.removeItem(at:root) }
            let fixture=LocalAgendaFixture(), journal=LocalAgendaWriteJournal(directory:root,beforeSync:{rows in
                if rows.first?.state==fault {
                    try Data(#"{"version":1,"records":[]}"#.utf8).write(to:root.appendingPathComponent("local-agenda-write-audit.json"), options:.atomic)
                }
            })
            let registry=LocalAgendaRegistry(backend:fixture,journal:journal)
            try await registry.connect(.reminders,allowed:{true})
            let plan=try registry.reviewCreate(destination:LocalAgendaFixture.writable(.reminders),scope:.workspace,title:"Synthetic",start:Date(timeIntervalSinceReferenceDate:900_000_000),end:nil)
            let result=await registry.confirm(plan.id,allowed:{$0 == .workspace})
            if fault == .verified { #expect(result == .uncertain) }
            else { guard case .notSent = result else { Issue.record("Substituted gate should not send");continue } }
            #expect(journal.issue != nil && !journal.busy)
            #expect(await fixture.attempts.count == (fault == .approved ? 0 : 1))
            #expect(await fixture.commits.count == (fault == .verified ? 1 : 0))
            guard case .notSent = await registry.confirm(plan.id, allowed:{_ in true}) else { Issue.record("Approval replayed");continue }
        }
    }

    @Test func exactLocalReadbackRequiresIdentifierDestinationTextTimeZoneAndNoExtras() throws {
        let destination = LocalAgendaFixture.writable(.calendar)
        let start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let title = "Café"
        let plan = try LocalAgendaCreatePlan(destination: destination, scope: .workspace, title: title,
            start: start, end: start.addingTimeInterval(1800), timeZoneID: "America/Detroit")
        func receipt(identifier: String = "synthetic", target: LocalAgendaDestination? = nil,
                     text: String? = nil, zone: String = "America/Detroit", extras: Bool = true) -> LocalAgendaCreateReceipt {
            .init(identifier: identifier, destination: target ?? destination, title: text ?? title, start: plan.start, end: plan.end, timeZoneID: zone, extraFieldsAbsent: extras)
        }
        #expect(receipt().matches(plan))
        #expect(!receipt(identifier: "").matches(plan))
        #expect(!receipt(target: LocalAgendaFixture.readOnly(.calendar)).matches(plan))
        #expect(title == "Cafe\u{301}") // Swift canonical equality is deliberately not enough.
        #expect(!receipt(text: "Cafe\u{301}").matches(plan))
        #expect(!receipt(zone: "America/New_York").matches(plan))
        #expect(!receipt(extras: false).matches(plan))
    }

    @Test func temporaryAgendaCanQueryButCannotReviewCreation() async throws {
        let fixture = LocalAgendaFixture(), registry = LocalAgendaRegistry(backend: fixture, allowCreate: false)
        try await registry.connect(.reminders, allowed: { true })
        let list = LocalAgendaFixture.writable(.reminders), start = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let range = try LocalAgendaRange(start: start, end: start.addingTimeInterval(3600))
        try await registry.query(list, range: range, scope: .workspace, allowed: { _ in true })
        #expect(registry.result?.items.count == 1)
        #expect(throws: LocalAgendaIssue.self) { try registry.reviewCreate(destination: list, scope: .workspace, title: "Synthetic", start: start, end: nil) }
        #expect(await fixture.attempts.isEmpty)
    }
}

@MainActor extension LocalAgendaTests {
    @Test func exactTimestampDistinguishesRepeatedFallBackHourAndHalfOpenQueryBoundary() throws {
        let destination = LocalAgendaDestination(id:"synthetic",kind:.calendar,title:"Local",sourceID:"s",sourceTitle:"Fixture",writable:true)
        let iso=ISO8601DateFormatter()
        let first=try #require(iso.date(from:"2026-11-01T05:30:00Z"))
        let second=try #require(iso.date(from:"2026-11-01T06:30:00Z"))
        let a=try LocalAgendaCreatePlan(destination:destination,scope:.workspace,title:"A",start:first,end:first.addingTimeInterval(1800),timeZoneID:"America/New_York")
        let b=try LocalAgendaCreatePlan(destination:destination,scope:.workspace,title:"B",start:second,end:second.addingTimeInterval(1800),timeZoneID:"America/New_York")
        #expect(a.exactTimestamp(a.start) == "2026-11-01T01:30:00-04:00")
        #expect(b.exactTimestamp(b.start) == "2026-11-01T01:30:00-05:00")
        let list=LocalAgendaDestination(id:"synthetic-list",kind:.reminders,title:"Local",sourceID:"s",sourceTitle:"Fixture",writable:true)
        #expect(throws: LocalAgendaIssue.self) {
            _ = try LocalAgendaCreatePlan(destination:list,scope:.workspace,title:"First fold",start:first,end:nil,timeZoneID:"America/New_York")
        }
        #expect(throws: LocalAgendaIssue.self) {
            _ = try LocalAgendaCreatePlan(destination:list,scope:.workspace,title:"Second fold",start:second,end:nil,timeZoneID:"America/New_York")
        }
        let ordinary=try #require(iso.date(from:"2026-11-01T08:30:00Z"))
        let reminder=try LocalAgendaCreatePlan(destination:list,scope:.workspace,title:"Ordinary due",start:ordinary,end:nil,timeZoneID:"America/New_York")
        let zone=try #require(TimeZone(identifier:"America/New_York"))
        #expect(LocalAgendaCreatePlan.exactReminderDue(at:reminder.start,zone:zone)?.date == ordinary)
        let range=try LocalAgendaRange(start:first,end:second)
        #expect(!range.overlaps(first.addingTimeInterval(-60),first))
        #expect(range.overlaps(first,first))
        #expect(!range.overlaps(second,second))
        #expect(range.overlaps(first,second))
        #expect(!range.overlaps(second,first))
        #expect(LocalAgendaItem.safeTitle("safe\u{202E}title") == "safe title")
    }
}
