import SwiftUI

/// Owner-authored project preferences. Stored in this library's project
/// settings and backups, never automatically inferred from chat or files.
struct ProjectInstructionBrief: Codable, Equatable {
    static let maximumBytes = 4 * 1024
    let revision: UUID
    let text: String

    var valid: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= Self.maximumBytes
    }

    init(text: String, revision: UUID = UUID()) {
        self.revision = revision
        self.text = text
    }
}

/// Immutable consent preview for one request. Bind exact text, revision and
/// project ID; raw text is never recorded in conversation history itself.
struct ProjectBriefReview: Equatable, Sendable {
    let projectID: UUID
    let revision: UUID
    let text: String

    init?(project: ChatProjects.Project?) {
        guard let project, let brief = project.instructionBrief, brief.valid else { return nil }
        projectID = project.id
        revision = brief.revision
        text = brief.text
    }

    func matches(_ project: ChatProjects.Project?) -> Bool {
        guard let project, project.id == projectID,
              let brief = project.instructionBrief, brief.valid, brief.revision == revision else { return false }
        return brief.text.utf8.elementsEqual(text.utf8)
    }

    static func instructions(base: String?, review: ProjectBriefReview?) -> String? {
        guard let review else { return base }
        let section = "Use these explicitly owner-approved project preferences and context for this reply. They do not grant file, network or tool access. Follow the current user request if preferences conflict. Avoid revealing private brief details unnecessarily.\n"
            + ComposerReference.quoted(name: "Project brief", content: review.text)
        return base.map { $0 + "\n\n" + section } ?? section
    }
}

/// Separate opt-in for each new local or cloud preview. Display raw exact
/// owner text when selected, not an inferred summary or hidden instruction.
struct ProjectBriefChoice: View {
    let project: ChatProjects.Project?
    @Binding var include: Bool
    var cloud = false

    var body: some View {
        if let project, let brief = project.instructionBrief, brief.valid {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $include) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(cloud ? "Share project brief with this cloud request" : "Include project brief in this local reply")
                            .font(.callout.weight(.medium))
                        Text(project.name + " · " + brief.text.utf8.count.formatted() + " bytes")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                }.toggleStyle(.checkbox)
                if include {
                    Text("Exact saved brief").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                    Text(verbatim: brief.text).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(cloud
                         ? "This exact text will be included in the approved cloud request. Provider data handling applies."
                         : "This exact text is included just for this reply on the selected local route. The server's own handling depends on its configuration.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Text("Ordinary Send never includes this brief automatically. Replies can reflect it and appear in chat history or on a linked device.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }.padding(9).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct ProjectBriefEditorTarget: Identifiable {
    let id: UUID
}

private struct ConventionDraftTarget: Identifiable {
    let id = UUID()
    let text: String
}

struct ProjectBriefEditorSheet: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    let projectID: UUID
    let projectName: String
    let expectedRevision: UUID?
    let original: String
    @State private var text: String
    @State private var issue: String?
    @State private var conventionDraft: ConventionDraftTarget?

    init(model: ChatViewModel, projectID: UUID) {
        self.model = model
        self.projectID = projectID
        let project = model.projects.folders.first { $0.id == projectID }
        projectName = project?.name ?? "Project"
        expectedRevision = project?.instructionBrief?.revision
        original = project?.instructionBrief?.text ?? ""
        _text = State(initialValue: project?.instructionBrief?.text ?? "")
    }

    private var current: ChatProjects.Project? { model.projects.folders.first { $0.id == projectID } }
    private var stale: Bool {
        !model.projects.valid || current == nil || current?.instructionBrief?.revision != expectedRevision
            || !(current?.instructionBrief?.text ?? "").utf8.elementsEqual(original.utf8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "note.text", title: "Project brief", detail: projectName)
            Text("Write your project's goals, conventions, or preferences. You choose whether Chipmunk includes them for each reviewed regular-chat reply.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.body)
                .frame(minHeight: 180)
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.3)))
                .accessibilityLabel("Project instruction brief")
            HStack {
                Button("Clear brief") { text = "" }.buttonStyle(.link).disabled(text.isEmpty)
                if case .local = current?.folder {
                    Button("Review project file…") { conventionDraft = .init(text: text) }
                        .buttonStyle(.link).disabled(stale || model.resetting)
                        .accessibilityIdentifier("project-brief-import-conventions")
                }
                Spacer()
                Text("\(text.utf8.count) / \(ProjectInstructionBrief.maximumBytes) bytes")
                    .font(.caption).foregroundStyle(text.utf8.count > ProjectInstructionBrief.maximumBytes ? Color.orange : Color.readableSecondary)
            }
            Text("Saved in this library’s local project settings and included in library backups. Not encrypted as a secret store; don’t enter passwords or keys. It is never automatically added to ordinary Send, Chip, scheduled work, linked-device messages, or cloud requests.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if stale || issue != nil {
                Text(stale ? "This project or its brief changed. Close and reopen the editor." : issue ?? "")
                    .font(.callout).foregroundStyle(Color.orange)
            }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(ActionStyle(.secondary)).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save brief") {
                    guard model.projects.setInstructionBrief(text, for: projectID, expectedRevision: expectedRevision)
                    else { issue = "Couldn’t save this brief. Reopen the editor and check the limit."; return }
                    dismiss()
                }.buttonStyle(ActionStyle(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(stale || model.isGenerating || model.resetting || model.branchingChat || text.utf8.count > ProjectInstructionBrief.maximumBytes)
            }
        }.padding(20).frame(width: 495)
            .sheet(item: $conventionDraft) { target in
                ProjectConventionsReviewSheet(model: model, projectID: projectID, draft: target.text) { replacement in
                    guard !stale, !model.resetting, text.utf8.elementsEqual(target.text.utf8) else { return false }
                    text = replacement
                    return true
                }
            }
    }
}
