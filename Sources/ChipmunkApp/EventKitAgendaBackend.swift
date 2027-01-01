@preconcurrency import EventKit
import Foundation

private extension LocalAgendaKind {
    var entity: EKEntityType { self == .calendar ? .event : .reminder }
}

/// Lazily constructs the EventKit store only after an explicit user
/// connection request. Objects never escape the backend as EventKit references.
actor EventKitAgendaBackend: LocalAgendaBackend {
    private var eventStore: EKEventStore?
    private var connected = Set<LocalAgendaKind>()

    func connect(_ kind: LocalAgendaKind) async throws -> [LocalAgendaDestination] {
        try Task.checkCancellation()
        let store: EKEventStore
        if let eventStore { store = eventStore }
        else { store = EKEventStore(); eventStore = store }
        let status = EKEventStore.authorizationStatus(for: kind.entity)
        guard status != .denied && status != .restricted else { throw LocalAgendaIssue.permission }
        if !hasFullAccess(kind) {
            let granted: Bool
            if #available(macOS 14, *) {
                granted = kind == .calendar ? try await store.requestFullAccessToEvents() : try await store.requestFullAccessToReminders()
            } else {
                granted = try await store.requestAccess(to: kind.entity)
            }
            guard granted else { throw LocalAgendaIssue.permission }
        }
        try Task.checkCancellation()
        guard hasFullAccess(kind) else { throw LocalAgendaIssue.permission }
        connected.insert(kind)
        // Source names and writable status are needed for explicit destination
        // selection; no events or reminder items are fetched on connect.
        let calendars = store.calendars(for: kind.entity)
        guard calendars.count <= 256 else { throw LocalAgendaIssue.unavailable }
        return calendars.map { destination($0, kind: kind) }.sorted {
            if $0.sourceTitle != $1.sourceTitle { return $0.sourceTitle.localizedStandardCompare($1.sourceTitle) == .orderedAscending }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private func hasFullAccess(_ kind: LocalAgendaKind) -> Bool {
        let status = EKEventStore.authorizationStatus(for: kind.entity)
        if #available(macOS 14, *) { return status == .fullAccess }
        return status == .authorized
    }

    private func authorizedStore(_ kind: LocalAgendaKind) throws -> EKEventStore {
        guard connected.contains(kind), let eventStore, hasFullAccess(kind) else { throw LocalAgendaIssue.permission }
        return eventStore
    }

    private func destination(_ calendar: EKCalendar, kind: LocalAgendaKind) -> LocalAgendaDestination {
        LocalAgendaDestination(id: calendar.calendarIdentifier, kind: kind, title: calendar.title,
            sourceID: calendar.source?.sourceIdentifier ?? "", sourceTitle: calendar.source?.title ?? "Unknown source",
            writable: calendar.allowsContentModifications)
    }

    private func exactCalendar(_ expected: LocalAgendaDestination, store: EKEventStore) throws -> EKCalendar {
        guard hasFullAccess(expected.kind),
              let match = store.calendars(for: expected.kind.entity).first(where: { $0.calendarIdentifier == expected.id }),
              destination(match, kind: expected.kind).exactlyMatches(expected) else { throw LocalAgendaIssue.stale }
        return match
    }

    func query(_ expected: LocalAgendaDestination, range: LocalAgendaRange) async throws -> LocalAgendaResult {
        try Task.checkCancellation()
        let store = try authorizedStore(expected.kind)
        let calendar = try exactCalendar(expected, store: store)
        if expected.kind == .calendar {
            let predicate = store.predicateForEvents(withStart: range.start, end: range.end, calendars: [calendar])
            let events = store.events(matching: predicate)
            try Task.checkCancellation()
            guard hasFullAccess(expected.kind) else { throw LocalAgendaIssue.permission }
            let summaries = events.compactMap { event -> LocalAgendaItem? in
                guard event.calendar?.calendarIdentifier == expected.id, let start = event.startDate, let end = event.endDate,
                      range.overlaps(start, end) else { return nil }
                return LocalAgendaItem(title: LocalAgendaItem.safeTitle(event.title), start: start, end: end, allDay: event.isAllDay)
            }
            return .bounded(summaries)
        }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: range.start, ending: range.end, calendars: [calendar])
        let gate = ReminderFetchGate()
        let result: LocalAgendaResult = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard gate.install(continuation) else { continuation.resume(throwing: CancellationError()); return }
                let token = store.fetchReminders(matching: predicate) { reminders in
                    guard let reminders else { gate.finish(.failure(LocalAgendaIssue.unreadable)); return }
                    let values = reminders.compactMap { reminder -> LocalAgendaItem? in
                        guard reminder.calendar?.calendarIdentifier == expected.id, !reminder.isCompleted,
                              let components = reminder.dueDateComponents,
                              let due = components.date ?? Calendar.current.date(from: components),
                              range.contains(due) else { return nil }
                        return LocalAgendaItem(title: LocalAgendaItem.safeTitle(reminder.title), start: due, end: nil, allDay: components.hour == nil)
                    }
                    gate.finish(.success(.bounded(values)))
                }
                if !gate.setToken(token) { store.cancelFetchRequest(token) }
            }
        } onCancel: {
            gate.cancel()
            Task { await self.cancelFetch(gate) }
        }
        try Task.checkCancellation()
        guard hasFullAccess(expected.kind) else { throw LocalAgendaIssue.permission }
        return result
    }

    private func cancelFetch(_ gate: ReminderFetchGate) {
        if let token = gate.takeCancelledToken() { eventStore?.cancelFetchRequest(token) }
    }

    func create(_ plan: LocalAgendaCreatePlan, beforeCommit: @escaping @Sendable () async -> Bool) async throws -> LocalAgendaCreateReceipt {
        let store = try authorizedStore(plan.destination.kind)
        _ = try exactCalendar(plan.destination, store: store)
        guard plan.destination.writable, plan.expires > Date(), let zone = TimeZone(identifier: plan.timeZoneID) else { throw LocalAgendaIssue.stale }
        let reviewedDue: DateComponents?
        if plan.destination.kind == .reminders {
            guard let due = LocalAgendaCreatePlan.exactReminderDue(at: plan.start, zone: zone) else { throw LocalAgendaIssue.ambiguousReminderTime }
            reviewedDue = due
        } else { reviewedDue = nil }
        try Task.checkCancellation()
        guard await beforeCommit() else { throw LocalAgendaIssue.stale }
        try Task.checkCancellation()
        // Revalidate the selected calendar after the async permission/durable
        // dispatch gate and immediately before the single EventKit save.
        _ = try authorizedStore(plan.destination.kind)
        let calendar = try exactCalendar(plan.destination, store: store)
        guard calendar.allowsContentModifications else { throw LocalAgendaIssue.stale }
        let verified: LocalAgendaCreateReceipt
        if plan.destination.kind == .calendar {
            guard let end = plan.end else { throw LocalAgendaIssue.invalid }
            let event = EKEvent(eventStore: store)
            event.calendar = calendar; event.title = plan.title; event.startDate = plan.start; event.endDate = end
            event.timeZone = zone
            event.alarms = nil
            // No attendee/invitation, custom alarms, notes, recurrence or existing item mutation.
            try store.save(event, span: .thisEvent, commit: true)
            try Task.checkCancellation()
            _ = try authorizedStore(.calendar)
            // Only read back the exact identifier from this save. A sync can
            // change local identifiers; never search by title/time as a fallback.
            guard let identifier = event.eventIdentifier, !identifier.isEmpty,
                  let saved = store.event(withIdentifier: identifier), saved.eventIdentifier == identifier,
                  let actualCalendar = saved.calendar, let title = saved.title,
                  let start = saved.startDate, let end = saved.endDate, let actualZone = saved.timeZone else { throw LocalAgendaIssue.unreadable }
            verified = .init(identifier: identifier, destination: destination(actualCalendar, kind: .calendar),
                title: title, start: start, end: end, timeZoneID: actualZone.identifier,
                extraFieldsAbsent: !saved.isAllDay && !saved.hasAttendees && !saved.hasRecurrenceRules && !saved.hasAlarms
                    && (saved.notes ?? "").isEmpty && (saved.location ?? "").isEmpty && saved.structuredLocation == nil && saved.url == nil)
        } else {
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = calendar; reminder.title = plan.title; reminder.alarms = nil; reminder.priority = 0
            guard let reviewedDue else { throw LocalAgendaIssue.ambiguousReminderTime }
            reminder.dueDateComponents = reviewedDue
            try store.save(reminder, commit: true)
            try Task.checkCancellation()
            _ = try authorizedStore(.reminders)
            let identifier = reminder.calendarItemIdentifier
            guard !identifier.isEmpty,
                  let saved = store.calendarItem(withIdentifier: identifier) as? EKReminder, saved.calendarItemIdentifier == identifier,
                  let actualCalendar = saved.calendar, let title = saved.title,
                  let actualDue = saved.dueDateComponents, let actualZone = actualDue.timeZone,
                  actualDue.calendar?.identifier == .gregorian, actualDue.hour != nil, actualDue.minute != nil,
                  actualDue.second == nil || actualDue.second == 0 else { throw LocalAgendaIssue.unreadable }
            var actualDateCalendar = Calendar(identifier: .gregorian); actualDateCalendar.timeZone = actualZone
            var exactDue = actualDue; exactDue.second = 0
            guard let start = exactDue.date ?? actualDateCalendar.date(from: exactDue),
                  LocalAgendaCreatePlan.exactReminderDue(at: start, zone: actualZone) != nil else { throw LocalAgendaIssue.unreadable }
            verified = .init(identifier: identifier, destination: destination(actualCalendar, kind: .reminders),
                title: title, start: start, end: nil, timeZoneID: actualZone.identifier,
                extraFieldsAbsent: !saved.isCompleted && saved.completionDate == nil && saved.priority == 0 && saved.startDateComponents == nil
                    && !saved.hasRecurrenceRules && !saved.hasAlarms && (saved.notes ?? "").isEmpty && (saved.location ?? "").isEmpty && saved.url == nil)
        }
        guard verified.matches(plan) else { throw LocalAgendaIssue.unreadable }
        return verified
    }
}

/// Bridges only EventKit's cancellable reminder query callback. The request
/// token is read back on the backend actor, not sent to a detached task.
private final class ReminderFetchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<LocalAgendaResult, Error>?
    private var token: Any?
    private var finished = false
    private var cancelled = false

    func install(_ continuation: CheckedContinuation<LocalAgendaResult, Error>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return false }
        self.continuation = continuation
        return true
    }
    func setToken(_ token: Any) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if cancelled { return false }
        if !finished { self.token = token }
        return true
    }
    func finish(_ result: Result<LocalAgendaResult, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let waiting = continuation; continuation = nil; token = nil
        lock.unlock()
        waiting?.resume(with: result)
    }
    func cancel() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true; cancelled = true
        let waiting = continuation; continuation = nil
        lock.unlock()
        waiting?.resume(throwing: CancellationError())
    }
    func takeCancelledToken() -> Any? {
        lock.lock(); defer { lock.unlock() }
        guard cancelled else { return nil }
        let value = token; token = nil
        return value
    }
}
