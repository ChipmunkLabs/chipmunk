import Foundation
import ChipmunkCore

struct ScheduledPrompt: Identifiable, Codable, Equatable {
    enum Cadence: String, CaseIterable, Codable {
        case once = "Once", daily = "Daily", weekdays = "Weekdays", weekly = "Weekly"
        var icon: String {
            switch self {
            case .once: return "clock"
            case .daily: return "sun.max"
            case .weekdays: return "calendar"
            case .weekly: return "repeat"
            }
        }
    }

    let id: UUID
    var title: String
    var prompt: String
    var modelID: String
    var endpoint: String
    var start: Date
    var zoneID: String
    var cadence: Cadence
    var paused = false
    var nextFire: Date?
    var scope: ScheduleScope?
    var baseline: ScheduleEvidence?
    var lastCheck: Date?
    var lastSummary: String?

    init(id: UUID = UUID(), title: String = "", prompt: String = "", modelID: String,
         endpoint: String, start: Date, zoneID: String = TimeZone.current.identifier, cadence: Cadence = .once) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.modelID = modelID
        self.endpoint = endpoint
        self.zoneID = zoneID
        self.cadence = cadence
        self.start = start
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zoneID) ?? .current
        return calendar
    }

    /// Keep the date and wall time shown in the editor when the user changes
    /// regions. Use the same DST rules as a recurring schedule.
    mutating func selectZone(_ id: String) {
        guard id != zoneID, let zone = TimeZone(identifier: id) else { return }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: start)
        var target = calendar
        target.timeZone = zone
        var noon = DateComponents()
        noon.year = parts.year
        noon.month = parts.month
        noon.day = parts.day
        noon.hour = 12
        guard let day = target.date(from: noon), let hour = parts.hour, let minute = parts.minute,
              let adjusted = target.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                                         matchingPolicy: .nextTime, repeatedTimePolicy: .first) else { return }
        zoneID = id
        start = adjusted
        nextFire = nil
    }

    /// A duplicate is an unsaved draft. Preserve the destination so changing
    /// servers requires a deliberate choice. File grants never carry over.
    func duplicate(at now: Date) -> Self {
        let fallback = (calendar.dateInterval(of: .minute, for: now)?.start ?? now).addingTimeInterval(3600)
        var copy = Self(title: String(title.prefix(95)) + " copy", prompt: prompt, modelID: modelID,
                        endpoint: endpoint, start: next(after: now) ?? fallback, zoneID: zoneID, cadence: cadence)
        copy.paused = paused
        copy.scope = scope
        copy.scope?.file?.revoke()
        return copy
    }

    var valid: Bool {
        let dates = Date.distantPast...Date.distantFuture
        return (scope?.valid ?? true) && (baseline?.valid ?? true) &&
        (baseline == nil || baseline?.id == scope?.sourceID) &&
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 100 &&
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && prompt.utf8.count <= 32 * 1024 &&
        !modelID.isEmpty && LocalAPIEndpoint.stored(endpoint)?.url.absoluteString == endpoint &&
        TimeZone(identifier: zoneID) != nil && dates.contains(start) &&
        (lastCheck.map(dates.contains) ?? true) &&
        (nextFire.map { dates.contains($0) && $0 >= start && (cadence != .once || $0 == start) } ?? true)
    }

    func isDue(at now: Date) -> Bool { !paused && nextFire.map { $0 <= now } == true }

    /// Anchor the wall time to the *original* selection. Spring gaps move
    /// forward to the next valid minute. A repeated fall hour runs only once.
    func next(after now: Date) -> Date? {
        if cadence == .once { return start > now ? start : nil }
        let calendar = calendar
        let hour = calendar.component(.hour, from: start)
        let minute = calendar.component(.minute, from: start)
        let weekday = calendar.component(.weekday, from: start)
        // An explicit start can be the second 01:30 on a fall-back day.
        // Reconstructing it with .first would skip the entire first day.
        if start > now, cadence != .weekdays || (2...6).contains(weekday) { return start }
        let first = calendar.startOfDay(for: max(now, start))
        for offset in 0...8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: first) else { continue }
            let index = calendar.component(.weekday, from: day)
            if cadence == .weekdays && !(2...6).contains(index) { continue }
            if cadence == .weekly && index != weekday { continue }
            guard let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                                           matchingPolicy: .nextTime, repeatedTimePolicy: .first),
                  calendar.isDate(day, inSameDayAs: date), date >= start, date > now else { continue }
            return date
        }
        return nil
    }

    var summary: String {
        let time = start.formatted(.dateTime.hour().minute().timeZone(.specificName(.short)).withZone(calendar.timeZone))
        switch cadence {
        case .once: return start.formatted(.dateTime.month().day().hour().minute().timeZone(.specificName(.short)).withZone(calendar.timeZone))
        case .weekly: return start.formatted(.dateTime.weekday(.wide).hour().minute().timeZone(.specificName(.short)).withZone(calendar.timeZone))
        default: return "\(cadence.rawValue) · \(time)"
        }
    }

    func formatted(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().hour().minute().timeZone(.specificName(.short)).withZone(calendar.timeZone))
    }

    /// Normalize only when a user saves a task. Reopening the app must keep
    /// an overdue occurrence intact so the runner can claim it exactly once.
    mutating func prepare(at now: Date, replacing original: Self? = nil) {
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        start = calendar.dateInterval(of: .minute, for: start)?.start ?? start
        // Editing a waiting task to repair its route or source must keep
        // the original occurrence, even if it is several days overdue.
        if let original, original.id == id, original.start == start,
           original.zoneID == zoneID, original.cadence == cadence {
            nextFire = original.nextFire
            if original.paused && !paused { resume(at: now) }
            return
        }
        nextFire = next(after: now)
    }

    mutating func resume(at now: Date) {
        paused = false
        // Skip recurrences missed during an intentional pause, but never
        // move a claimed occurrence backwards after a clock adjustment.
        if cadence != .once, let nextFire, nextFire <= now {
            self.nextFire = next(after: now)
        }
    }
}

private extension Date.FormatStyle {
    func withZone(_ zone: TimeZone) -> Self {
        var style = self
        style.timeZone = zone
        return style
    }
}

struct ScheduleRun: Identifiable, Codable, Equatable {
    enum State: String, Codable {
        case running = "Running", complete = "Completed", stopped = "Stopped", interrupted = "Interrupted", failed = "Failed"
        var icon: String {
            switch self {
            case .running: return "clock"
            case .complete: return "checkmark.circle"
            case .stopped: return "stop.circle"
            case .interrupted, .failed: return "exclamationmark.triangle"
            }
        }
    }

    let id: UUID
    let taskID: UUID
    let title: String
    let prompt: String
    let modelID: String
    let scheduledFor: Date?
    let started: Date
    var finished: Date?
    var state: State = .running
    var output = ""
    var problem: String?
    var unread = false
    var change: ScheduleChange?
    var preference: String?

    init(_ job: ScheduledPrompt, scheduledFor: Date?, now: Date) {
        id = UUID()
        taskID = job.id
        title = job.title
        prompt = job.prompt
        modelID = job.modelID
        self.scheduledFor = scheduledFor
        started = now
        preference = job.scope?.includedPreference(at: now)
    }
}

struct ScheduleArchive: Codable, Equatable {
    var version = 1
    var tasks: [ScheduledPrompt] = []
    var runs: [ScheduleRun] = []
    var hold: ScheduleHold?

    var valid: Bool {
        let dates = Date.distantPast...Date.distantFuture
        return version == 1 && (hold?.valid ?? true) && tasks.count <= 64 && runs.count <= 60 &&
        Set(tasks.map(\.id)).count == tasks.count && Set(runs.map(\.id)).count == runs.count &&
        tasks.allSatisfy(\.valid) && runs.allSatisfy { run in
            dates.contains(run.started) && (run.finished.map(dates.contains) ?? true) &&
            (run.scheduledFor.map(dates.contains) ?? true) &&
            (run.change?.valid ?? true) && (run.preference?.utf8.count ?? 0) <= 1024 &&
            run.output.utf8.count <= 128 * 1024 && tasks.contains { $0.id == run.taskID }
        }
    }
}
