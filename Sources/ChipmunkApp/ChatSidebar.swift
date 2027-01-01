import SwiftUI
import ChipmunkCore
import UniformTypeIdentifiers

struct ChatSidebar: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var history: ChatHistory
    let page: WorkspacePage
    let open: (WorkspacePage) -> Void
    let newChat: (UUID?) -> Void
    var quickSwitch: (() -> Void)? = nil
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var archivesOpen = false
    @State private var matches = [ConversationMatch]()
    @State private var searchingMessages = false
    @State private var searchLimit = 40
    @State private var exportIssue: String?
    @State private var sectionsOpen = true
    @State private var creatingSection = false
    @State private var sectionForChat: String?
    @State private var sectionForProject: UUID?
    @State private var creatingProjectInSection: UUID?
    @State private var dropTargetSection: UUID?
    @State private var unsectionedDropTarget = false
    @State private var editingSection: ChatSection?
    @State private var removingSection: ChatSection?
    @State private var sectionIssue: String?
    @State private var projectsOpen = true
    @State private var recentsOpen = true
    @State private var collapsed = Set<UUID>()
    @State private var editing: ChatProjects.Project?
    @State private var removing: ChatProjects.Project?
    @State private var creating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let projectDragType = UTType(exportedAs: "com.kdh462009.chipmunk.sidebar-project", conformingTo: .data)

    private var sidebarInk: Color {
        scheme == .dark ? .white.opacity(0.9) : .black.opacity(0.83)
    }

    var body: some View {
        let index = history.index
        let groups = model.projects.sections(model.sessions.filter { chat in
            switch index.sidebarLocation(chat.id, project: model.projects.project(for: chat.id)?.id) {
            case .recent, .project: return true
            default: return false
            }
        }, matching: "")
        let sectionChats = Dictionary(grouping: model.sessions.filter { chat in
            if case .section = index.sidebarLocation(chat.id, project: model.projects.project(for: chat.id)?.id) { return true }
            return false
        }, by: { index.section(for: $0.id)?.id })
        let sectionProjects = Dictionary(grouping: model.projects.folders, by: { index.section(forProject: $0.id)?.id })
        VStack(spacing: 0) {
            header
            if query.isEmpty {
                SidebarTools(model: model, page: page, open: open) { newChat(nil) }
            }

            // Sidebar-style Section headers add a second disclosure arrow on hover.
            List(selection: selection) {
                if query.isEmpty {
                    if !index.pins.subtracting(index.archived).isEmpty {
                        Text("Pinned").font(.callout.weight(.medium)).foregroundStyle(Color.readableSecondary)
                        ForEach(model.sessions.filter { index.pins.contains($0.id) && !index.archived.contains($0.id) }) { chat in chatRow(chat, indent: 0) }
                    }
                    HStack {
                        sectionToggle("Sections", open: $sectionsOpen)
                        Button { beginSectionCreation() } label: {
                            Image(systemName: "plus").foregroundStyle(Color.readableSecondary).frame(width: 22, height: 22)
                        }.buttonStyle(.plain).accessibilityLabel("New section").help("Create a personal sidebar section")
                            .disabled(history.loadFailed)
                    }
                    if sectionsOpen {
                        if index.sections.isEmpty {
                            Button { beginSectionCreation() } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: "rectangle.stack.badge.plus").foregroundStyle(theme.color).frame(width: 18)
                                    Text("New section").foregroundStyle(sidebarInk)
                                    Spacer()
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(history.loadFailed)
                        }
                        ForEach(index.sections) { section in
                            let chats = sectionChats[section.id] ?? []
                            let projects = sectionProjects[section.id] ?? []
                            customSectionRow(section, projectCount: projects.count, chatCount: chats.count)
                            if !section.collapsed {
                                projectGroup(projects, groups: groups, indent: 18)
                                ForEach(chats) { chat in chatRow(chat, indent: 22) }
                                if chats.isEmpty && projects.isEmpty {
                                    Text("Add or move a project, or a standalone chat")
                                        .font(.system(size: 12)).foregroundStyle(Color.readableSecondary)
                                        .padding(.leading, 18).lineLimit(2)
                                }
                            }
                        }
                        unsectionedProjectsRow
                        if projectsOpen {
                            let unsectioned = sectionProjects[nil] ?? []
                            projectGroup(unsectioned, groups: groups, indent: 18)
                            if unsectioned.isEmpty {
                                Button { beginProjectCreation() } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "folder.badge.plus").foregroundStyle(theme.color)
                                        Text("New project").foregroundStyle(sidebarInk)
                                        Spacer()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).padding(.leading, 18)
                            }
                        }
                    }
                    sectionToggle("Recents", open: $recentsOpen)
                    if recentsOpen {
                        ForEach(groups[nil] ?? []) { chat in chatRow(chat, indent: 0) }
                        if groups[nil] == nil {
                            Text("No recent chats")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if !index.archived.isEmpty {
                        sectionToggle("Archived", open: $archivesOpen)
                        if archivesOpen {
                            ForEach(model.sessions.filter { index.archived.contains($0.id) }) { chat in chatRow(chat, indent: 0) }
                        }
                    }
                } else {
                    searchResults
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 31)
            .onChange(of: model.current?.id) { id in
                if let id { revealChat(id) }
            }
            .onChange(of: model.projects) { projects in
                if let project = projects.project(for: model.current?.id) {
                    collapsed.remove(project.id)
                    sectionsOpen = true
                    if let section = history.index.section(forProject: project.id), section.collapsed {
                        _ = history.setSectionCollapsed(section.id, collapsed: false)
                    } else if history.index.section(forProject: project.id) == nil { projectsOpen = true }
                }
            }
            .task(id: SearchRequest(query: query, limit: searchLimit, ids: model.sessions.map(\.id),
                                    sections: model.sessions.map {
                                        history.index.effectiveSection(for: $0.id, project: model.projects.project(for: $0.id)?.id)?.name ?? ""
                                    })) {
                guard !query.isEmpty else { matches = []; searchingMessages = false; return }
                searchingMessages = true
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                let found = await model.searchConversations(query, limit: searchLimit + 1)
                guard !Task.isCancelled else { return }
                matches = found
                searchingMessages = false
            }
            .onChange(of: query) { _ in searchLimit = 40; matches = [] }
            .onChange(of: model.composerFocusRequest) { _ in endSearch() }
        }
        .alert("Couldn’t export this chat", isPresented: Binding(get: { exportIssue != nil },
               set: { if !$0 { exportIssue = nil } })) { Button("OK") { exportIssue = nil } }
               message: { Text(exportIssue ?? "") }
        .alert("Couldn’t update section", isPresented: Binding(get: { sectionIssue != nil },
               set: { if !$0 { sectionIssue = nil } })) { Button("OK") { sectionIssue = nil } }
               message: { Text(sectionIssue ?? "") }
        .sheet(isPresented: $creatingSection) {
            ChatSectionEditor(history: history, movingChat: sectionForChat.flatMap { id in
                model.sessions.contains(where: { $0.id == id }) ? id : nil
            }, movingProject: sectionForProject.flatMap { id in
                model.projects.folders.contains(where: { $0.id == id }) ? id : nil
            })
        }
        .sheet(item: $editingSection) { section in ChatSectionEditor(history: history, section: section) }
        .confirmationDialog("Remove section?", isPresented: Binding(
            get: { removingSection != nil }, set: { if !$0 { removingSection = nil } }
        ), titleVisibility: .visible, presenting: removingSection) { section in
            Button("Remove section", role: .destructive) {
                if !history.removeSection(section.id) { showSectionIssue() }
            }
        } message: { section in
            Text("Projects in “\(section.name)” move to Unsectioned projects; standalone chats return to Recents. Pinned and archived chats retain their status. No projects, chats or messages will be deleted.")
        }
        .sheet(isPresented: $creating) {
            ProjectEditor(model: model, destinationSection: creatingProjectInSection.flatMap { id in
                history.index.sections.first(where: { $0.id == id })?.name
            }, onCreate: { id in
                if let sectionID = creatingProjectInSection { changeProjectSection(of: id, to: sectionID) }
            })
        }
        .sheet(item: $editing) { project in ProjectEditor(model: model, project: project) }
        .confirmationDialog("Remove project?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { folder in
            Button("Remove project", role: .destructive) {
                model.projects.remove(folder.id)
                if !history.moveProjectToSection(folder.id, sectionID: nil) { showSectionIssue() }
            }
        } message: { folder in
            Text("Chats in “\(folder.name)” will move to Recents unless organized in a section, pinned or archived. All messages will be kept.")
        }
    }

    private struct SearchRequest: Equatable {
        let query: String
        let limit: Int
        let ids: [String]
        let sections: [String]
    }

    @ViewBuilder private var searchResults: some View {
        if searchingMessages {
            HStack { ProgressView().controlSize(.small); Text("Searching messages…") }.foregroundStyle(.secondary)
        } else if matches.isEmpty {
            Text("No matching chats").foregroundStyle(.secondary)
        }
        ForEach(matches.prefix(searchLimit)) { match in
            Button { visit(match) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: match.session.displayTitle).lineLimit(1).fontWeight(.medium)
                    if let text = match.excerpt {
                        Text(verbatim: text).font(.callout).foregroundStyle(Color.readableSecondary)
                            .lineLimit(3).multilineTextAlignment(.leading)
                    }
                    if history.index.archived.contains(match.id) {
                        Label("Archived", systemImage: "archivebox").font(.caption)
                    } else if let section = history.index.effectiveSection(for: match.id, project: model.projects.project(for: match.id)?.id) {
                        Label(section.name, systemImage: "rectangle.stack").font(.caption)
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(model.isStreaming)
            .contextMenu { chatActions(match.session) }
        }
        if matches.count > searchLimit {
            Button("Show more") { searchLimit += 40 }.buttonStyle(.link)
        }
    }

    /// Search may reopen the already-selected chat, so selection change
    /// alone cannot reveal its section or unsectioned project ancestor.
    private func revealChat(_ id: String) {
        let project = model.projects.project(for: id)?.id
        switch history.index.sidebarLocation(id, project: project) {
        case .archived:
            archivesOpen = true
        case .pinned:
            break
        case .project(let projectID):
            sectionsOpen = true
            collapsed.remove(projectID)
            if let section = history.index.section(forProject: projectID) {
                if section.collapsed { _ = history.setSectionCollapsed(section.id, collapsed: false) }
            } else {
                projectsOpen = true
            }
        case .section(let sectionID):
            sectionsOpen = true
            if let section = history.index.sections.first(where: { $0.id == sectionID }), section.collapsed {
                _ = history.setSectionCollapsed(sectionID, collapsed: false)
            }
        case .recent:
            recentsOpen = true
        }
    }

    private func visit(_ match: ConversationMatch) {
        guard !model.isStreaming else { return }
        revealChat(match.id)
        open(.chat)
        endSearch()
        Task { await model.openSession(id: match.id, messageID: match.messageID) }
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
                    .onSubmit { if !searchingMessages, let first = matches.first { visit(first) } }
            } else {
                if model.libraries?.isTemporary == true {
                    Label("Temporary", systemImage: "clock")
                        .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        .help("Separate library. Its data is removed when you quit normally.")
                } else {
                    Text("Chipmunk").font(.system(size: 17, weight: .semibold))
                }
                Spacer(minLength: 0)
                if let quickSwitch {
                    Button(action: quickSwitch) {
                        Image(systemName: "arrow.left.arrow.right").frame(width: 27, height: 28)
                    }.buttonStyle(WorkspaceButtonStyle())
                        .disabled(model.isGenerating || model.resetting || model.changingProvider || model.branchingChat
                                  || model.projectActions.busy || model.projectActions.waiting || history.loadFailed || !model.projects.valid)
                        .help("Switch Chat (⌥⌘J)").accessibilityLabel("Switch Chat")
                }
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
            .help(searching ? "Close search" : "Search chats")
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

    private func beginSectionCreation(movingChat: String? = nil, movingProject: UUID? = nil) {
        sectionForChat = movingChat
        sectionForProject = movingProject
        sectionsOpen = true
        creatingSection = true
    }

    private func beginProjectCreation(in sectionID: UUID? = nil) {
        creatingProjectInSection = sectionID
        sectionsOpen = true
        if sectionID == nil { projectsOpen = true }
        creating = true
    }

    private func changeProjectSection(of projectID: UUID, to sectionID: UUID?) {
        guard model.projects.folders.contains(where: { $0.id == projectID }), !model.resetting else { return }
        if history.moveProjectToSection(projectID, sectionID: sectionID) {
            sectionsOpen = true
            if let sectionID, let section = history.index.sections.first(where: { $0.id == sectionID }), section.collapsed {
                _ = history.setSectionCollapsed(sectionID, collapsed: false)
            } else if sectionID == nil { projectsOpen = true }
        } else { showSectionIssue() }
    }

    private func projectProvider(_ projectID: UUID) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.projectDragType.identifier, visibility: .ownProcess) { complete in
            complete(Data(projectID.uuidString.utf8), nil)
            return nil
        }
        return provider
    }

    private func acceptProjectDrop(_ providers: [NSItemProvider], sectionID: UUID?) -> Bool {
        guard !history.loadFailed, !model.resetting, providers.count == 1, let provider = providers.first,
              provider.hasItemConformingToTypeIdentifier(Self.projectDragType.identifier) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: Self.projectDragType.identifier) { data, _ in
            guard let data, data.count == 36, let value = String(data: data, encoding: .utf8),
                  let projectID = UUID(uuidString: value), projectID.uuidString == value else { return }
            Task { @MainActor in changeProjectSection(of: projectID, to: sectionID) }
        }
        return true
    }

    private func dropBinding(_ sectionID: UUID) -> Binding<Bool> {
        Binding(get: { dropTargetSection == sectionID }, set: { targeted in
            if targeted { dropTargetSection = sectionID }
            else if dropTargetSection == sectionID { dropTargetSection = nil }
        })
    }

    private var unsectionedProjectsRow: some View {
        HStack(spacing: 4) {
            sectionToggle("Unsectioned projects", open: $projectsOpen)
            Button { beginProjectCreation() } label: {
                Image(systemName: "plus").foregroundStyle(Color.readableSecondary).frame(width: 22, height: 22)
            }.buttonStyle(.plain).accessibilityLabel("New unsectioned project")
                .help("Create a project without a section")
        }.padding(.leading, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(unsectionedDropTarget ? theme.color.opacity(0.16) : .clear))
        .onDrop(of: [Self.projectDragType], isTargeted: $unsectionedDropTarget) { providers in
            acceptProjectDrop(providers, sectionID: nil)
        }
    }

    @ViewBuilder private func projectGroup(_ folders: [ChatProjects.Project],
                                           groups: [UUID?: [SessionSummary]], indent: CGFloat) -> some View {
        ForEach(folders) { folder in
            projectRow(folder, indent: indent)
            if !collapsed.contains(folder.id) {
                ForEach(groups[folder.id] ?? []) { chat in chatRow(chat, indent: indent + 17) }
            }
        }
    }

    private func showSectionIssue() {
        sectionIssue = history.issue ?? "This section changed or is no longer available. Please try again."
    }

    private func changeSection(of chatID: String, to sectionID: UUID?) {
        guard model.sessions.contains(where: { $0.id == chatID }) else { return }
        if history.moveToSection(chatID, sectionID: sectionID) {
            if let sectionID {
                sectionsOpen = true
                if let section = history.index.sections.first(where: { $0.id == sectionID }), section.collapsed {
                    _ = history.setSectionCollapsed(sectionID, collapsed: false)
                }
            }
        } else { showSectionIssue() }
    }

    private func customSectionRow(_ section: ChatSection, projectCount: Int, chatCount: Int) -> some View {
        HStack(spacing: 5) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    if !history.setSectionCollapsed(section.id, collapsed: !section.collapsed) { showSectionIssue() }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").foregroundStyle(Color.readableSecondary)
                        .font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(section.collapsed ? 0 : 90))
                        .accessibilityHidden(true)
                    Image(systemName: "rectangle.stack.fill").foregroundStyle(theme.color).accessibilityHidden(true)
                    Text(section.name).fontWeight(.medium).lineLimit(1).foregroundStyle(sidebarInk)
                    Spacer(minLength: 0)
                    Text("\(projectCount + chatCount)").font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.readableSecondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(section.name)
                .accessibilityValue("\(section.collapsed ? "Collapsed" : "Expanded"), \(projectCount) projects, \(chatCount) standalone chats")
                .help(section.collapsed ? "Expand \(section.name)" : "Collapse \(section.name)")
            Button { beginProjectCreation(in: section.id) } label: {
                Image(systemName: "plus").foregroundStyle(Color.readableSecondary).frame(width: 20, height: 22)
            }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("New project in \(section.name)")
                .help("Create a project inside this section")
            Menu { sectionActions(section) } label: {
                Image(systemName: "ellipsis").foregroundStyle(Color.readableSecondary).frame(width: 22, height: 22)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Options for section \(section.name)")
        }
        .background(RoundedRectangle(cornerRadius: 7).fill(dropTargetSection == section.id ? theme.color.opacity(0.16) : .clear))
        .onDrop(of: [Self.projectDragType], isTargeted: dropBinding(section.id)) { providers in
            acceptProjectDrop(providers, sectionID: section.id)
        }
        .contextMenu { sectionActions(section) }
        .disabled(history.loadFailed)
    }

    @ViewBuilder private func sectionActions(_ section: ChatSection) -> some View {
        Button { beginProjectCreation(in: section.id) } label: {
            Label("New project here…", systemImage: "folder.badge.plus")
        }
        if let id = model.current?.id {
            if let project = model.projects.project(for: id) {
                if history.index.section(forProject: project.id)?.id != section.id {
                    Button { changeProjectSection(of: project.id, to: section.id) } label: {
                        Label("Move current project here", systemImage: "folder")
                    }
                }
            } else if history.index.section(for: id)?.id != section.id {
                Button { changeSection(of: id, to: section.id) } label: {
                    Label("Move current chat here", systemImage: "arrow.down.right")
                }
            }
        }
        Button { editingSection = section } label: { Label("Rename section…", systemImage: "pencil") }
        Divider()
        Button(role: .destructive) { removingSection = section } label: { Label("Remove section…", systemImage: "trash") }
    }

    private func projectRow(_ folder: ChatProjects.Project, indent: CGFloat) -> some View {
        HStack(spacing: 5) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    if !collapsed.insert(folder.id).inserted { collapsed.remove(folder.id) }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").foregroundStyle(Color.readableSecondary).font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(collapsed.contains(folder.id) && query.isEmpty ? 0 : 90))
                        .accessibilityHidden(true)
                    Image(systemName: "folder.fill").foregroundStyle((folder.tint ?? .theme).color(in: theme))
                        .accessibilityHidden(true)
                    Text(folder.name).fontWeight(.medium).lineLimit(1).foregroundStyle(sidebarInk)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(folder.name)
                .accessibilityValue(collapsed.contains(folder.id) ? "Collapsed" : "Expanded")
                .help(collapsed.contains(folder.id) ? "Expand project \(folder.name)" : "Collapse project \(folder.name)")
            Button {
                newChat(folder.id)
            } label: {
                Image(systemName: "plus").foregroundStyle(Color.readableSecondary).frame(width: 23, height: 23)
            }
            .buttonStyle(WorkspaceButtonStyle()).disabled(model.isStreaming)
            .help("New chat in \(folder.name)").accessibilityLabel("New chat in \(folder.name)")
            Menu { projectActions(folder) } label: {
                Image(systemName: "ellipsis").foregroundStyle(Color.readableSecondary).frame(width: 20, height: 22)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Options for project \(folder.name)")
        }
        .padding(.leading, indent)
        .help(folder.folder?.label ?? folder.name)
        .onDrag { projectProvider(folder.id) }
        .contextMenu { projectActions(folder) }
    }

    @ViewBuilder private func projectActions(_ folder: ChatProjects.Project) -> some View {
            Button { newChat(folder.id) } label: { Label("New chat here", systemImage: "square.and.pencil") }
                .disabled(model.isStreaming)
            Button { editing = folder } label: { Label("Edit project…", systemImage: "pencil") }
            Menu("Move project to section") { projectSectionChoices(folder.id) }.disabled(history.loadFailed)
            Button { model.projects.toggleLocalOnly(folder.id) } label: {
                Label(folder.localOnly == true ? "Allow cloud previews" : "Block cloud models",
                      systemImage: folder.localOnly == true ? "cloud" : "icloud.slash")
            }.disabled(model.isStreaming)
            Divider()
            Button(role: .destructive) { removing = folder } label: { Label("Remove project…", systemImage: "trash") }
    }

    @ViewBuilder private func projectSectionChoices(_ projectID: UUID) -> some View {
        Button { changeProjectSection(of: projectID, to: nil) } label: {
            if history.index.section(forProject: projectID) == nil { Label("No section", systemImage: "checkmark") }
            else { Text("No section") }
        }
        ForEach(history.index.sections) { section in
            Button { changeProjectSection(of: projectID, to: section.id) } label: {
                if history.index.section(forProject: projectID)?.id == section.id { Label(section.name, systemImage: "checkmark") }
                else { Text(section.name) }
            }
        }
        Divider()
        Button { beginSectionCreation(movingProject: projectID) } label: {
            Label("New section…", systemImage: "plus")
        }
    }

    private func chatRow(_ chat: SessionSummary, indent: CGFloat) -> some View {
        let selected = page == .chat && model.current?.id == chat.id
        return HStack(spacing: 4) {
            if history.index.pins.contains(chat.id) {
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
            }
            Text(verbatim: chat.displayTitle).lineLimit(1)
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
        let pinned = history.index.pins.contains(chat.id)
        let archived = history.index.archived.contains(chat.id)
        Button { openWindow(id: ReferenceChatWindow.windowID, value: chat.id) } label: {
            Label("Open in reference window", systemImage: "rectangle.on.rectangle")
        }.disabled(model.resetting || model.changingProvider || model.branchingChat)
        Button { history.pin(chat.id) } label: {
            Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
        }
        Button { history.archive(chat.id) } label: {
            Label(archived ? "Unarchive" : "Archive", systemImage: archived ? "tray.and.arrow.up" : "archivebox")
        }
        Button {
            Task {
                do {
                    let snapshot = try await model.conversation(id: chat.id)
                    if !model.resetting { try model.exportConversation(snapshot) }
                } catch { exportIssue = error.localizedDescription }
            }
        } label: { Label("Export Markdown…", systemImage: "square.and.arrow.up") }
        Divider()
        Button { model.requestRename(id: chat.id) } label: { Label("Rename…", systemImage: "pencil") }.disabled(model.isStreaming)
        if let project = model.projects.project(for: chat.id) {
            Menu("Move project to section") { projectSectionChoices(project.id) }.disabled(history.loadFailed)
        } else {
            Menu("Move to section") {
            Button { changeSection(of: chat.id, to: nil) } label: {
                if history.index.section(for: chat.id) == nil { Label("No section", systemImage: "checkmark") }
                else { Text("No section") }
            }
            ForEach(history.index.sections) { section in
                Button { changeSection(of: chat.id, to: section.id) } label: {
                    if history.index.section(for: chat.id)?.id == section.id { Label(section.name, systemImage: "checkmark") }
                    else { Text(section.name) }
                }
            }
            Divider()
            Button { beginSectionCreation(movingChat: chat.id) } label: {
                Label("New section…", systemImage: "plus")
            }
        }.disabled(history.loadFailed)
        }
        Menu("Move to project") {
            ProjectChoices(model: model, chatID: chat.id)
        }
        Divider()
        Button(role: .destructive) { model.requestDelete(id: chat.id) } label: { Label("Delete…", systemImage: "trash") }
            .disabled(model.isStreaming)
    }
}

/// A section is only a sidebar organization choice; saving this editor
/// never changes a project's working folder, model policy or permissions.
struct ChatSectionEditor: View {
    @ObservedObject var history: ChatHistory
    var section: ChatSection?
    var movingChat: String?
    var movingProject: UUID?
    @State private var name = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceTheme) private var theme
    @FocusState private var focused: Bool

    private var valid: Bool { !history.loadFailed && history.index.canNameSection(name, excluding: section?.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 13) {
                Image(systemName: "rectangle.stack.fill").font(.system(size: 23))
                    .foregroundStyle(theme.color).frame(width: 48, height: 48)
                    .background(theme.color.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(section == nil ? "New section" : "Rename section")
                        .font(.system(size: 21, weight: .semibold, design: .rounded)).accessibilityAddTraits(.isHeader)
                    Text("Group projects and standalone chats in your sidebar. Working folders and permissions stay the same.")
                        .font(.system(size: 13)).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Section name").font(.system(size: 13, weight: .medium))
            TextField("e.g. Research", text: $name).font(.system(size: 14))
                .focused($focused).workspaceField(focused: focused).accessibilityLabel("Section name")
            if !valid && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Choose a unique name, up to 80 characters.").font(.callout).foregroundStyle(.orange)
            }
            if section == nil && (movingChat != nil || movingProject != nil) {
                Label(movingProject != nil ? "The selected project and its chats will be grouped here." : "The selected chat will be moved into this section.", systemImage: "arrow.down.right")
                    .font(.callout).foregroundStyle(Color.readableSecondary)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange) }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button(section == nil ? "Create section" : "Save name", action: save)
                    .keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary)).disabled(!valid)
            }
        }.padding(24).frame(width: 420)
        .onAppear { name = section?.name ?? ""; focused = true }
    }

    private func save() {
        guard valid else { return }
        let saved: Bool
        if let section { saved = history.renameSection(section.id, to: name) }
        else { saved = history.createSection(name, movingChat: movingChat, movingProject: movingProject) != nil }
        if saved { dismiss() }
        else { error = history.issue ?? "The section could not be saved. Please try another name." }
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
                let section = model.history.index.section(forProject: folder.id)?.name ?? "Unsectioned projects"
                Text(verbatim: "\(folder.name) · \(section)").tag(Optional(folder.id))
            }
        }.pickerStyle(.inline).labelsHidden()
    }
}

extension ChatProjects.Tint {
    func color(in theme: WorkspaceTheme) -> Color {
        switch self {
        case .theme: return theme.color
        case .red: return .red
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        }
    }
}

struct ProjectEditor: View {
    @ObservedObject var model: ChatViewModel
    var project: ChatProjects.Project?
    var destinationSection: String? = nil
    var onCreate: (UUID) -> Void = { _ in }
    @State private var name = ""
    @State private var tint = ChatProjects.Tint.theme
    @State private var selection = FolderSelection()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceTheme) private var theme
    @FocusState private var focused: Bool
    private var valid: Bool { model.projects.canName(name, excluding: project?.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 13) {
                Image(systemName: "folder.fill").font(.system(size: 22))
                    .foregroundStyle(tint.color(in: theme)).frame(width: 48, height: 48)
                    .background(tint.color(in: theme).opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(project == nil ? "New project" : "Edit project")
                        .font(.system(size: 21, weight: .semibold, design: .rounded)).accessibilityAddTraits(.isHeader)
                    Text("Keep related chats together in your sidebar.").foregroundStyle(Color.readableSecondary)
                    if project == nil {
                        Label {
                            Text(verbatim: destinationSection ?? "Unsectioned projects")
                                .lineLimit(2)
                        } icon: {
                            Image(systemName: "rectangle.stack")
                        }
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                        .accessibilityLabel("Create in \(destinationSection ?? "Unsectioned projects")")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Project name").font(.callout.weight(.medium))
                TextField("e.g. Weekend build", text: $name).font(.system(size: 14))
                    .focused($focused).workspaceField(focused: focused).accessibilityLabel("Project name")
                if !valid && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("A project already uses that name.").font(.callout).foregroundStyle(.orange)
                }
                HStack(spacing: 9) {
                    ForEach(ChatProjects.Tint.allCases, id: \.self) { option in
                        let color = option.color(in: theme)
                        Button { tint = option } label: {
                            Circle().fill(color).frame(width: 15, height: 15).padding(4)
                                .overlay(Circle().strokeBorder(color, lineWidth: tint == option ? 1.5 : 0))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain).help(option.rawValue.capitalized)
                        .accessibilityLabel("\(option.rawValue.capitalized) folder")
                        .accessibilityAddTraits(tint == option ? .isSelected : [])
                    }
                }
                .padding(.top, 2)
            }
            FolderPicker(selection: $selection, storage: ChatStorageNotice(model.libraries))
                .onChange(of: selection.folder) { folder in
                    guard name.isEmpty, let folder else { return }
                    switch folder {
                    case .local(let path), .remote(_, let path):
                        name = URL(fileURLWithPath: path).lastPathComponent
                    }
                }
            HStack(spacing: 9) {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button(project == nil ? "Create project" : "Save changes", action: save)
                    .keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                    .disabled(!valid || !selection.valid)
            }
        }
        .padding(26).frame(width: 478)
        .onAppear {
            name = project?.name ?? ""
            tint = project?.tint ?? .theme
            selection = FolderSelection(project?.folder)
            focused = true
        }
    }

    private func save() {
        guard valid, selection.valid else { return }
        if let project {
            model.projects.rename(project.id, to: name)
            model.projects.assign(selection.folder, to: project.id)
            model.projects.setTint(tint, for: project.id)
        } else if let id = model.projects.create(name, folder: selection.folder) {
            model.projects.setTint(tint, for: id)
            onCreate(id)
        } else { return }
        dismiss()
    }
}
