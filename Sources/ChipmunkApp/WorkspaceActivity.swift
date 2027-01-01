import Foundation
import SwiftUI

/// A local, read-only layer over the existing owners of jobs and results.
struct WorkspaceActivityEntry: Identifiable, Equatable {
    enum Category: String, CaseIterable, Identifiable {
        case all = "All", review = "Review", running = "Active / queued", attention = "Needs attention",
             unread = "Unread", recent = "History"
        var id: Self { self }
        var rank: Int {
            switch self {
            case .review: return 0
            case .attention: return 1
            case .running: return 2
            case .unread: return 3
            case .recent, .all: return 4
            }
        }
        var icon: String {
            switch self {
            case .review: return "checkmark.seal"
            case .running: return "waveform"
            case .attention: return "exclamationmark.triangle"
            case .unread: return "envelope.badge"
            case .recent, .all: return "clock"
            }
        }
    }
    enum Anchor: Equatable {
        case live(PetSignal), task(UUID), result(UUID), team(room: UUID, task: UUID)
        case codeEvent(UUID), pluginEvent(UUID)
    }

    let id: String
    let category: Category
    let title: String
    let detail: String
    let date: Date?
    let page: WorkspaceCommand
    let anchor: Anchor
    var isUnread = false

    func matches(_ query: String, category: Category) -> Bool {
        guard category == .all || self.category == category || (category == .unread && isUnread) else { return false }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || [title, detail, page.info.title].contains { $0.localizedStandardContains(term) }
    }
}

struct WorkspaceActivitySnapshot {
    let entries: [WorkspaceActivityEntry]

    @MainActor init(model: ChatViewModel, now: Date = Date()) {
        var rows: [WorkspaceActivityEntry] = []
        func label(_ signal: PetSignal) -> WorkspaceActivityEntry.Category {
            switch signal.state {
            case .waiting: return .review
            case .error, .disconnected: return .attention
            case .paused: return .attention
            default: return .running
            }
        }
        // Generic local status contains no raw prompt, path or provider data.
        for signal in ChipMenuActivity(model: model, now: now).rows {
            rows.append(.init(id: "live-" + signal.page.rawValue, category: label(signal),
                              title: signal.page.info.title, detail: signal.state.rawValue,
                              date: nil, page: signal.page, anchor: .live(signal)))
        }
        // Record-backed items use stable IDs and exact destinations. Unread
        // failure appears under attention and unread; the row is listed once.
        for run in model.schedule.runs.prefix(30) where run.state != .running {
            let category: WorkspaceActivityEntry.Category = run.unread
                ? ([.failed, .interrupted].contains(run.state) ? .attention : .unread) : .recent
            rows.append(.init(id: "run-" + run.id.uuidString, category: category,
                              title: run.title, detail: run.state.rawValue + (run.unread && category != .unread ? " · Unread" : ""),
                              date: run.finished ?? run.started, page: .schedule, anchor: .result(run.id), isUnread: run.unread))
        }
        for task in model.schedule.tasks where task.isDue(at: now) && !task.isQuiet(at: now) {
            let held = model.schedule.archive.hold != nil
            let blocked = model.schedule.unavailable(task, model: model) != nil
            rows.append(.init(id: "task-" + task.id.uuidString, category: held || blocked ? .attention : .running,
                              title: task.title, detail: held ? "Automatic runs on hold" : blocked ? "Needs connection or source" : "Due · Waiting for host",
                              date: task.nextFire, page: .schedule, anchor: .task(task.id)))
        }
        let roster = model.miniChips.members
        for (room, tasks) in model.miniChips.archive.rooms {
            for task in tasks.suffix(8) {
                let pending = task.turns.contains { $0.state == .responding || $0.state == .queued }
                let failed = task.turns.contains { $0.state == .failed || $0.state == .stopped }
                let category: WorkspaceActivityEntry.Category = pending ? .running : failed && task.id == tasks.last?.id ? .attention : .recent
                let roomName = room == MiniChipArchive.teamID ? "Team room" : roster.first { $0.id == room }?.name ?? "MiniChip"
                let count = task.turns.filter { $0.state == .complete }.count
                rows.append(.init(id: "mini-" + room.uuidString + "-" + task.id.uuidString,
                                  category: category, title: roomName + " · Task", detail: "\(count)/\(task.turns.count) complete",
                                  date: task.created, page: .team, anchor: .team(room: room, task: task.id)))
            }
        }
        for event in model.projectActions.events.prefix(20) {
            // Code activity descriptions may contain local paths. Omit them
            // from this overview; the existing Activity sheet shows details.
            let category: WorkspaceActivityEntry.Category = ["Failed", "Interrupted", "Expired"].contains(event.label) && event.id == model.projectActions.events.first?.id ? .attention : .recent
            rows.append(.init(id: "code-" + event.id.uuidString, category: category,
                              title: "Code · " + String(event.label.prefix(80)), detail: "Local action receipt",
                              date: event.time, page: .code, anchor: .codeEvent(event.id)))
        }
        for event in model.plugins.activity.prefix(16) {
            let needs = ["failed", "unconfirmed", "unavailable", "timed out", "blocked"].contains { event.event.localizedCaseInsensitiveContains($0) } && model.plugins.activity.first(where: { $0.plugin == event.plugin })?.id == event.id
            rows.append(.init(id: "plugin-" + event.id.uuidString, category: needs ? .attention : .recent,
                              title: event.plugin.name, detail: String(event.event.prefix(120)), date: event.time,
                              page: .plugins, anchor: .pluginEvent(event.id)))
        }
        entries = Array(rows.sorted {
            if $0.category.rank != $1.category.rank { return $0.category.rank < $1.category.rank }
            let first = $0.date ?? .distantFuture, second = $1.date ?? .distantFuture
            return first != second ? first > second : $0.id < $1.id
        }.prefix(160))
    }

    func rows(query: String, category: WorkspaceActivityEntry.Category) -> [WorkspaceActivityEntry] {
        entries.filter { $0.matches(query, category: category) }
    }
}

extension WorkspaceRouter {
    /// A row never approves, writes, reruns, or grants access. Verify the
    /// underlying owner's current state again before navigating.
    @MainActor func openActivity(_ entry: WorkspaceActivityEntry, model: ChatViewModel) -> Bool {
        guard !model.resetting, !model.changingProvider, !model.branchingChat else { return false }
        switch entry.anchor {
        case .live(let signal):
            guard ChipMenuActivity(model: model, now: Date()).stillCurrent(signal) else { return false }
            perform(signal.page, model: model)
        case .task(let id):
            guard model.schedule.tasks.contains(where: { $0.id == id }) else { return false }
            scheduleLookup = .task(id); open(.schedule, model: model)
        case .result(let id):
            guard model.schedule.runs.contains(where: { $0.id == id }) else { return false }
            scheduleLookup = .result(id); open(.schedule, model: model)
        case .team(let room, let task):
            guard model.miniChips.openAssignment(task, room: room) else { return false }
            open(.miniChips, model: model)
        case .codeEvent(let id):
            guard model.projectActions.events.contains(where: { $0.id == id }),
                  !model.projectActions.waiting else { return false }
            if model.coding.index != nil {
                model.projectActions.activityTarget = id
                model.projectActions.showingActivity = true
            }
            open(.code, model: model)
        case .pluginEvent(let id):
            guard model.plugins.activity.contains(where: { $0.id == id }) else { return false }
            pluginActivityTarget = id; open(.plugins, model: model)
        }
        return true
    }
}

struct WorkspaceActivityView: View {
    @ObservedObject var model: ChatViewModel
    let back: () -> Void
    let navigate: (WorkspaceActivityEntry) -> Bool
    @State private var category = WorkspaceActivityEntry.Category.all
    @State private var query = ""
    @State private var issue: String?
    @State private var codeReceipt: ProjectActions.Event?
    @State private var digest: WorkspaceActivityDigestRequest?
    @Environment(\.runWorkspaceCommand) private var command

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackToChat(action: back).foregroundStyle(Color.readableSecondary)
                Spacer()
            }.frame(height: 52).padding(.horizontal, 16)
            TimelineView(.periodic(from: .now, by: 1.5)) { timeline in
                let snapshot = WorkspaceActivitySnapshot(model: model, now: timeline.date)
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Activity").font(.system(size: 28, weight: .semibold, design: .rounded))
                                .accessibilityAddTraits(.isHeader)
                            Text("Reviews, tasks and recent local work in one place.")
                                .foregroundStyle(Color.readableSecondary).font(.callout)
                        }
                        Spacer()
                        Button { digest = WorkspaceActivityDigestRequest(rows: snapshot.entries, at: timeline.date, model: model) } label: {
                            Label("Review snapshot", systemImage: "list.bullet.clipboard")
                        }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(snapshot.entries.isEmpty)
                        Label("On this Mac", systemImage: "lock").font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                    HStack(spacing: 9) {
                        summary(.review, snapshot)
                        summary(.attention, snapshot)
                        summary(.running, snapshot)
                        summary(.unread, snapshot)
                    }
                    HStack {
                        WorkspaceChoice(label: "Activity filter", icon: "line.3.horizontal.decrease.circle",
                                        values: WorkspaceActivityEntry.Category.allCases,
                                        selection: $category, title: { $0.rawValue }).frame(maxWidth: 260)
                        Spacer(minLength: 4)
                        TextField("Search activity", text: $query).workspaceField().frame(maxWidth: 240)
                        if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search") }
                    }
                    if let issue { Label(issue, systemImage: "info.circle").font(.callout).foregroundStyle(Color.orange) }
                    let entries = snapshot.rows(query: query, category: category)
                    if entries.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "tray").font(.system(size: 30, weight: .light)).foregroundStyle(Color.readableSecondary)
                            Text(query.isEmpty ? "You're caught up" : "No matching activity").font(.headline)
                            Text(query.isEmpty ? "New tasks and reviews will appear here as you work." : "Try different search terms.")
                                .font(.callout).foregroundStyle(Color.readableSecondary)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(entries) { row in
                                    Button {
                                        if case .codeEvent(let id) = row.anchor {
                                            codeReceipt = model.projectActions.events.first { $0.id == id }
                                            issue = codeReceipt == nil ? "This receipt no longer exists." : nil
                                        } else {
                                            issue = navigate(row) ? nil : "This item changed or can’t be opened. Check the current workspace."
                                        }
                                    } label: {
                                        HStack(spacing: 11) {
                                            Image(systemName: row.page.info.icon).font(.system(size: 17))
                                                .frame(width: 32, height: 32)
                                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(verbatim: row.title).font(.callout.weight(.medium)).lineLimit(1)
                                                HStack(spacing: 6) {
                                                    Text(row.category.rawValue).foregroundStyle(row.category == .review || row.category == .attention ? Color.orange : Color.readableSecondary)
                                                    Text("·")
                                                    Text(verbatim: row.detail).lineLimit(1).foregroundStyle(Color.readableSecondary)
                                                }.font(.caption)
                                            }
                                            Spacer(minLength: 2)
                                            if let date = row.date {
                                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                                    .font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
                                            }
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.readableSecondary)
                                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(WorkspaceButtonStyle(radius: 10))
                                        .background(Color.primary.opacity(0.018), in: RoundedRectangle(cornerRadius: 10))
                                }
                            }.padding(.bottom, 12)
                        }
                    }
                }.padding(.horizontal, 26).padding(.bottom, 13)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Divider()
            Text("Opening activity never approves or executes anything. History is bounded by each local workspace.")
                .font(.caption).foregroundStyle(Color.readableSecondary).padding(12)
        }.sheet(item: $digest) { request in
            WorkspaceActivityDigestView(request: request, model: model, openChip: { command(.chip) })
        }.sheet(item: $codeReceipt) { receipt in
            VStack(alignment: .leading, spacing: 13) {
                SheetHeading(icon: "clock.arrow.circlepath", title: "Code action receipt", detail: receipt.label)
                Text(receipt.time.formatted()).font(.caption).foregroundStyle(Color.readableSecondary)
                Text(verbatim: receipt.detail).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text("This is the saved historical action summary, not a fresh check or approval. Full command output is not saved here.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Done") { codeReceipt = nil }.keyboardShortcut(.cancelAction)
                }
            }.padding(22).frame(width: 460)
        }
    }

    private func summary(_ filter: WorkspaceActivityEntry.Category, _ snapshot: WorkspaceActivitySnapshot) -> some View {
        Button { category = category == filter ? .all : filter } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: filter.icon)
                    Spacer(minLength: 0)
                    Text(snapshot.rows(query: "", category: filter).count.formatted())
                        .font(.title2.weight(.semibold)).monospacedDigit()
                }
                Text(filter.rawValue).font(.caption).lineLimit(1)
            }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(category == filter ? 0.10 : 0.04), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(WorkspaceButtonStyle(radius: 10))
            .accessibilityAddTraits(category == filter ? .isSelected : [])
    }
}
