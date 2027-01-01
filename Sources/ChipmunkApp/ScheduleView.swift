import SwiftUI

private struct NewScheduleKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}
extension EnvironmentValues {
    var schedulePrompt: (String) -> Void {
        get { self[NewScheduleKey.self] }
        set { self[NewScheduleKey.self] = newValue }
    }
}

struct ScheduleBadge: View {
    @ObservedObject var book: ScheduleBook
    var body: some View {
        if book.unread > 0 {
            Text("\(book.unread)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .padding(.horizontal, 6).frame(minWidth: 19, minHeight: 18)
                .background(Color.primary.opacity(0.09), in: Capsule())
                .accessibilityLabel("\(book.unread) unread results")
        } else if book.issue != nil {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.orange).accessibilityLabel("Schedule needs attention")
        }
    }
}

struct ScheduleView: View {
    enum Tab: String, CaseIterable { case tasks = "Tasks", results = "Results", inbox = "Inbox" }
    struct Edit: Identifiable {
        let task: ScheduledPrompt
        let existing: Bool
        var id: UUID { task.id }
    }
    @ObservedObject var model: ChatViewModel
    @ObservedObject var book: ScheduleBook
    @Binding var seed: String?
    @Binding var searchTarget: ScheduleLookupTarget?
    let back: () -> Void
    let settings: () -> Void
    @State private var tab = Tab.tasks
    @State private var editing: Edit?
    @State private var deleting: ScheduledPrompt?
    @State private var reading: UUID?
    @State private var filter = ""
    @State private var showingNotifications = false
    @State private var showingQueueControl = false

    init(model: ChatViewModel, book: ScheduleBook, seed: Binding<String?>,
         searchTarget: Binding<ScheduleLookupTarget?> = .constant(nil),
         back: @escaping () -> Void, settings: @escaping () -> Void) {
        self.model = model; self.book = book; _seed = seed; _searchTarget = searchTarget
        self.back = back; self.settings = settings
    }

    private var connected: Bool { model.endpoint != nil && !model.models.isEmpty }
    private var blocked: Bool { book.loadFailed || book.needsFlush }
    private var rows: [ScheduledPrompt] {
        book.tasks.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter)
            || $0.prompt.localizedCaseInsensitiveContains(filter) }.sorted { a, b in
            if a.paused != b.paused { return b.paused }
            return (a.nextFire ?? .distantFuture) < (b.nextFire ?? .distantFuture)
        }
    }

    var body: some View {
        Group {
            if let id = reading, let result = book.runs.first(where: { $0.id == id }) {
                ScheduleResultView(model: model, book: book, run: result, back: { reading = nil })
                    .id(id)
            } else {
                overview
            }
        }
        .sheet(isPresented: $showingQueueControl) { ScheduleQueueControlView(book: book, model: model) }
        .sheet(isPresented: $showingNotifications) { ScheduleNotificationsView(notifications: book.notifications) }
        .sheet(item: $editing) { editor in
            ScheduleEditor(model: model, book: book, task: editor.task, editing: editor.existing)
        }
        .confirmationDialog("Delete this task and its saved results?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { task in
            Button("Delete task", role: .destructive) { book.delete(task.id) }
            Button("Cancel", role: .cancel) {}
        } message: { task in Text(verbatim: task.title) }
        .onChange(of: tab) { _ in filter = "" }
        .onAppear { useSeed(); openSearchTarget() }
        .onChange(of: searchTarget) { _ in openSearchTarget() }
        .onChange(of: seed) { _ in useSeed() }
        .onChange(of: model.resetEpoch) { _ in reading = nil; editing = nil; deleting = nil; filter = "" }
    }

    private func openSearchTarget() {
        guard let target = searchTarget else { return }
        searchTarget = nil
        switch target {
        case .result(let id):
            if book.runs.contains(where: { $0.id == id }) { tab = .results; show(id) }
        case .task(let id):
            if let task = book.tasks.first(where: { $0.id == id }) {
                tab = .tasks; reading = nil; editing = Edit(task: task, existing: true)
            }
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            HStack {
                BackToChat(action: back).foregroundStyle(Color.readableSecondary)
                Spacer()
                if let active = book.active {
                    Button { show(active.id) } label: {
                        HStack { ProgressView().controlSize(.small); Text(verbatim: active.title).lineLimit(1) }
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                }
            }.frame(height: 52).padding(.horizontal, 16)
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text("Schedule").font(.system(size: 28, weight: .semibold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { showingQueueControl = true } label: {
                        Image(systemName: book.archive.hold == nil ? "clock" : "pause.circle.fill")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(book.archive.hold == nil ? Color.readableSecondary : Color.orange)
                            .frame(width: 23, height: 23)
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                        .help("Schedule control").accessibilityLabel("Schedule control")
                    Button { showingNotifications = true } label: {
                        Image(systemName: "bell").font(.system(size: 15, weight: .medium)).frame(width: 23, height: 23)
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                        .help("Schedule notifications").accessibilityLabel("Schedule notifications")
                    Button { create() } label: { Label("New task", systemImage: "plus") }
                        .buttonStyle(ActionStyle(.primary)).disabled(blocked || !connected)
                }
                HStack(spacing: 14) {
                    WorkspaceTabs(options: Tab.allCases, selection: $tab, title: { choice in
                        choice == .inbox && book.unread > 0 ? "Inbox · \(book.unread)" : choice.rawValue
                    }).frame(maxWidth: 284)
                    Spacer(minLength: 0)
                    if !(tab == .tasks ? book.tasks.isEmpty : book.runs.isEmpty) {
                        HStack(spacing: 7) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Color.readableSecondary)
                            TextField(tab == .tasks ? "Search tasks" : "Search results", text: $filter)
                            if !filter.isEmpty {
                                Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).accessibilityLabel("Clear search")
                            }
                        }.workspaceField().frame(maxWidth: 230)
                    }
                }
                if let hold = book.archive.hold {
                    HStack(spacing: 8) {
                        Image(systemName: "pause.circle.fill").foregroundStyle(Color.orange)
                        Text(hold.until.map { "Automatic runs paused until " + $0.formatted(date: .abbreviated, time: .shortened) }
                             ?? "Automatic runs paused until resumed")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Review") { showingQueueControl = true }.buttonStyle(ActionStyle(compact: true))
                    }
                }
                if let issue = book.issue {
                    HStack {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.orange)
                        Text(issue).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button(blocked ? "Retry" : "Dismiss") { book.retryStorage() }
                            .buttonStyle(ActionStyle(compact: true))
                    }.font(.callout)
                }
                if !connected && !book.loadFailed {
                    HStack(spacing: 10) {
                        Text("Connect a local model to schedule tasks.").fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Settings", action: settings).buttonStyle(ActionStyle(compact: true))
                    }.font(.callout)
                }
            }.padding(.horizontal, 26).padding(.top, 9).padding(.bottom, 14)
            ScrollView {
                if !book.loadFailed {
                    if tab == .tasks { taskList }
                    else {
                        if tab == .inbox { attention }
                        results
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 9) {
                Image(systemName: "desktopcomputer")
                Text("Runs while Chipmunk is open and your Mac is awake. Missed runs catch up once per task.")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }.font(.caption).foregroundStyle(Color.readableSecondary).padding(.horizontal, 25).padding(.vertical, 13)
        }
    }

    @ViewBuilder private var taskList: some View {
        if book.tasks.isEmpty {
            VStack(alignment: .leading, spacing: 11) {
                Text("Set up your personal tasks").font(.headline)
                Text("Start with a goal, choose any source and timing, then review before enabling. Results stay on this Mac.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                if !model.artifacts.items.isEmpty {
                    Button {
                        var task = book.draft(model: model, prompt: "Summarize the new blockers with evidence and suggest a next step.",
                                              title: "Release blockers")
                        task.cadence = .weekdays
                        // Choosing an example is not consent to expose any artifact.
                        task.scope = ScheduleScope(rule: .blockers)
                        editing = Edit(task: task, existing: false)
                    } label: {
                        Label("Set up a blocker watch", systemImage: "doc.text.magnifyingglass")
                    }.buttonStyle(ActionStyle()).disabled(!connected || blocked)
                }
                template("Morning practice", "sun.max", "Weekdays", .orange, .weekdays,
                         "Give me one linear algebra problem to solve. Include a hint, then put the worked solution in a separate section.")
                template("Code challenge", "chevron.left.forwardslash.chevron.right", "Daily", .indigo, .daily,
                         "Create a small debugging challenge in Swift. Give me a function with a subtle logic error, two example inputs and a failing test. Put the solution at the end.")
                template("Weekly reflection", "text.book.closed", "Weekly", .teal, .weekly,
                         "Give me three short reflection questions for the week. Help me decide what to finish, what to stop and what to do first next week.")
            }.padding(.horizontal, 26).padding(.vertical, 8)
        } else if rows.isEmpty {
            empty("No matching tasks")
        } else {
            let queue = book.queue(using: model).map(\.id)
            LazyVStack(spacing: 11) {
                ForEach(rows) { task in
                    ScheduleTaskRow(model: model, book: book, task: task, queue: queue, edit: {
                        editing = Edit(task: task, existing: true)
                    }, duplicate: {
                        editing = Edit(task: task.duplicate(at: Date()), existing: false)
                    }, remove: { deleting = task }, show: show)
                }
            }.padding(.horizontal, 26).padding(.vertical, 4).padding(.bottom, 14)
        }
    }

    private func template(_ title: String, _ symbol: String, _ detail: String, _ color: Color,
                          _ cadence: ScheduledPrompt.Cadence, _ prompt: String) -> some View {
        Button { create(title: title, prompt: prompt, cadence: cadence) } label: {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(color)
                    .frame(width: 39, height: 39).background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(prompt).lineLimit(1).foregroundStyle(Color.readableSecondary).font(.callout)
                }
                Spacer(minLength: 4)
                Text(detail).font(.callout).foregroundStyle(Color.readableSecondary).fixedSize()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
            }
            .padding(14).background(Color.primary.opacity(0.028), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.07)))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 16)).disabled(!connected || blocked)
        .help(prompt)
    }

    @ViewBuilder private var attention: some View {
        let waiting = rows.filter { !$0.paused && $0.nextFire != nil && book.unavailable($0, model: model) != nil }
        ForEach(waiting) { task in
            HStack {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Color.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: task.title).font(.headline)
                    Text(book.unavailable(task, model: model) ?? "").foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                Button("Edit") { editing = Edit(task: task, existing: true) }.buttonStyle(ActionStyle(compact: true))
            }.padding(14).background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 13))
                .padding(.horizontal, 26).padding(.bottom, 10)
        }
    }

    @ViewBuilder private var results: some View {
        let matches = book.runs.filter { (tab != .inbox || $0.unread) && (filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter)
            || $0.output.localizedCaseInsensitiveContains(filter)) }
        if matches.isEmpty {
            empty(tab == .inbox ? "No unread results" : book.runs.isEmpty ? "Results will appear after the first run." : "No matching results")
        } else {
            LazyVStack(spacing: 9) {
                HStack {
                    Text(tab == .inbox ? "Unread results" : "Latest 60 runs").font(.caption).foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if book.unread > 0 {
                        Button("Mark all as read") { book.markRead() }.buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                }
                ForEach(matches) { run in
                    Button { show(run.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: run.state.icon).font(.system(size: 17))
                                .foregroundStyle(run.state == .complete ? Color.green : Color.warmAccent)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(verbatim: run.title).font(.headline).lineLimit(1)
                                    if run.unread { Circle().fill(Color.accentColor).frame(width: 7, height: 7).accessibilityLabel("Unread") }
                                    Spacer()
                                    Text(run.started.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize()
                                }
                                Text(verbatim: run.problem ?? (run.state == .running ? "Running…" : run.output))
                                    .font(.callout).lineLimit(2).multilineTextAlignment(.leading).foregroundStyle(Color.readableSecondary)
                            }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.readableSecondary)
                        }.padding(14).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(WorkspaceButtonStyle(radius: 14))
                }
            }.padding(.horizontal, 26).padding(.bottom, 15)
        }
    }

    private func empty(_ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "tray").font(.system(size: 30, weight: .light))
            Text(text)
        }.foregroundStyle(Color.readableSecondary).frame(maxWidth: .infinity).padding(.top, 64)
    }

    private func show(_ id: UUID) {
        reading = id
        book.markRead(id)
    }

    private func create(title: String = "", prompt: String = "", cadence: ScheduledPrompt.Cadence = .once) {
        var task = book.draft(model: model, prompt: prompt, title: title)
        task.cadence = cadence
        editing = Edit(task: task, existing: false)
        tab = .tasks
        filter = ""
    }

    private func useSeed() {
        guard let seed, !blocked else { return }
        self.seed = nil
        create(prompt: seed)
    }
}
