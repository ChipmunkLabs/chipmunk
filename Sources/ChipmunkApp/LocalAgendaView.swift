import AppKit
import SwiftUI

/// Native EventKit is separate from remotely connected plugin accounts.
struct LocalAgendaView: View {
    @ObservedObject var model: ChatViewModel
    let fromTeam: Bool
    @StateObject private var registry: LocalAgendaRegistry
    @ObservedObject private var journal: LocalAgendaWriteJournal
    @Environment(\.dismiss) private var dismiss
    @State private var kind: LocalAgendaKind = .reminders
    @State private var destinationID = ""
    @State private var queryStart = Date.now
    @State private var queryEnd = Date.now.addingTimeInterval(7 * 86400)
    @State private var title = ""
    @State private var createStart = Date.now.addingTimeInterval(3600)
    @State private var createEnd = Date.now.addingTimeInterval(7200)
    @State private var selected = Set<UUID>()
    @State private var problem: String?
    @State private var notice: String?
    @State private var task: Task<Void, Never>?
    private struct CreationOrigin {
        let planID: UUID
        let chatID: String?
        let resetEpoch: Int
        let reviewEpoch: UInt64
    }
    @State private var creationOrigin: CreationOrigin?
    @State private var confirmed: LocalAgendaCreatePlan?
    @State private var scheduleDraft: ScheduledPrompt?

    init(model: ChatViewModel, fromTeam: Bool) {
        self.model = model; self.fromTeam = fromTeam
        let receipts = model.plugins.localAgendaJournal
        _journal = ObservedObject(wrappedValue: receipts)
        _registry = StateObject(wrappedValue: LocalAgendaRegistry(journal: receipts, allowCreate: model.plugins.allowProviderWrites))
    }

    private var scope: CustomMCPScope? {
        guard !model.resetting else { return nil }
        return CustomMCPScope.current(projects: model.projects, chatID: model.current?.id)
    }
    private var destination: LocalAgendaDestination? {
        registry.destinations[kind]?.first { $0.id == destinationID }
    }
    private var busy: Bool { task != nil || registry.operation != nil }
    private var origin: CustomMCPResultOrigin? { fromTeam ? nil : .chat(model.current?.id) }
    private var currentRange: LocalAgendaRange? { try? LocalAgendaRange(start: queryStart, end: queryEnd) }
    private var localModelReady: Bool {
        model.endpoint != nil && model.models.contains(where: { $0.name == model.selectedModel })
            && !model.changingProvider && !model.discoveringModels && !model.isGenerating && !model.resetting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "calendar.badge.checkmark", title: "Calendar and Reminders",
                         detail: "Apple EventKit on this Mac · selected calendars and lists only")
            Text("Apple requires full Calendar or Reminders authorization to read their items. Chipmunk requests it only when you press Connect. You can review a bounded date range and create a single reviewed item; no edits, deletions, invitations or automatic actions.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Label("Your selected Calendar or Reminders account may sync new items to other devices or a shared list. Selecting or reviewing data here never sends it to a model.", systemImage: "lock.shield")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if scope == nil {
                Label("Unavailable in a local-only or invalid project because calendar accounts may sync externally.", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
            if !registry.creationAllowed {
                Label("Create requires a persistent local library to retain a durable receipt. Selected reads remain available.", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let issue = journal.issue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let plan = registry.draftReview {
                        draftHandoffCard(plan)
                    } else if let plan = registry.scheduleReview {
                        scheduleHandoffCard(plan)
                    } else if let plan = registry.preview, creationOriginCurrent(plan) {
                        reviewCard(plan)
                    } else if let plan = confirmed, creationOriginCurrent(plan), registry.outcomeID == plan.id, let outcome = registry.outcome {
                        outcomeCard(plan, outcome: outcome)
                    } else {
                        connectionCard
                        if let destination {
                            queryCard(destination)
                            createCard(destination)
                        }
                        if let scope { LocalAgendaReceiptPanel(journal: journal, scope: scope, scopeIsCurrent: { self.scope == $0 }) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 280, maxHeight: 480)
            if let problem { Text(problem).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let notice { Text(notice).font(.caption).foregroundStyle(Color.readableSecondary) }
            Divider()
            HStack {
                if registry.operation == .connecting || registry.operation == .querying {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { task?.cancel(); registry.invalidateSelection() }.buttonStyle(ActionStyle(.quiet))
                } else if registry.operation == .creating {
                    ProgressView().controlSize(.small)
                    Text("Saving the reviewed item…").foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                Button("Close") { task?.cancel(); registry.invalidateSelection(); dismiss() }
                    .buttonStyle(ActionStyle(.primary)).disabled(registry.operation == .creating)
            }
        }
        .padding(24).frame(width: 640)
        .interactiveDismissDisabled(registry.operation == .creating)
        .sheet(item: $scheduleDraft) { draft in
            ScheduleEditor(model: model, book: model.schedule, task: draft, editing: false)
        }
        .onChange(of: model.resetting) { if $0 { clearForReset() } }
        .onChange(of: model.resetEpoch) { _ in clearForReset() }
        .onChange(of: scope) { _ in changeScope() }
        .onChange(of: model.current?.id) { _ in changeScope() }
        .onChange(of: model.pluginReviewEpoch) { _ in changeScope() }
        .onDisappear { if registry.operation != .creating { task?.cancel(); registry.invalidateSelection() } }
    }

    private func changeScope() {
        if registry.operation != .creating { task?.cancel() }
        registry.invalidateSelection()
        selected = []; scheduleDraft = nil; confirmed = nil; creationOrigin = nil; title = ""
        problem = "The conversation or project changed. Select a destination and review again."
    }

    private func clearForReset() {
        let wasCreating = registry.operation == .creating
        registry.resetSession()
        task?.cancel()
        destinationID = ""; selected = []; title = ""; confirmed = nil; creationOrigin = nil; scheduleDraft = nil
        problem = nil
        notice = wasCreating ? "Calendar connection cleared. If an approved save was already dispatched, verify its outcome in Apple’s app before retrying." : nil
    }

    private func authorized(_ expected: CustomMCPScope, chatID: String?, resetEpoch: Int, reviewEpoch: UInt64) -> Bool {
        !model.resetting && model.resetEpoch == resetEpoch && model.pluginReviewEpoch == reviewEpoch
            && scope == expected && model.current?.id == chatID
    }

    private func creationOriginCurrent(_ plan: LocalAgendaCreatePlan) -> Bool {
        guard let origin = creationOrigin, origin.planID == plan.id else { return false }
        return authorized(plan.scope, chatID: origin.chatID, resetEpoch: origin.resetEpoch, reviewEpoch: origin.reviewEpoch)
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Apple app", selection: Binding(get: { kind }, set: {
                kind = $0; destinationID = ""; registry.invalidateSelection(); selected = []
                problem = nil; notice = nil
            })) {
                ForEach(LocalAgendaKind.allCases) { value in Label(value.title, systemImage: value.icon).tag(value) }
            }.pickerStyle(.segmented).disabled(busy)
            if let values = registry.destinations[kind] {
                Text("Choose one \(kind.destinationTitle)").font(.headline)
                Picker(kind.destinationTitle.capitalized, selection: Binding(get: { destinationID }, set: {
                    destinationID = $0; registry.invalidateSelection(); selected = []; problem = nil; notice = nil
                })) {
                    Text("Select…").tag("")
                    ForEach(values) { value in
                        Text(verbatim: value.title + " · " + value.sourceTitle + (value.writable ? "" : " · Read-only")).tag(value.id)
                    }
                }.disabled(busy || scope == nil)
                HStack {
                    Button("Refresh destinations") { connect() }.buttonStyle(ActionStyle(.secondary)).disabled(busy || scope == nil)
                    Button("Forget this connection") {
                        registry.forget(kind); destinationID = ""; selected = []; problem = nil
                    }.buttonStyle(ActionStyle(.quiet)).disabled(busy)
                }
                Text("Forgetting clears this panel’s connection and results. To revoke Apple’s OS permission, use System Settings → Privacy & Security.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                if values.isEmpty { Text("No authorized destinations are available.").foregroundStyle(Color.readableSecondary) }
            } else {
                Button("Connect \(kind.title)…") { connect() }.buttonStyle(ActionStyle(.primary)).disabled(busy || scope == nil)
                Text("The macOS permission request covers \(kind.title) only. No calendar events or reminders are fetched on connect.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
        }
    }

    private func connect() {
        guard let scope, !busy else { return }
        let selectedKind = kind, chatID = model.current?.id, resetEpoch = model.resetEpoch, reviewEpoch = model.pluginReviewEpoch
        destinationID = ""; selected = []; problem = nil; notice = nil
        task = Task {
            defer { task = nil }
            do {
                try await registry.connect(selectedKind, allowed: { authorized(scope, chatID: chatID, resetEpoch: resetEpoch, reviewEpoch: reviewEpoch) })
                if !Task.isCancelled { notice = "Choose an exact \(selectedKind.destinationTitle) before querying or creating." }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func queryCard(_ destination: LocalAgendaDestination) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            Text(kind == .calendar ? "Review calendar events" : "Review incomplete reminders due in range").font(.headline)
            Text(kind == .calendar ? "Events overlapping the selected range. No notes, attendees or locations." : "Only incomplete items with a due date in the selected range. No notes or undated items.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            DatePicker("From", selection: $queryStart, displayedComponents: [.date, .hourAndMinute]).disabled(busy)
            DatePicker("Before", selection: $queryEnd, displayedComponents: [.date, .hourAndMinute]).disabled(busy)
            Button("Query selected \(kind.destinationTitle)…") { query(destination) }.buttonStyle(ActionStyle(.secondary))
                .disabled(busy || scope == nil)
            if let result = registry.result, registry.resultDestination == destination, registry.resultScope == scope {
                Text("\(result.items.count) items" + (result.truncated ? " · First 100 shown" : "")).font(.headline)
                if result.items.isEmpty { Text("No matching items.").foregroundStyle(Color.readableSecondary) }
                ForEach(result.items) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Toggle("", isOn: Binding(get: { selected.contains(item.id) }, set: {
                            if $0 { selected.insert(item.id) } else { selected.remove(item.id) }
                        })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Select \(item.title)")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.title).fontWeight(.medium)
                            Text(verbatim: item.summary.dropFirst(item.title.count + 3).description)
                                .font(.caption).foregroundStyle(Color.readableSecondary)
                        }
                        Spacer()
                    }.padding(8).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                }
                Button("Copy selected as quoted text") {
                    do {
                        guard let scope else { throw LocalAgendaIssue.stale }
                        let quoted = try registry.quotedSelection(selected, scope: scope)
                        NSPasteboard.general.clearContents()
                        guard NSPasteboard.general.setString(quoted, forType: .string) else { throw LocalAgendaIssue.unavailable }
                        notice = "Copied locally. Nothing was sent."; problem = nil
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(ActionStyle(.quiet)).disabled(selected.isEmpty || busy || scope == nil)
                if !fromTeam {
                    Button("Review selected items for chat draft…") {
                        do {
                            guard let origin, let scope, let range = currentRange else { throw LocalAgendaIssue.stale }
                            _ = try registry.reviewDraft(selected, origin: origin, scope: scope, destination: destination,
                                                         range: range, draft: model.draftPrompt)
                            problem = nil; notice = nil
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary))
                        .disabled(selected.isEmpty || busy || scope == nil || model.isGenerating || model.resetting)
                    let selectedItem = result.items.first { selected.contains($0.id) }
                    let canTime = selected.count == 1 && selectedItem.flatMap {
                        LocalAgendaScheduleIntent.timing(for: $0, zoneID: TimeZone.current.identifier)
                    } != nil
                    Button("Prepare local scheduled-task draft…") {
                        do {
                            guard let origin, let scope, let range = currentRange, let item = selectedItem,
                                  selected.count == 1, let endpoint = model.endpoint, localModelReady else { throw LocalAgendaIssue.stale }
                            _ = try registry.reviewScheduleIntent(item.id, origin: origin, scope: scope,
                                                                 destination: destination, range: range,
                                                                 modelID: model.selectedModel, endpoint: endpoint.url.absoluteString)
                            problem = nil; notice = nil
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary))
                        .disabled(!canTime || !localModelReady || busy || scope == nil)
                    Text("Scheduled-task handoff needs one future timed item and a ready local model. No task is saved or run here.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
            }
        }
        .onChange(of: queryStart) { _ in registry.invalidateSelection(); selected = [] }
        .onChange(of: queryEnd) { _ in registry.invalidateSelection(); selected = [] }
    }

    private func query(_ destination: LocalAgendaDestination) {
        guard let scope, !busy else { return }
        let range: LocalAgendaRange
        do { range = try LocalAgendaRange(start: queryStart, end: queryEnd) }
        catch { problem = error.localizedDescription; return }
        let chatID = model.current?.id, queryOrigin = origin, resetEpoch = model.resetEpoch, reviewEpoch = model.pluginReviewEpoch
        selected = []; problem = nil; notice = nil
        task = Task {
            defer { task = nil }
            do { try await registry.query(destination, range: range, scope: scope, origin: queryOrigin,
                                          allowed: { authorized($0, chatID: chatID, resetEpoch: resetEpoch, reviewEpoch: reviewEpoch) }) }
            catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func disclosureDetails(_ destination: LocalAgendaDestination, range: LocalAgendaRange) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent("Queried " + destination.kind.destinationTitle, value: destination.title)
            LabeledContent("Source (shown locally only)", value: destination.sourceTitle)
            LabeledContent("Range begins", value: date(range.start, zone: TimeZone.current.identifier))
            LabeledContent("Range ends", value: date(range.end, zone: TimeZone.current.identifier))
        }.font(.callout)
    }

    private func draftHandoffCard(_ plan: LocalAgendaDraftPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review exact chat draft addition").font(.headline)
            disclosureDetails(plan.destination, range: plan.range)
            Text("Destination: the original regular chat draft. Only the selected titles and displayed times are included as quoted text. Calendar/list and account names, IDs, notes, locations and attendees are not included.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
            Text(verbatim: plan.addition).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            Label("This only changes your draft. If you later send it to a model, the text may be included. Cloud requests still require a separate normal exact-content review and approval.", systemImage: "lock.shield")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Back to selection") { registry.discardDraft(plan.id) }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Add to draft (do not send)") {
                    do {
                        guard let destination, let range = currentRange, origin == plan.origin else { throw LocalAgendaIssue.stale }
                        try model.insertLocalAgendaDraft(plan.id, registry: registry, destination: destination, range: range)
                        dismiss()
                    } catch {
                        problem = error.localizedDescription; registry.discardDraft(plan.id)
                    }
                }.buttonStyle(ActionStyle(.primary))
                    .disabled(busy || model.isGenerating || model.resetting || origin != plan.origin || scope != plan.scope ||
                              destination != plan.destination || currentRange != plan.range || model.draftPrompt != plan.originalDraft)
            }
        }
    }

    private func scheduleHandoffCard(_ plan: LocalAgendaScheduleIntent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review local scheduled-task draft").font(.headline)
            disclosureDetails(plan.destination, range: plan.range)
            LabeledContent("Selected item (shown locally)", value: plan.item.summary)
            LabeledContent("Prefill one time, to the minute", value: date(plan.start, zone: plan.zoneID))
            LabeledContent("Local model", value: plan.modelID)
            LabeledContent("Route", value: plan.endpoint)
            Label("Unsaved · paused · no source permissions", systemImage: "pause.circle").foregroundStyle(Color.readableSecondary)
            Toggle("Include the selected title and time as quoted prompt data", isOn: Binding(get: { plan.includeSummary }, set: { include in
                do {
                    guard let origin, let scope, let destination, let range = currentRange,
                          model.endpoint?.url.absoluteString == plan.endpoint, model.selectedModel == plan.modelID else {
                        throw LocalAgendaIssue.stale
                    }
                    _ = try registry.reviewScheduleIntent(plan.item.id, origin: origin, scope: scope,
                        destination: destination, range: range, modelID: plan.modelID, endpoint: plan.endpoint,
                        includeSummary: include, zoneID: plan.zoneID)
                    problem = nil
                } catch { problem = error.localizedDescription; registry.discardScheduleIntent(plan.id) }
            })).toggleStyle(.checkbox)
            if plan.includeSummary {
                Text(verbatim: plan.prompt).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("Timing-only handoff: no item title or prompt text is carried. Enter your own goal in the editor.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            Text("Opening the editor does not save, enable or run a task. If you later save it, the separate schedule review controls its operation. The new task has no Calendar or Reminders access.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
            HStack {
                Button("Back to selection") { registry.discardScheduleIntent(plan.id) }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Open paused draft editor…") {
                    do {
                        guard let destination, let range = currentRange, origin == plan.origin else { throw LocalAgendaIssue.stale }
                        scheduleDraft = try model.agendaScheduleDraft(plan.id, registry: registry, destination: destination, range: range)
                        notice = "Opened an unsaved, paused task draft. No task has been created."; problem = nil
                    } catch { problem = error.localizedDescription; registry.discardScheduleIntent(plan.id) }
                }.buttonStyle(ActionStyle(.primary))
                    .disabled(busy || !localModelReady || origin != plan.origin || scope != plan.scope ||
                              destination != plan.destination || currentRange != plan.range ||
                              model.endpoint?.url.absoluteString != plan.endpoint || model.selectedModel != plan.modelID)
            }
        }
    }

    private func createCard(_ destination: LocalAgendaDestination) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            Text("Create one \(kind.itemTitle)").font(.headline)
            if !destination.writable {
                Text("This destination is read-only. Choose a writable \(kind.destinationTitle) to create an item.")
                    .font(.callout).foregroundStyle(.orange)
            } else {
                TextField(kind.itemTitle.capitalized + " title", text: $title).workspaceField()
                DatePicker(kind == .calendar ? "Starts" : "Due", selection: $createStart, displayedComponents: [.date, .hourAndMinute])
                if kind == .calendar {
                    DatePicker("Ends", selection: $createEnd, displayedComponents: [.date, .hourAndMinute])
                }
                Button("Review exact \(kind.itemTitle)…") {
                    do {
                        guard let scope else { throw LocalAgendaIssue.stale }
                        let plan = try registry.reviewCreate(destination: destination, scope: scope, title: title,
                                                           start: createStart, end: kind == .calendar ? createEnd : nil)
                        creationOrigin = .init(planID: plan.id, chatID: model.current?.id,
                                               resetEpoch: model.resetEpoch, reviewEpoch: model.pluginReviewEpoch)
                        problem = nil; notice = nil
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.disabled(busy || scope == nil || !registry.creationAllowed || !journal.available)
    }

    private func planDetails(_ plan: LocalAgendaCreatePlan) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            LabeledContent(plan.destination.kind.destinationTitle.capitalized, value: plan.destination.title)
            LabeledContent("Source", value: plan.destination.sourceTitle)
            LabeledContent("Title", value: plan.title)
            LabeledContent(plan.destination.kind == .calendar ? "Starts" : "Due", value: date(plan.start, zone: plan.timeZoneID))
            Text(verbatim: plan.exactTimestamp(plan.start)).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary).textSelection(.enabled)
            if let end = plan.end {
                LabeledContent("Ends", value: date(end, zone: plan.timeZoneID))
                Text(verbatim: plan.exactTimestamp(end)).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary).textSelection(.enabled)
            }
            LabeledContent("Time zone", value: plan.timeZoneID)
        }
    }

    private func date(_ date: Date, zone: String) -> String {
        let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .medium
        formatter.timeZone = TimeZone(identifier: zone)
        return formatter.string(from: date)
    }

    private func reviewCard(_ plan: LocalAgendaCreatePlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review one new \(plan.destination.kind.itemTitle)").font(.headline)
            planDetails(plan)
            Label("This creates a single item in the exact selected account. It may sync to other devices or shared calendars/lists. There are no attendees, invitations, custom alarms, edits or deletes. OS account defaults and due-date notifications may still apply. Repeated daylight-saving reminder minutes are not representable and must be changed. Chipmunk reads back only the exact newly saved local identifier; external sync is not independently verified.", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Edit") { registry.discard(plan.id); creationOrigin = nil }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Approve and create once") {
                    guard !busy, creationOriginCurrent(plan), let review = creationOrigin else { return }
                    let chatID = review.chatID, resetEpoch = review.resetEpoch, reviewEpoch = review.reviewEpoch
                    confirmed = plan; problem = nil
                    task = Task {
                        defer { task = nil }
                        let outcome = await registry.confirm(plan.id, allowed: { authorized($0, chatID: chatID, resetEpoch: resetEpoch, reviewEpoch: reviewEpoch) })
                        if authorized(plan.scope, chatID: chatID, resetEpoch: resetEpoch, reviewEpoch: reviewEpoch), !Task.isCancelled,
                           registry.outcomeID != plan.id, case .notSent(let text) = outcome { problem = text }
                    }
                }.buttonStyle(ActionStyle(.primary)).disabled(busy || scope != plan.scope || !creationOriginCurrent(plan) || !registry.creationAllowed || !journal.available)
            }
        }
    }

    private func outcomeCard(_ plan: LocalAgendaCreatePlan, outcome: LocalAgendaCreateOutcome) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            switch outcome {
            case .created:
                Label("Apple saved and locally verified the new \(plan.destination.kind.itemTitle)", systemImage: "checkmark.circle.fill").font(.headline)
                    .foregroundStyle(.green)
            case .notSent(let explanation):
                Label("Not created", systemImage: "info.circle").font(.headline)
                Text(explanation).foregroundStyle(Color.readableSecondary)
            case .uncertain:
                Label("Creation outcome uncertain", systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(.orange)
                Text("Check the selected Calendar or Reminders list before retrying. Chipmunk will not retry automatically.")
                    .foregroundStyle(Color.readableSecondary)
            }
            planDetails(plan)
            Button("Return to Calendar and Reminders") { confirmed = nil; creationOrigin = nil; title = ""; problem = nil; notice = nil }
                .buttonStyle(ActionStyle(.secondary))
        }
    }
}


private struct LocalAgendaReceiptPanel: View {
    @ObservedObject var journal: LocalAgendaWriteJournal
    let scope: CustomMCPScope
    let scopeIsCurrent: (CustomMCPScope) -> Bool
    @State private var clearingScope: CustomMCPScope?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Local creation receipts").font(.headline)
                Spacer()
                Button("Reload (no retry)") { journal.reload() }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(journal.busy)
            }
            Text("Only creation kind, local scope, timestamps and outcome are retained. No calendar/list names, item IDs, titles, scheduled dates or account data are stored. The latest 100 receipts are kept across this local library.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            let entries = journal.entries(scope: scope)
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
            if entries.isEmpty {
                Text("No creation receipts in this scope.").font(.caption).foregroundStyle(Color.readableSecondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(entries) { entry in
                            HStack {
                                Label(entry.kind == .calendar ? "Calendar event" : "Reminder", systemImage: entry.kind.icon)
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text(entry.state == .verified ? "Locally verified" : entry.state.label)
                                    .font(.caption).foregroundStyle(entry.state == .uncertain ? Color.orange : Color.readableSecondary)
                            }
                            Text("Approved " + entry.approvedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2).foregroundStyle(Color.readableSecondary)
                            if entry.state == .uncertain { Text("Check Apple's app before repeating.").font(.caption2).foregroundStyle(.orange) }
                            Divider()
                        }
                    }
                }.frame(maxHeight: 170)
                Button("Clear this scope's receipts…") { clearingScope = scope }
                    .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!journal.available || !scopeIsCurrent(scope))
            }
        }.padding(11).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .onChange(of: scope) { _ in clearingScope = nil }
            .confirmationDialog("Clear local agenda receipt metadata?", isPresented: Binding(get: { clearingScope != nil }, set: { if !$0 { clearingScope = nil } }), titleVisibility: .visible) {
                Button("Clear current scope", role: .destructive) {
                    defer { clearingScope = nil }
                    guard let expected = clearingScope, expected == scope, scopeIsCurrent(expected) else { error = LocalAgendaIssue.stale.localizedDescription; return }
                    do { try journal.clear(scope: expected); error = nil } catch { self.error = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) { clearingScope = nil }
            } message: { Text("This forgets local receipt metadata only. It does not delete an Apple Calendar event or Reminder, or resolve an uncertain save.") }
    }
}
