import SwiftUI
import ChipmunkCore

struct PromptBox: View {
    @ObservedObject var model: ChatViewModel
    var focused: FocusState<Bool>.Binding
    let welcome: Bool
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var creating = false
    @State private var choosingLocation = false
    @State private var choosingProject = false
    @State private var choosingPermission = false
    @State private var permission = Permission.approval

    private enum Permission: String, CaseIterable {
        case readOnly = "Read only"
        case approval = "Ask for Approval"
        case auto = "Auto"
        case full = "Full Access"
    }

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
                .help(model.projects.folder(for: model.current?.id)?.label ?? SessionStore.defaultDirectory.path)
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

            VStack(spacing: 10) {
                TextField("", text: $model.draftPrompt, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 16))
                    .lineLimit(2...6).focused(focused)
                    .disabled(model.isStreaming)
                    .onSubmit(send)
                    .overlay(alignment: .topLeading) {
                        if model.draftPrompt.isEmpty {
                            Text("Ask Chipmunk anything…")
                                .font(.system(size: 16)).foregroundStyle(Color.readablePlaceholder)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("Message")
                    .accessibilityHint("Press Return to send")
                    .padding(.horizontal, 7)
                HStack {
                    Button {} label: {
                        Image(systemName: "plus").font(.system(size: 19, weight: .medium))
                            .frame(width: 34, height: 34)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain).disabled(true)
                    .accessibilityLabel("Add file, coming soon").help("File attachments coming soon")
                    Spacer()
                    Button {
                        if model.isStreaming { model.stop(); model.requestComposerFocus() }
                        else { send() }
                    } label: {
                        Image(systemName: model.isStreaming ? "stop.fill" : "arrow.up")
                            .font(.system(size: model.isStreaming ? 14 : 19, weight: .bold))
                            .foregroundStyle(Color(nsColor: .textBackgroundColor))
                            .frame(width: 35, height: 35)
                            .background(Color.primary, in: Circle())
                            .opacity((empty || !model.canUseEndpoint) && !model.isStreaming ? 0.4 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled((empty || !model.canUseEndpoint) && !model.isStreaming)
                    .accessibilityLabel(model.isStreaming ? "Stop" : "Send")
                    .help(model.isStreaming ? "Stop generating" : "Send (Return)")
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: empty)
                }
            }
            .padding(.horizontal, 13).padding(.top, 18).padding(.bottom, 12)
            .background(GlassSurface(radius: 25))
            .overlay {
                RoundedRectangle(cornerRadius: 25, style: .continuous)
                    .strokeBorder(Color.primary.opacity(focused.wrappedValue ? 0.2 : 0.085))
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 25))
            .onTapGesture { if !model.isStreaming { focused.wrappedValue = true } }

            controls.frame(maxWidth: .infinity, alignment: .trailing)
            if welcome {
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
            Text("Projects").font(.headline).padding(8)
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
                            } label: { optionLabel(item.name, selected: item.id == project?.id, icon: "folder") }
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
        .padding(8).frame(width: 235)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            ModelControl(model: model)
            Button { choosingPermission.toggle() } label: {
                selector(permission.rawValue, icon: permission == .full ? "exclamationmark.triangle.fill" : "checkmark.shield",
                         warning: permission == .full)
            }
            .buttonStyle(WorkspaceButtonStyle()).fixedSize()
            .popover(isPresented: $choosingPermission, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Permissions").font(.headline).padding(8)
                    ForEach(Permission.allCases, id: \.self) { option in
                        Button {
                            permission = option
                            choosingPermission = false
                        } label: {
                            optionLabel(option.rawValue, selected: permission == option,
                                        icon: option == .full ? "exclamationmark.triangle.fill" : "checkmark.shield")
                                .foregroundStyle(option == .full ? Color.orange : Color.primary)
                        }
                    }
                    Divider().padding(.vertical, 4)
                    Text("Preview only · Tools are off").font(.caption).foregroundStyle(.secondary).padding(6)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .padding(8).frame(width: 212)
            }
            .accessibilityLabel("Permission preview").accessibilityValue(permission.rawValue)
            .help("Preview permissions. No tools or file access are enabled.")
        }
        .padding(.horizontal, 4)
    }

    private var suggestions: some View {
        VStack(spacing: 7) {
            suggestion("Create or update my", "AGENT.md", "file",
                       prompt: "Help me draft or update AGENT.md for this project. Ask for any missing context, then cover setup, build and test commands, coding conventions, and review expectations.")
            suggestion("Find a", "TODO", "in the project and fix it",
                       prompt: "Help me resolve one TODO. Ask for the relevant code if needed, explain the intended behavior, and propose a small patch with a regression test.")
            suggestion("Suggest where to add", "tests", "for this project",
                       prompt: "Review the code and tests I share. Identify three important gaps in coverage, rank them by risk, and draft a test for the highest-priority case.")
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
