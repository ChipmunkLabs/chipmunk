import Foundation
import SwiftUI

/// A persisted host-wide hold is independent of each task's pause state.
struct ScheduleHold: Codable, Equatable, Identifiable {
    let id: UUID
    let since: Date
    let until: Date?
    init(id: UUID = UUID(), since: Date, until: Date?) {
        self.id = id; self.since = since; self.until = until
    }
    var valid: Bool {
        let bounds = Date.distantPast...Date.distantFuture
        return bounds.contains(since) && (until.map {
            bounds.contains($0) && $0 > since && $0.timeIntervalSince(since) <= 24 * 60 * 60
        } ?? true)
    }
    func endsBy(_ now: Date) -> Bool { until.map { $0 <= now } ?? false }
}

struct ScheduleQueueSnapshot: Equatable {
    let ready: Int
    let blocked: Int
    let quiet: Int
    let paused: Int
    let future: Int
    let finished: Int
    let active: Bool
    let nextFuture: Date?
    let held: Bool

    init(tasks: [ScheduledPrompt], active: UUID?, at now: Date, hold: ScheduleHold?,
         unavailable: (ScheduledPrompt) -> Bool) {
        self.active = active != nil
        held = hold != nil
        var ready = 0, blocked = 0, quiet = 0, paused = 0, future = 0, finished = 0
        var next: Date?
        for task in tasks {
            guard let fire = task.nextFire else { finished += 1; continue }
            if task.paused { paused += 1; continue }
            if fire > now {
                future += 1
                if next == nil || fire < next! { next = fire }
            } else if task.isQuiet(at: now) { quiet += 1 }
            else if unavailable(task) { blocked += 1 }
            else { ready += 1 }
        }
        self.ready = ready; self.blocked = blocked; self.quiet = quiet
        self.paused = paused; self.future = future; self.finished = finished; nextFuture = next
    }
}

/// UI preview never changes per-task pause flags, nextFire, permissions or
/// ongoing run state. A timed hold is released only by a persisted transition.
struct ScheduleQueueControlView: View {
    @ObservedObject var book: ScheduleBook
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var period: HoldPeriod = .hour
    @State private var snapshot: ScheduleHold?
    @State private var issue: String?

    enum HoldPeriod: String, CaseIterable {
        case halfHour = "30 minutes", hour = "1 hour", today = "24 hours", indefinite = "Until I resume"
        func until(start: Date) -> Date? {
            switch self {
            case .halfHour: return start.addingTimeInterval(30 * 60)
            case .hour: return start.addingTimeInterval(3600)
            case .today: return start.addingTimeInterval(24 * 3600)
            case .indefinite: return nil
            }
        }
    }

    private var counts: ScheduleQueueSnapshot {
        ScheduleQueueSnapshot(tasks: book.tasks, active: book.active?.id, at: book.now,
                              hold: book.archive.hold, unavailable: { book.unavailable($0, model: model) != nil })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SheetHeading(icon: "pause.circle", title: "Schedule control",
                         detail: "Manage automatic work on this Mac")
            HStack(spacing: 8) {
                stat("Ready", counts.ready, "clock")
                stat("Blocked", counts.blocked, "exclamationmark.circle")
                stat("Quiet hours", counts.quiet, "moon")
            }
            Text("Individually paused: \(counts.paused) · Future: \(counts.future) · No future run: \(counts.finished)")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let date = counts.nextFuture {
                Text("Next scheduled time: " + date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if let hold = snapshot {
                Label("Automatic work is paused", systemImage: "pause.circle.fill").font(.headline)
                    .foregroundStyle(Color.orange)
                Text(hold.until.map { "Scheduled to resume after " + $0.formatted(date: .abbreviated, time: .shortened) }
                     ?? "Paused until you resume it manually.")
                    .font(.callout)
                Text("Resume releases only this global hold. Individually paused tasks remain paused. Due jobs can catch up once on the next host check.")
                    .foregroundStyle(Color.readableSecondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Pause automatic runs").font(.headline)
                WorkspaceChoice(label: "Hold duration", icon: "pause.circle", values: HoldPeriod.allCases,
                                selection: $period, title: { $0.rawValue })
                Text("Existing schedules and individually paused tasks are unchanged. You can still run a task manually; an active run continues unless separately stopped.")
                    .foregroundStyle(Color.readableSecondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let issue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Color.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(snapshot == nil ? "Pause automatic runs" : "Resume automatic runs") {
                    let date = Date()
                    let success = snapshot == nil
                        ? book.setHold(ScheduleHold(since: date, until: period.until(start: date)), replacing: nil)
                        : book.setHold(nil, replacing: snapshot)
                    if success { dismiss() }
                    else { issue = "Schedule changed or could not save. Reopen this control and review again." }
                }.buttonStyle(ActionStyle(.primary))
                    .disabled(book.loadFailed || book.needsFlush || book.archive.hold != snapshot)
            }
        }.padding(22).frame(width: 480)
            .onAppear { snapshot = book.archive.hold }
    }

    private func stat(_ title: String, _ count: Int, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: icon).foregroundStyle(Color.readableSecondary)
            Text(count.formatted()).font(.title2.weight(.semibold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(Color.readableSecondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}
