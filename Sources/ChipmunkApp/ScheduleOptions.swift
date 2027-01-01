import SwiftUI

struct ScheduleOptions: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var library: ArtifactLibrary
    @State private var filePreview: String?
    @State private var fileIssue: String?
    @Binding var task: ScheduledPrompt
    @State private var scope: ScheduleScope
    @Environment(\.dismiss) private var dismiss

    init(model: ChatViewModel, task: Binding<ScheduledPrompt>) {
        self.model = model
        self.library = model.artifacts
        _task = task
        _scope = State(initialValue: task.wrappedValue.scope ?? ScheduleScope())
    }

    private var source: Artifact? { library.items.first(where: { $0.id == scope.artifactID }) }
    private var available: Bool {
        if let file = scope.file { return file.projectPath(in: model.projects) != nil }
        return scope.artifactID == nil || (source != nil && (source?.body.utf8.count ?? 0) <= ScheduleEvidence.limit)
    }

    private var projects: [ChatProjects.Project] {
        model.projects.folders.filter { if case .local = $0.folder { return true }; return false }
    }

    private func choose(_ project: ChatProjects.Project) {
        guard case .local(let path) = project.folder else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: path)
        panel.message = "Choose one text file from \(project.name) to watch for changes."
        panel.prompt = "Preview file"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard model.projects.folders.contains(project) else { throw ProjectProblem("Reopen the project first.") }
            let (file, preview) = try ProjectWatch.choose(url, project: project)
            scope.artifactID = nil
            scope.file = file
            filePreview = preview.text
            fileIssue = nil
        } catch { fileIssue = error.localizedDescription }
    }

    @ViewBuilder private var sourcePicker: some View {
        HStack {
            Text("Compare a source").font(.headline)
            Spacer()
            Menu {
                ForEach(projects) { project in
                    Button(project.name) { choose(project) }
                }
            } label: { Label("Project file…", systemImage: "folder") }
                .fixedSize().disabled(projects.isEmpty)
                .help(projects.isEmpty ? "Link a local folder to a project first." : "Choose a project, then a file.")
        }
        if let file = scope.file {
            HStack {
                Image(systemName: "doc.text")
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file.relative).lineLimit(2).truncationMode(.middle)
                    Text(projects.first { $0.id == file.projectID }?.name ?? "Unlinked project")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                Button("Remove") { scope.file = nil; filePreview = nil; fileIssue = nil }
                    .buttonStyle(ActionStyle(.quiet, compact: true))
            }
            Text("Each check reads the current file at this path, including replacements. Snapshots are stored in this library and its backups. Choose a file without secrets.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
        } else {
            WorkspaceChoice(label: "Artifact", icon: "doc.text", values: [nil] + library.items.map { Optional($0.id) },
                            selection: $scope.artifactID, title: { id in
                guard let id else { return "No artifact · Run the prompt each time" }
                return library.items.first(where: { $0.id == id })?.displayTitle ?? "Missing artifact"
            })
            if projects.isEmpty {
                Text("Link a local folder to a project to watch a single text file.")
                    .font(.callout).foregroundStyle(Color.readableSecondary)
            }
        }
        if let fileIssue { Text(fileIssue).foregroundStyle(.orange) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SheetHeading(icon: "slider.horizontal.3", title: "Task options",
                         detail: "Choose exactly one source, a private preference, and quiet hours; all are optional.")
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    sourcePicker
                    if scope.sourceID == nil {
                        Text("No source is granted. A prompt-only task never reads your project files or artifacts.")
                            .font(.callout).foregroundStyle(Color.readableSecondary)
                    }
                    if scope.sourceID != nil {
                        CompactWorkspaceTabs(label: "Schedule rule", options: ScheduleScope.Rule.allCases, selection: $scope.rule, title: { $0.rawValue })
                        if !available {
                            Text(scope.file == nil ? "Choose an available artifact up to 24 KB." : "Link the project and choose the file again.")
                                .foregroundStyle(.orange)
                        } else {
                            Text("The first check saves a baseline. Later checks send matching changes to the local model and keep both snapshots in Results. Unchanged checks stay quiet.")
                                .foregroundStyle(Color.readableSecondary)
                            if scope.rule == .blockers {
                                Text("Looks for new lines marked blocked, blocking or blocker. Checked and resolved lines are skipped.")
                                    .font(.callout).foregroundStyle(Color.readableSecondary)
                            }
                            if let text = filePreview ?? source?.body {
                                DisclosureGroup("View selected text · \(text.utf8.count) bytes") {
                                    Text(verbatim: text).font(.callout).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                                }
                            }
                        }
                    }
                    Divider()
                    Toggle("Defer automatic runs during quiet hours", isOn: Binding(
                        get: { scope.quiet != nil }, set: { scope.quiet = $0 ? .init() : nil }
                    ))
                    if let quiet = scope.quiet {
                        HStack {
                            hours("From", start: true)
                            Text("to")
                            hours("Until", start: false)
                            Text(task.zoneID).font(.callout).foregroundStyle(.secondary)
                        }
                        if !quiet.valid { Text("Use different start and end hours.").foregroundStyle(.orange) }
                        else { Text("After quiet hours, a missed task runs once. Run now is always available.").foregroundStyle(Color.readableSecondary) }
                    }
                    Divider()
                    if let preference = scope.preference {
                        HStack {
                            Text("My preference").font(.headline)
                            Spacer()
                            Button("Forget") { scope.preference = nil }.buttonStyle(.link)
                        }
                        TextField("For example, keep it under five bullets", text: Binding(
                            get: { scope.preference?.text ?? "" }, set: { scope.preference?.text = $0 }
                        ), axis: .vertical).lineLimit(1...3).workspaceField()
                        HStack {
                            DatePicker("Until", selection: Binding(
                                get: { scope.preference?.expires ?? Date() }, set: { scope.preference?.expires = $0 }
                            ), displayedComponents: [.date, .hourAndMinute]).datePickerStyle(.field)
                            Spacer()
                            Toggle("Paused", isOn: Binding(
                                get: { scope.preference?.paused == true }, set: { scope.preference?.paused = $0 }
                            ))
                        }
                        if preference.text.utf8.count > 1024 { Text("Keep your preference under 1 KB.").foregroundStyle(.orange) }
                        Text("The preference is included only while active. Saved results retain what was sent.")
                            .font(.callout).foregroundStyle(Color.readableSecondary)
                    } else {
                        Button("Add a preference") {
                            scope.preference = .init(text: "", expires: Date().addingTimeInterval(30 * 86_400))
                        }.buttonStyle(ActionStyle(.secondary, compact: true))
                    }
                }
                .fixedSize(horizontal: false, vertical: true).padding(.trailing, 5)
            }.frame(height: 370)
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(ActionStyle(.quiet)).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Use options") {
                    if task.scope?.sourceID != scope.sourceID {
                        task.baseline = nil
                    }
                    task.scope = scope == ScheduleScope() ? nil : scope
                    dismiss()
                }.buttonStyle(ActionStyle(.primary)).disabled(!available || !scope.valid)
            }
        }.padding(23).frame(width: 490)
    }

    private func hours(_ title: String, start: Bool) -> some View {
        WorkspaceChoice(label: title, icon: "clock", values: Array(0...23), selection: Binding(
            get: { start ? scope.quiet?.start ?? 22 : scope.quiet?.end ?? 8 },
            set: { value in if start { scope.quiet?.start = value } else { scope.quiet?.end = value } }
        ), title: { String(format: "%02d:00", $0) }).frame(width: 110)
    }
}
