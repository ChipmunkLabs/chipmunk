import SwiftUI

struct CompanionForm: View {
    let action: SyncAction
    let ref: SyncRef?
    let revision: String
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @State private var title = ""
    @State private var text = ""
    @State private var time = Date().addingTimeInterval(3600)
    @State private var option = "once"
    @State private var projectID: String?
    @State private var modelID: String?
    @State private var initialized = false

    private var needsTitle: Bool { [.newProject, .newArtifact, .newSchedule, .rename].contains(action) }
    private var needsBody: Bool { [.newArtifact, .newSchedule, .review, .saveNote, .handoff].contains(action) }
    private var model: String? {
        if let modelID { return modelID }
        if client.catalog.selectedModel.isEmpty { return client.catalog.models.first?.id }
        return client.catalog.selectedModel
    }

    private var command: SyncCommand {
        SyncCommand(action: action, target: ref, revision: revision, text: text, title: title,
                    option: action == .newSchedule ? option : nil, projectID: projectID,
                    date: action == .newSchedule ? time : nil, modelID: action == .newSchedule ? model : nil)
    }

    private var valid: Bool {
        if needsTitle && (title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          title.count > 160 || title.utf8.count > 1024 ||
                          title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)) { return false }
        if text.utf8.count > action.textByteLimit || text.utf8.contains(0) { return false }
        if [.newSchedule, .saveNote].contains(action),
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if action == .newSchedule && (time <= .now || model == nil) { return false }
        if let projectID, !client.catalog.entries(in: .projects).contains(where: { $0.ref.id == projectID }) {
            return false
        }
        return client.canAct && command.matches(client.document, catalog: client.catalog)
    }

    var body: some View {
        Form {
            if let ref, let doc = client.document, doc.ref == ref {
                Section {
                    Text(verbatim: doc.entry.title).font(.headline)
                    if doc.revision != revision {
                        Text("This item changed on the Mac. Go back and check the current version before continuing.")
                            .foregroundStyle(Color.companionAccent)
                    }
                }
            }
            if needsTitle {
                Section("Title") {
                    TextField("Title", text: $title)
                    if title.count > 160 || title.utf8.count > 1024 {
                        Text("Use a title of at most 160 characters.").font(.caption).foregroundStyle(.red)
                    }
                }
            }
            if needsBody {
                Section(bodyLabel) {
                    TextEditor(text: $text).frame(minHeight: 130).accessibilityLabel(bodyLabel)
                    if text.utf8.count > action.textByteLimit {
                        Text("Text exceeds the \(action.textByteLimit / 1024) KB link limit. Shorten it before sending.")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
            }
            if [.newChat, .newArtifact, .move].contains(action) {
                Section {
                    Picker("Project", selection: $projectID) {
                        Text("No project").tag(String?.none)
                        ForEach(client.catalog.entries(in: .projects)) { project in
                            Text(verbatim: project.title).tag(Optional(project.ref.id))
                        }
                    }
                }
            }
            if action == .newSchedule {
                Section("On the Mac") {
                    Picker("Local model", selection: Binding(get: { model }, set: { modelID = $0 })) {
                        if model == nil { Text("No available model").tag(String?.none) }
                        ForEach(client.catalog.models) { choice in
                            Text(verbatim: choice.title).tag(Optional(choice.id))
                        }
                    }
                    DatePicker("First run", selection: $time, in: Date.now...)
                    Picker("Repeat", selection: $option) {
                        Text("Never").tag("once")
                        Text("Daily").tag("daily")
                        Text("Weekly").tag("weekly")
                    }
                    Text("Time is shown in \(TimeZone.current.identifier). Keep Chipmunk running and your Mac awake.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                Button(action == .newChat ? "Start chat" : action.label) {
                    let captured = command
                    Task { await navigation.submit(captured, using: client) }
                }.disabled(!valid)
            }
        }
        .formStyle(.grouped)
        .companionTitle(action.label)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if action == .rename { title = client.document?.entry.title ?? "" }
            if action == .move { projectID = client.document?.entry.projectID }
        }
    }

    private var bodyLabel: String {
        switch action {
        case .newSchedule: return "Prompt"
        case .saveNote: return "Review note"
        case .review: return "Review focus (optional)"
        case .handoff: return "Instructions (optional)"
        default: return "Document text"
        }
    }
}
