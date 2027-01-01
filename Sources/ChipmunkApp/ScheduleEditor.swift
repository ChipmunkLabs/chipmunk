import SwiftUI

struct ScheduleEditor: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var book: ScheduleBook
    let original: ScheduledPrompt?
    @State private var task: ScheduledPrompt
    @State private var options = false
    @State private var guided: Bool
    @State private var step = ScheduleSetup.Step.goal
    @State private var reviewed = false
    @State private var pendingTemplate: ScheduleSetup.Template?
    @State private var replacingTemplate = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var titleFocused: Bool

    init(model: ChatViewModel, book: ScheduleBook, task: ScheduledPrompt, editing: Bool) {
        self.model = model
        self.book = book
        original = editing ? task : nil
        _task = State(initialValue: task)
        _guided = State(initialValue: !editing)
    }

    private var zones: [String] {
        var seen = Set<String>()
        return ([TimeZone.current.identifier, "UTC", task.zoneID] + TimeZone.knownTimeZoneIdentifiers.sorted())
            .filter { seen.insert($0).inserted }
    }

    private var sameServer: Bool { task.endpoint == model.endpoint?.url.absoluteString }
    private var models: [String] { model.models.map(\.name) }
    private var sourceTitle: String? {
        guard let id = task.scope?.artifactID else { return nil }
        return model.artifacts.items.first { $0.id == id }?.displayTitle
    }
    private var normalized: ScheduledPrompt {
        ScheduleSetup.preview(task, at: Date(), replacing: original)
    }
    private var canSave: Bool {
        task.valid && task.sourceIssue(in: model) == nil && normalized.nextFire != nil && sameServer && models.contains(task.modelID)
            && book.active?.taskID != task.id && !book.loadFailed && !book.needsFlush
            && !model.changingProvider && !model.resetting && !model.discoveringModels
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "calendar.badge.clock", title: original == nil ? "New task" : "Edit task",
                         detail: guided ? "Set up a personal task in four steps." : "Run a prompt on your Mac and save the reply in Results.")
            if original == nil {
                HStack {
                    if guided {
                        Text("Step \(step.rawValue + 1) of 4 · \(step.title)")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                    } else { Text("Advanced editor").font(.headline) }
                    Spacer()
                    Button(guided ? "Advanced editor" : "Guided setup") {
                        guided.toggle(); reviewed = false
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                }
                if guided { ProgressView(value: Double(step.rawValue + 1), total: 4).accessibilityLabel("Setup progress") }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if !guided || step == .goal { goalFields }
                    if !guided || step == .sources { sourceFields }
                    if !guided || step == .timing { dateFields }
                    if !guided || step == .review {
                        modelFields
                        if guided { reviewFields }
                    }
            if let issue = book.issue {
                Text(issue).font(.callout).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
            }
                }.padding(.trailing, 4)
            }.frame(height: guided ? 345 : 480)
            Divider()
            footer
        }
        .padding(23).frame(width: 500)
        .sheet(isPresented: $options) { ScheduleOptions(model: model, task: $task) }
        .confirmationDialog("Replace the draft goal and prompt?", isPresented: $replacingTemplate,
                            titleVisibility: .visible) {
            if let template = pendingTemplate {
                Button("Use \(template.title)") { template.apply(to: &task); pendingTemplate = nil }
            }
            Button("Cancel", role: .cancel) { pendingTemplate = nil }
        }
        .onChange(of: task) { _ in reviewed = false }
        .onChange(of: step) { _ in reviewed = false }
        .onAppear { titleFocused = task.title.isEmpty }
    }

    private var goalFields: some View {
        VStack(alignment: .leading, spacing: 11) {
            if guided {
                Text("What should Chipmunk help you with?").font(.callout).foregroundStyle(Color.readableSecondary)
                Menu {
                    ForEach(ScheduleSetup.Template.allCases, id: \.self) { template in
                        Button(template.title) { selectTemplate(template) }
                    }
                } label: { Label("Choose a starter template", systemImage: "sparkles") }
            }
            TextField("Task name", text: $task.title)
                .workspaceField(focused: titleFocused).focused($titleFocused)
                .onChange(of: task.title) { name in if name.count > 100 { task.title = String(name.prefix(100)) } }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Prompt").font(.headline)
                    Spacer()
                    if task.prompt.utf8.count > 32 * 1024 {
                        Text("Keep the prompt under 32 KB").foregroundStyle(Color.orange).font(.caption)
                    }
                }
                TextEditor(text: $task.prompt)
                    .scrollContentBackground(.hidden).font(.system(size: 14)).lineSpacing(3)
                    .frame(height: 73).padding(.vertical, 9).padding(.horizontal, 7)
                    .accessibilityLabel("Task prompt")
                    .overlay(alignment: .topLeading) {
                        if task.prompt.isEmpty {
                            Text("What should your local model do?").foregroundStyle(Color.readablePlaceholder)
                                .padding(.top, 9).padding(.leading, 12).allowsHitTesting(false)
                        }
                    }
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.1)))
            }

        }
    }

    private var sourceFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Source permissions & preferences").font(.headline)
            Text("By default the task uses only your prompt. Select one artifact or one project file if you want it to compare changes. No other project files, chats, or plugin access are granted.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                Button { options = true } label: {
                    HStack {
                        Image(systemName: "slider.horizontal.3")
                        Text(task.scope?.summary ?? ScheduleScope().summary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                if task.cadence == .once, task.scope?.sourceID != nil, task.baseline == nil {
                    Text("A single run saves a baseline. Choose a repeat interval to check for later changes.")
                        .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if let issue = task.sourceIssue(in: model) {
                    Text(issue).font(.callout).foregroundStyle(.orange)
                }
        }
    }

    private var dateFields: some View {
            VStack(alignment: .leading, spacing: 9) {
                CompactWorkspaceTabs(label: "Schedule frequency", options: ScheduledPrompt.Cadence.allCases, selection: $task.cadence, title: { $0.rawValue })
                HStack {
                    DatePicker(task.cadence == .once ? "Run on" : "Start on", selection: $task.start,
                               displayedComponents: [.date, .hourAndMinute])
                        .environment(\.timeZone, task.calendar.timeZone).datePickerStyle(.field)
                        .controlSize(.large)
                    Spacer(minLength: 0)
                    WorkspaceChoice(label: "Time zone", icon: "globe", values: zones,
                                    selection: Binding(get: { task.zoneID }, set: { task.selectZone($0) }),
                                    title: { $0.replacingOccurrences(of: "_", with: " ") },
                                    summary: { id in
                                        let zone = TimeZone(identifier: id)
                                        let name = zone?.abbreviation(for: task.start) ?? id
                                        return id == TimeZone.current.identifier ? "This Mac · \(name)" : name
                                    }, compact: true)
                        .frame(maxWidth: 200, alignment: .trailing)
                }
                timing
                Button { options = true } label: { Label(ScheduleSetup.quietSummary(task), systemImage: "moon") }
                    .buttonStyle(ActionStyle(.secondary, compact: true))
            }
        .padding(.bottom, 8)
    }

    private var modelFields: some View {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Local model").font(.headline)
                    Spacer()
                    if sameServer && !models.isEmpty {
                        WorkspaceChoice(label: "Task model", icon: "cpu", values: models,
                                        selection: $task.modelID, title: { $0.isEmpty ? "Choose a model" : $0 })
                            .frame(width: 275)
                    } else if let endpoint = model.endpoint, !sameServer {
                        Button("Use current server") {
                            task.endpoint = endpoint.url.absoluteString
                            task.modelID = model.selectedModel
                        }.buttonStyle(ActionStyle(compact: true))
                    }
                }
                if !sameServer, !task.endpoint.isEmpty {
                    Text("This task is pinned to \(task.endpoint). Switch it only if you trust the current local server.")
                        .foregroundStyle(Color.orange).font(.callout)
                } else if models.isEmpty || model.endpoint == nil {
                    Text("Connect a Local API in Settings before saving.").font(.callout).foregroundStyle(Color.orange)
                } else {
                    Text(verbatim: model.endpoint?.label ?? task.endpoint).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.readableSecondary)
                    if !models.contains(task.modelID) {
                        Text("Choose an available model.").font(.callout).foregroundStyle(Color.orange)
                    }
                }
            }
    }

    private var reviewFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Review before enabling").font(.headline)
            Text(verbatim: task.title).font(.headline)
            Text(verbatim: task.prompt).font(.callout).textSelection(.enabled)
            reviewRow("Source", ScheduleSetup.sourceSummary(task, artifactTitle: sourceTitle))
            reviewRow("Cadence", task.summary)
            reviewRow("Quiet hours", ScheduleSetup.quietSummary(task))
            reviewRow("Model", task.modelID)
            reviewRow("Model route", task.endpoint)
            if let fire = normalized.nextFire {
                reviewRow(task.paused ? "Next occurrence (paused)" : "Next occurrence", task.formatted(fire))
                if !task.paused && task.isQuiet(at: fire) {
                    Text("This occurrence falls within quiet hours. Automatic work is deferred until quiet hours end.")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                }
                if !task.paused, let eligible = ScheduleSetup.earliestEligible(task, nominal: fire), eligible != fire {
                    reviewRow("Earliest eligible time", task.formatted(eligible))
                }
                if let preference = task.scope?.includedPreference(at: ScheduleSetup.earliestEligible(task, nominal: fire) ?? fire) {
                    reviewRow("Preference included", preference)
                }
            } else { Text("Choose a future occurrence.").foregroundStyle(Color.orange).font(.callout) }
            if task.scope?.sourceID != nil {
                Text("First check saves a baseline; matching changes later produce results. Unchanged checks stay quiet.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            Text("Example result: a saved reply in Results; new results appear in Inbox. No external message is sent. Runs require the Mac awake and Chipmunk open.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("I reviewed these settings and permit this task to run as shown.", isOn: $reviewed)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reviewRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(Color.readableSecondary)
            Text(verbatim: value).font(.callout).textSelection(.enabled)
        }
    }

    private var footer: some View {
        HStack {
            if !guided || step == .review {
                Toggle("Paused", isOn: $task.paused).toggleStyle(.switch).controlSize(.small)
            }
            Button("Cancel") { dismiss() }.buttonStyle(ActionStyle(.quiet)).keyboardShortcut(.cancelAction)
            Spacer()
            if guided && step != .goal {
                Button("Back") { if let prev = ScheduleSetup.Step(rawValue: step.rawValue - 1) { step = prev } }
                    .buttonStyle(ActionStyle(.quiet))
            }
            if guided && step != .review {
                Button("Continue") { if let next = ScheduleSetup.Step(rawValue: step.rawValue + 1) { step = next } }
                    .buttonStyle(ActionStyle(.primary)).disabled(!canAdvance)
            } else {
                Button(original == nil ? "Create task" : "Save changes") {
                    if canSave && (!guided || reviewed) && book.save(task, replacing: original) { dismiss() }
                }.keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                    .disabled(!canSave || (guided && !reviewed))
            }
        }
    }

    private var canAdvance: Bool {
        switch step {
        case .goal: return ScheduleSetup.validGoal(task)
        case .sources: return task.scope?.valid != false && task.sourceIssue(in: model) == nil
        case .timing: return normalized.nextFire != nil
        case .review: return false
        }
    }

    private func selectTemplate(_ template: ScheduleSetup.Template) {
        if !task.title.isEmpty || !task.prompt.isEmpty {
            pendingTemplate = template; replacingTemplate = true
        } else { template.apply(to: &task) }
    }

    @ViewBuilder private var timing: some View {
        if let fire = normalized.nextFire {
            let due = fire <= Date()
            let label = due ? "Pending since" : (task.isQuiet(at: fire) ? "Due in quiet hours" : "Next run")
            Label(task.paused ? "Paused · \(task.summary)" : "\(label) · \(task.formatted(fire))",
                  systemImage: task.paused ? "pause.circle" : "clock")
                .font(.callout).foregroundStyle(Color.readableSecondary)
                .help("Time zone · \(task.zoneID)")
        } else {
            Label("Choose a future date and time.", systemImage: "clock.badge.exclamationmark")
                .font(.callout).foregroundStyle(Color.orange)
        }
    }
}

/// Pure draft and preview logic: no persistence, inference or tool dispatch.
enum ScheduleSetup {
    enum Step: Int, CaseIterable {
        case goal, sources, timing, review
        var title: String {
            switch self {
            case .goal: return "Goal"
            case .sources: return "Sources"
            case .timing: return "Timing"
            case .review: return "Review"
            }
        }
    }

    enum Template: CaseIterable {
        case practice, code, reflection, blockers
        var title: String {
            switch self {
            case .practice: return "Morning practice"
            case .code: return "Code challenge"
            case .reflection: return "Weekly reflection"
            case .blockers: return "Release blockers"
            }
        }
        var cadence: ScheduledPrompt.Cadence {
            switch self {
            case .practice, .blockers: return .weekdays
            case .code: return .daily
            case .reflection: return .weekly
            }
        }
        var prompt: String {
            switch self {
            case .practice: return "Give me one problem to practice today, with a hint and a worked solution in a separate section."
            case .code: return "Create a small debugging exercise with two example inputs and a failing test. Put the solution at the end."
            case .reflection: return "Give me three reflection questions and help me choose what to finish, stop, and prioritize next week."
            case .blockers: return "Summarize the new blockers with evidence and suggest a next step."
            }
        }
        /// A template does not select or share a source, create a task, or run the model.
        func apply(to task: inout ScheduledPrompt) {
            task.title = title
            task.prompt = prompt
            task.cadence = cadence
            if self == .blockers {
                var scope = task.scope ?? ScheduleScope()
                scope.rule = .blockers
                task.scope = scope
            }
        }
    }

    static func validGoal(_ task: ScheduledPrompt) -> Bool {
        !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && task.title.count <= 100
            && !task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && task.prompt.utf8.count <= 32 * 1024
    }

    static func preview(_ task: ScheduledPrompt, at now: Date, replacing original: ScheduledPrompt? = nil) -> ScheduledPrompt {
        var draft = task
        draft.prepare(at: now, replacing: original)
        return draft
    }

    /// A scheduler tick can run once quiet hours end, but the actual time also
    /// depends on awake state, active work and model availability.
    static func earliestEligible(_ task: ScheduledPrompt, nominal: Date) -> Date? {
        guard !task.paused else { return nil }
        guard task.isQuiet(at: nominal), let quiet = task.scope?.quiet, quiet.valid else { return nominal }
        var candidate = task.calendar.dateInterval(of: .hour, for: nominal)?.end ?? nominal
        for _ in 0..<26 {
            if !task.isQuiet(at: candidate) { return candidate }
            guard let next = task.calendar.date(byAdding: .hour, value: 1, to: candidate) else { return nil }
            candidate = next
        }
        return nil
    }

    static func sourceSummary(_ task: ScheduledPrompt, artifactTitle: String?) -> String {
        if let file = task.scope?.file {
            return "Project file · \(file.relative) · \(task.scope?.rule.rawValue ?? "")"
        }
        if task.scope?.artifactID != nil {
            return "Artifact · \(artifactTitle ?? "Unavailable") · \(task.scope?.rule.rawValue ?? "")"
        }
        return "Prompt only · no source access"
    }

    static func quietSummary(_ task: ScheduledPrompt) -> String {
        guard let quiet = task.scope?.quiet else { return "No quiet hours" }
        return String(format: "%02d:00–%02d:00 · %@", quiet.start, quiet.end, task.zoneID)
    }
}
