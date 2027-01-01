import SwiftUI
import ChipmunkCore

struct PromptBox: View {
    @ObservedObject var model: ChatViewModel
    @Binding var focused: Bool
    let welcome: Bool
    let managePlugins: () -> Void
    @Environment(\.workspaceTheme) private var theme
    @State private var creating = false
    @State private var choosingLocation = false
    @State private var choosingProject = false
    private var project: ChatProjects.Project? {
        model.projects.project(for: model.current?.id)
    }

    private var isRemote: Bool {
        if case .remote = model.projects.folder(for: model.current?.id) { return true }
        return false
    }

    private var empty: Bool {
        model.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                Button { choosingLocation = true } label: {
                    selector(isRemote ? "Remote" : "Local", icon: isRemote ? "server.rack" : "desktopcomputer")
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help(model.projects.folder(for: model.current?.id)?.label ?? ChatStorageNotice(model.libraries).help)
                .accessibilityLabel("Folder location")
                .accessibilityValue(isRemote ? "Remote" : "Local")
                Button { choosingProject.toggle() } label: {
                    selector(project?.name ?? "No project", icon: "folder")
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help("Move this chat to a project")
                .popover(isPresented: $choosingProject) { projectOptions }
            }
            .disabled(model.isStreaming)
            .padding(.horizontal, 4)

            WorkspaceComposer(model: model, text: $model.draftPrompt, focused: $focused, welcome: welcome,
                              placeholder: model.canUseEndpoint ? "Ask Chipmunk anything…" : "Write a draft or connect a model…", canSend: !empty && model.canUseEndpoint,
                              generating: model.isStreaming, managePlugins: managePlugins, send: send,
                              stop: { model.stop(); model.requestComposerFocus() })
                .zIndex(1)

            controls.frame(maxWidth: .infinity, alignment: .trailing)
            if welcome && model.draftPrompt.isEmpty && model.canUseEndpoint {
                suggestions.transition(.opacity)
            }
        }
        .sheet(isPresented: $choosingLocation) { LocationEditor(model: model) }
        .sheet(isPresented: $creating) {
            ProjectEditor(model: model) { id in
                if let current = model.current { model.projects.move(current.id, to: id) }
                else { Task { await model.newSession(in: id) } }
            }
        }
    }

    private func send() {
        model.sendDraft()
        model.requestComposerFocus()
    }

    private func selector(_ text: String, icon: String, warning: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 155).fixedSize(horizontal: true, vertical: false)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(warning ? Color.orange : Color.primary.opacity(0.83))
        .padding(.horizontal, 8).frame(height: 30)
        .contentShape(Rectangle())
    }

    private func optionLabel(_ title: String, selected: Bool, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 17)
            Text(title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if selected { Image(systemName: "checkmark").font(.caption.bold()) }
        }
        .padding(.horizontal, 9).frame(height: 31)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var projectOptions: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Move to project").font(.callout.weight(.medium)).foregroundStyle(Color.readableSecondary).padding(8)
            Button {
                choosingProject = false
                if let id = model.current?.id, project != nil { model.projects.move(id, to: nil) }
            } label: { optionLabel("No project", selected: project == nil, icon: "folder") }
            if !model.projects.folders.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.projects.folders) { item in
                            Button {
                                choosingProject = false
                                if let id = model.current?.id { model.projects.move(id, to: item.id) }
                                else { Task { await model.newSession(in: item.id) } }
                            } label: { optionLabel(item.name, selected: item.id == project?.id, icon: "folder.fill") }
                        }
                    }
                }.frame(height: min(220, CGFloat(model.projects.folders.count) * 33))
            }
            Divider().padding(.vertical, 3)
            Button {
                choosingProject = false
                creating = true
            } label: { optionLabel("New project…", selected: false, icon: "folder.badge.plus") }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .padding(10).frame(width: 268)
    }

    private var controls: some View {
        ModelControl(model: model)
            .padding(.horizontal, 4)
    }

    private var suggestions: some View {
        VStack(spacing: 7) {
            if project == nil && model.projects.folder(for: model.current?.id) == nil {
                suggestion("Turn my", "notes", "into an action plan",
                           prompt: "Turn the notes below into an action plan. Flag open questions and missing owners.\n\n")
                suggestion("Explain a", "concept", "with an example",
                           prompt: "Explain this concept in plain language, then walk me through a worked example.\n\n")
                suggestion("Help me debug a", "code snippet", "step by step",
                           prompt: "Help me debug the code below. Explain the cause, suggest a minimal fix and show a test that catches it.\n\n")
            } else {
                suggestion("Draft an", "AGENT.md", "for this project",
                           prompt: "Help me draft AGENT.md. Ask for any missing context, then cover setup, build and test commands, coding conventions, and review expectations.")
                suggestion("Resolve a", "TODO", "in code I share",
                           prompt: "Help me resolve one TODO in the code I share. Explain the intended behavior and propose a small patch with a regression test.\n\n")
                suggestion("Suggest where to add", "tests", "for this project",
                           prompt: "Review the code and tests I share. Identify three important gaps in coverage, rank them by risk, and draft a test for the highest-priority case.\n\n")
            }
        }
    }

    private func suggestion(_ start: String, _ highlight: String, _ end: String, prompt: String) -> some View {
        Button {
            model.insertSuggestion(prompt)
        } label: {
            HStack(spacing: 5) {
                Text(start)
                Text(highlight).font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.color)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(theme.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
                Text(end)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left").font(.caption).accessibilityHidden(true)
            }
            .font(.system(size: 13))
            .foregroundStyle(Color.primary.opacity(0.78))
            .padding(.horizontal, 15)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(Color.primary.opacity(0.018), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.10)))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 12))
        .help("Insert into the message field without sending")
        .accessibilityLabel("\(start) \(highlight) \(end)")
        .accessibilityHint("Fills the draft without sending it")
    }
}
