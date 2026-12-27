import SwiftUI
import ChipmunkCore

struct ChatSidebar: View {
    @ObservedObject var model: ChatViewModel
    let page: WorkspacePage
    let open: (WorkspacePage) -> Void
    let newChat: (UUID?) -> Void
    @State private var moreExpanded = false
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var projectsOpen = true
    @State private var recentsOpen = true
    @State private var collapsed = Set<UUID>()
    @State private var editing: ChatProjects.Project?
    @State private var removing: ChatProjects.Project?
    @State private var creating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sidebarInk: Color {
        scheme == .dark ? .white.opacity(0.9) : .black.opacity(0.83)
    }

    var body: some View {
        let groups = model.projects.sections(model.sessions, matching: query)
        VStack(spacing: 0) {
            header
            navigation

            // Sidebar-style Section headers add a second disclosure arrow on hover.
            List(selection: selection) {
                HStack {
                    sectionToggle("Projects", open: $projectsOpen)
                    Button { projectsOpen = true; creating = true } label: {
                        Image(systemName: "plus").foregroundStyle(Color.readableSecondary).frame(width: 22, height: 22)
                    }.buttonStyle(.plain).accessibilityLabel("New project")
                }
                if projectsOpen || !query.isEmpty {
                    if model.projects.folders.isEmpty {
                        Button { creating = true } label: {
                            Label("New project", systemImage: "folder.badge.plus").foregroundStyle(sidebarInk)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(model.projects.folders) { folder in
                        let chats = groups[folder.id] ?? []
                        if query.isEmpty || !chats.isEmpty || folder.name.localizedStandardContains(query) {
                            projectRow(folder)
                            if !collapsed.contains(folder.id) || !query.isEmpty {
                                ForEach(chats) { chat in chatRow(chat, indent: 22) }
                            }
                        }
                    }
                }
                sectionToggle("Recents", open: $recentsOpen)
                if recentsOpen || !query.isEmpty {
                    ForEach(groups[nil] ?? []) { chat in chatRow(chat, indent: 0) }
                    if groups[nil] == nil {
                        Text(query.isEmpty ? "No chats yet" : "No matching chats")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 31)
            .onChange(of: model.current?.id) { id in
                if let project = model.projects.project(for: id) { collapsed.remove(project.id) }
            }
            .onChange(of: model.projects) { projects in
                if let project = projects.project(for: model.current?.id) { collapsed.remove(project.id) }
            }
            .onChange(of: model.composerFocusRequest) { _ in endSearch() }
        }
        .sheet(isPresented: $creating) { ProjectEditor(model: model) }
        .sheet(item: $editing) { project in ProjectEditor(model: model, project: project) }
        .confirmationDialog("Remove project?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { folder in
            Button("Remove project", role: .destructive) { model.projects.remove(folder.id) }
        } message: { folder in
            Text("Chats in “\(folder.name)” will move to Recents. All messages will be kept.")
        }
    }

    private var navigation: some View {
        VStack(spacing: 1) {
            sidebarAction("New chat", icon: "square.and.pencil", shortcut: "⌘N") { newChat(nil) }
                .disabled(model.isStreaming)
            ForEach([WorkspacePage.chip, .artifacts, .plugins, .review], id: \.self) { item in
                Button { open(item) } label: {
                    HStack(spacing: 10) {
                        item.icon.frame(width: 18).accessibilityHidden(true)
                        Text(item.rawValue)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(Color.primary.opacity(page == item ? 0.10 : 0),
                                in: RoundedRectangle(cornerRadius: 8))
                }
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { moreExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "circle.grid.2x2").frame(width: 18)
                    Text("More")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(moreExpanded ? 90 : 0))
                }
                .padding(.horizontal, 10).frame(height: 32)
            }
            .accessibilityValue(moreExpanded ? "Expanded" : "Collapsed")
            if moreExpanded {
                sidebarAction("Schedule", icon: "calendar") { open(.schedule) }
                    .background(Color.primary.opacity(page == .schedule ? 0.10 : 0),
                                in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityAddTraits(page == .schedule ? .isSelected : [])
                    .padding(.leading, 16)
                    .transition(.opacity)
            }
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 8))
        .font(.system(size: 14))
        .foregroundStyle(sidebarInk)
        .padding(.horizontal, 9).padding(.top, 6).padding(.bottom, 8)
    }

    private func sidebarAction(_ title: String, icon: String, shortcut: String? = nil,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18)
                Text(title).lineLimit(1)
                Spacer(minLength: 2)
                if let shortcut { Text(shortcut).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).frame(height: 32)
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            // The stationary sidebar toggle stays in ContentView when folded.
            Color.clear.frame(width: 34, height: 36).allowsHitTesting(false)
            if searching {
                TextField("Search chats", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onAppear { searchFocused = true }
                    .onExitCommand { endSearch() }
            } else {
                Text("Chipmunk").font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 0)
            }
            Button {
                if searching { endSearch() }
                else { searching = true }
            } label: {
                Image(systemName: searching ? "xmark" : "magnifyingglass")
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(WorkspaceButtonStyle())
            .accessibilityLabel(searching ? "Close search" : "Search chats")
            .help(searching ? "Close search" : "Search chats (⌘F)")
            .keyboardShortcut("f", modifiers: .command)
        }
        .padding(.horizontal, 12)
    }

    private func endSearch() {
        query = ""
        searching = false
    }

    private func sectionToggle(_ title: String, open: Binding<Bool>) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                open.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .frame(height: 24)
            .foregroundStyle(sidebarInk.opacity(0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(open.wrappedValue ? "Expanded" : "Collapsed")
        .help(open.wrappedValue ? "Collapse \(title)" : "Expand \(title)")
    }

    private var selection: Binding<String?> {
        Binding(get: { page == .chat ? model.current?.id : nil }, set: { id in
            guard let id, id == model.current?.id || !model.isStreaming else { return }
            if page != .chat { open(.chat) }
            guard id != model.current?.id else { return }
            Task { await model.openSession(id: id) }
        })
    }

    private func projectRow(_ folder: ChatProjects.Project) -> some View {
        HStack(spacing: 5) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    if !collapsed.insert(folder.id).inserted { collapsed.remove(folder.id) }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").foregroundStyle(Color.readableSecondary).font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(collapsed.contains(folder.id) && query.isEmpty ? 0 : 90))
                    Image(systemName: "folder").foregroundStyle(theme.color)
                    Text(folder.name).fontWeight(.medium).lineLimit(1).foregroundStyle(sidebarInk)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button {
                newChat(folder.id)
            } label: {
                Image(systemName: "plus").foregroundStyle(Color.readableSecondary).frame(width: 23, height: 23)
            }
            .buttonStyle(WorkspaceButtonStyle()).disabled(model.isStreaming)
            .help("New chat in \(folder.name)").accessibilityLabel("New chat in \(folder.name)")
        }
        .help(folder.folder?.label ?? folder.name)
        .contextMenu {
            Button("Edit project…") { editing = folder }
            Button("Remove project…", role: .destructive) { removing = folder }
        }
    }

    private func chatRow(_ chat: SessionSummary, indent: CGFloat) -> some View {
        let selected = page == .chat && model.current?.id == chat.id
        return HStack(spacing: 4) {
            Text(chat.displayTitle).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if selected {
                Menu { chatActions(chat) } label: {
                    Image(systemName: "ellipsis").frame(width: 18)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .tint(Color.readableSecondary)
                .accessibilityLabel("Chat options")
            }
        }
        .padding(.leading, indent)
        .frame(height: 25)
        .contentShape(Rectangle())
        .foregroundStyle(sidebarInk)
        .listRowBackground(RoundedRectangle(cornerRadius: 8)
            .fill(selected ? Color(white: scheme == .dark ? 0.27 : 0.86) : .clear)
            .padding(.horizontal, 8))
        .tag(chat.id)
        .help("\(chat.displayTitle)\n\(chat.messageCount) messages · \(chat.model ?? "No model")")
        .contextMenu { chatActions(chat) }
    }

    @ViewBuilder private func chatActions(_ chat: SessionSummary) -> some View {
        Button("Rename…") { model.requestRename(id: chat.id) }.disabled(model.isStreaming)
        Menu("Move to project") {
            ProjectChoices(model: model, chatID: chat.id)
        }
        Divider()
        Button("Delete…", role: .destructive) { model.requestDelete(id: chat.id) }
            .disabled(model.isStreaming)
    }
}

struct ProjectChoices: View {
    @ObservedObject var model: ChatViewModel
    let chatID: String?

    var body: some View {
        Picker("Project", selection: Binding<UUID?>(
            get: { model.projects.project(for: chatID)?.id },
            set: { id in
                if let chatID { model.projects.move(chatID, to: id) }
                else if let id { Task { await model.newSession(in: id) } }
            }
        )) {
            Text("No project").tag(nil as UUID?)
            ForEach(model.projects.folders) { folder in
                Text(folder.name).tag(Optional(folder.id))
            }
        }.pickerStyle(.inline).labelsHidden()
    }
}

struct ProjectEditor: View {
    @ObservedObject var model: ChatViewModel
    var project: ChatProjects.Project?
    var onCreate: (UUID) -> Void = { _ in }
    @State private var name = ""
    @State private var selection = FolderSelection()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(project == nil ? "New project" : "Edit project", systemImage: "folder")
                .font(.title3.weight(.semibold))
            TextField("Project name", text: $name).textFieldStyle(.roundedBorder)
            let valid = model.projects.canName(name, excluding: project?.id)
            if !valid && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("That name is already in use.").foregroundStyle(.secondary)
            }
            FolderPicker(selection: $selection)
                .onChange(of: selection.folder) { folder in
                    guard name.isEmpty, let folder else { return }
                    switch folder {
                    case .local(let path), .remote(_, let path):
                        name = URL(fileURLWithPath: path).lastPathComponent
                    }
                }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(project == nil ? "Create" : "Save") {
                    if let project {
                        model.projects.rename(project.id, to: name)
                        model.projects.assign(selection.folder, to: project.id)
                    } else if let id = model.projects.create(name, folder: selection.folder) {
                        onCreate(id)
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!valid || !selection.valid)
            }
        }
        .padding(24).frame(width: 445)
        .onAppear {
            name = project?.name ?? ""
            selection = FolderSelection(project?.folder)
        }
    }
}
