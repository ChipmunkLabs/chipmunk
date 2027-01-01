import SwiftUI

struct PluginsView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var library: PluginLibrary
    let fromTeam: Bool
    let back: () -> Void
    @Binding var activityTarget: UUID?
    @State private var selectedActivity: UUID?
    @State private var query = ""
    @State private var inspecting: WorkspacePlugin?
    @State private var showingActivity = false
    @State private var showingCustom = false
    @State private var showingLocalAgenda = false
    @State private var issueProject: ChatProjects.Project?
    @State private var gmailDraftProject: ChatProjects.Project?
    private struct ExpandedSelection: Identifiable {
        let id = UUID()
        let project: ChatProjects.Project
        let kind: PluginWriteKind
    }
    @State private var expandedSelection: ExpandedSelection?
    @State private var selection: WorkspacePlugin?
    @State private var disconnecting: WorkspacePlugin?
    @State private var error: String?

    init(model: ChatViewModel, library: PluginLibrary, fromTeam: Bool, back: @escaping () -> Void,
         activityTarget: Binding<UUID?> = .constant(nil)) {
        self.model = model; self.library = library; self.fromTeam = fromTeam; self.back = back
        _activityTarget = activityTarget
    }

    private func openActivityTarget() {
        guard let id = activityTarget else { return }
        activityTarget = nil
        guard library.activity.contains(where: { $0.id == id }) else { return }
        selectedActivity = id; showingActivity = true
    }

    private var matches: [WorkspacePlugin] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorkspacePlugin.allCases.filter { q.isEmpty || "\($0.name) \($0.summary)".localizedStandardContains(q) }
    }

    private var pageContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            BackToChat(action: back, title: fromTeam ? "Back to MiniChips" : "Back to chat")
                .foregroundStyle(Color.readableSecondary).padding(.horizontal, 16).padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Plugins").font(.system(size: 28, weight: .semibold, design: .rounded))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { selectedActivity = nil; showingActivity = true } label: {
                            Image(systemName: "clock.arrow.circlepath").font(.system(size: 15, weight: .medium))
                        }.buttonStyle(ActionStyle(.secondary, compact: true))
                            .help("Plugin activity").accessibilityLabel("Plugin activity")
                        HStack(spacing: 7) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Search plugins", text: $query).textFieldStyle(.plain)
                            if !query.isEmpty {
                                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                            }
                        }
                        .padding(.horizontal, 12).frame(maxWidth: 210).frame(height: 32)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                    }
                    Text("Search your apps and choose what to add to a chat or MiniChips.")
                        .font(.system(size: 14)).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    NetworkNotice("Plugin search")
                    PluginProviderWriteJournalBanner(journal: library.providerWriteJournal)
                    if !library.allowProviderWrites {
                        Label("Provider writes require a persistent local library. Search remains available.", systemImage: "lock.shield")
                            .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let project = model.projects.project(for: model.current?.id) {
                        Label("Project access · \(project.name)", systemImage: "lock.shield")
                            .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).help(project.name)
                    }
                    if matches.isEmpty {
                        VStack(spacing: 10) {
                            Text("No matching plugins").font(.headline)
                            Button("Clear search") { query = "" }.buttonStyle(ActionStyle())
                        }
                        .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 306), spacing: 14)], spacing: 14) {
                            ForEach(matches) { plugin in card(plugin) }
                        }
                        .padding(.vertical, 6)
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Image(systemName: "puzzlepiece.extension").font(.title3)
                            Text("Custom local plugins").font(.headline)
                            Spacer()
                            Button("Manage custom plugins…") { showingCustom = true }
                                .buttonStyle(ActionStyle(.secondary))
                        }
                        Text("Add an MCP loopback server, discover tools, resources and prompt templates, and review exact scoped operations. Inspect durable audit receipts afterward.")
                            .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(15).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Image(systemName: "calendar.badge.checkmark").font(.title3)
                            Text("On this Mac · Calendar & Reminders").font(.headline)
                            Spacer()
                            Button("Open Calendar & Reminders…") { showingLocalAgenda = true }
                                .buttonStyle(ActionStyle(.secondary))
                        }
                        Text("Connect with Apple’s OS permission, review a selected calendar or list, and approve one new item at a time. No remote plugin account required.")
                            .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(15).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                    Label("Search access is read-only. Supported write actions are separately enabled per project and confirmed each time. No general write tool or new provider permissions.",
                          systemImage: "lock")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 780).padding(.horizontal, 26).padding(.top, 14).padding(.bottom, 30)
                .frame(maxWidth: .infinity)
            }
        }
    }

    var body: some View {
        pageContent.sheet(item: $issueProject) { project in
            PluginIssueWriteView(library: library, project: project.id, projectName: project.name)
        }
        .sheet(item: $gmailDraftProject) { project in
            PluginGmailDraftWriteView(library: library, project: project.id, projectName: project.name)
        }
        .sheet(item: $expandedSelection) { selection in
            PluginExpandedWriteView(library: library, project: selection.project.id, projectName: selection.project.name, kind: selection.kind)
        }
        .sheet(item: $inspecting) { PluginPermissionsView(plugin: $0, library: library, model: model) }
        .sheet(isPresented: $showingActivity) { PluginActivityView(library: library, target: selectedActivity, model: model) }
        .onAppear { openActivityTarget() }
        .onChange(of: activityTarget) { _ in openActivityTarget() }
        .sheet(isPresented: $showingLocalAgenda) { LocalAgendaView(model: model, fromTeam: fromTeam) }
        .sheet(isPresented: $showingCustom) { CustomMCPView(registry: library.customPlugins, model: model, fromTeam: fromTeam) }
        .sheet(item: $selection) { plugin in
            PluginSheet(model: model, library: library, plugin: plugin, toTeam: fromTeam, didInsert: back)
        }
        .confirmationDialog("Disconnect \(disconnecting?.name ?? "plugin")?", isPresented: Binding(
            get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }
        ), titleVisibility: .visible, presenting: disconnecting) { plugin in
            Button("Disconnect", role: .destructive) {
                Task {
                    do { try await library.disconnect(plugin) }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("This clears open results and removes any saved connection from Chipmunk. Drafts and your account at the service stay unchanged.")
        }
        .alert("Couldn’t disconnect", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    private func card(_ plugin: WorkspacePlugin) -> some View {
        let active = library.enabled.contains(plugin)
        let needsPermission = active && !library.canUse(plugin)
        let paused = library.paused.contains(plugin)
        let saved = library.isSaved(plugin)
        let verified = library.isVerified(plugin)
        let busy = library.changing.contains(plugin)
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Button { inspecting = plugin } label: { plugin.icon }
                    .buttonStyle(WorkspaceButtonStyle(radius: 10))
                    .accessibilityLabel("\(plugin.name) permissions").help("Tools and permissions")
                VStack(alignment: .leading, spacing: 3) {
                    Text(plugin.name).font(.system(size: 16, weight: .semibold))
                    if active || paused || saved {
                        HStack(spacing: 5) {
                            if active {
                                Circle().fill(verified ? Color.green : Color.secondary).frame(width: 6, height: 6)
                            } else {
                                Image(systemName: "lock.fill").font(.system(size: 10))
                            }
                            Text(paused ? "Paused" : active ? (verified ? "Connected" : "Configured") : "Saved")
                                .font(.caption).foregroundStyle(Color.readableSecondary)
                        }.help(library.label(plugin) ?? "Unlock in Keychain")
                    }
                }
                Spacer(minLength: 0)
                if busy { ProgressView().controlSize(.small) }
                let title = paused ? "Resume" : needsPermission ? "Allow…" : active ? "Search" : saved ? "Unlock" : "Connect"
                Button(title) {
                    if paused { library.setPaused(false, for: plugin) } else { selection = plugin }
                }
                    .buttonStyle(ActionStyle(active ? .primary : .secondary, compact: true))
                    .accessibilityLabel("\(title) \(plugin.name)")
                if active || paused || saved {
                    Menu {
                        if let label = library.label(plugin) { Text(verbatim: label) }
                        Text(library.destination(plugin))
                        if saved { Text("Saved in Keychain") }
                        Button("Tools and permissions…") { inspecting = plugin }
                        if let project = library.projectID, library.canUse(plugin) {
                            Button("Revoke project access") { library.setAllowed(false, plugin: plugin, project: project) }
                        }
                        if active { Button("Pause") { library.setPaused(true, for: plugin) } }
                        Divider()
                        Button("Disconnect…", role: .destructive) { disconnecting = plugin }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 20, height: 26)
                    }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                    .accessibilityLabel("\(plugin.name) options")
                }
            }
            if plugin == .github && library.supportsIssueCreation,
               let project = model.projects.folders.first(where: { $0.id == library.projectID }), library.canUse(.github) {
                Button("Create issue…") { issueProject = project }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(library.issueSending)
            }
            if plugin == .gmail && library.supportsGmailDraftCreation,
               let project = model.projects.folders.first(where: { $0.id == library.projectID }), library.canUse(.gmail) {
                Button("Create draft…") { gmailDraftProject = project }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(library.gmailDraftSending)
            }
            if let project = model.projects.folders.first(where: { $0.id == library.projectID }), library.canUse(plugin) {
                ForEach(PluginWriteKind.allCases.filter { $0.plugin == plugin && library.supportsExpandedWrite($0) }) { kind in
                    Button(kind.title + "…") { expandedSelection = .init(project: project, kind: kind) }
                        .buttonStyle(ActionStyle(.secondary, compact: true))
                        .disabled(library.expandedSending || library.expandedPreparing)
                }
            }
            Text(plugin.summary).font(.system(size: 13))
                .foregroundStyle(Color.readableSecondary).lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
            Button { inspecting = plugin } label: {
                Label("Tools and permissions", systemImage: "lock.shield")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.readableSecondary)
            }.buttonStyle(.plain)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.028), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Color.primary.opacity(0.09)))
        .disabled(busy)
    }
}

/// Launching a plugin never submits the current draft or starts a search.
struct PluginMenu: View {
    let model: ChatViewModel
    @ObservedObject var library: PluginLibrary
    var toTeam = false
    let manage: () -> Void
    let didInsert: () -> Void
    @State private var selection: WorkspacePlugin?

    var body: some View {
        let available = WorkspacePlugin.allCases.filter { library.enabled.contains($0) || library.isSaved($0) }
        Menu {
            ForEach(available) { plugin in
                Button { selection = plugin } label: {
                    let name = library.enabled.contains(plugin) ? plugin.name : "Unlock \(plugin.name)…"
                    Label(name, systemImage: plugin.symbol)
                }
            }
            if !available.isEmpty { Divider() }
            Button("Manage plugins…", action: manage)
        } label: {
            Image(systemName: "puzzlepiece").font(.system(size: 16, weight: .medium))
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(toTeam ? 0 : 0.06), in: Circle())
        }
        .menuStyle(.button).buttonStyle(WorkspaceButtonStyle(radius: 16)).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Plugins").help("Plugins")
        .sheet(item: $selection) { plugin in
            PluginSheet(model: model, library: library, plugin: plugin, toTeam: toTeam, didInsert: didInsert)
        }
    }
}

private struct PluginActivityView: View {
    @ObservedObject var library: PluginLibrary
    var target: UUID? = nil
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showReceipts = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Plugin activity").font(.title2.bold())
                Spacer()
                if !showReceipts {
                    Button("Clear recent") { library.clearActivity() }.buttonStyle(ActionStyle()).disabled(library.activity.isEmpty)
                }
            }
            Picker("Plugin history", selection: $showReceipts) {
                Text("Recent activity").tag(false)
                Text("Provider write receipts").tag(true)
            }.pickerStyle(.segmented)
            if showReceipts {
                PluginProviderWriteJournalView(journal: library.providerWriteJournal, project: library.projectID,
                                               scopeIsCurrent: { !model.resetting && model.plugins === library && library.projectID == $0 }, destinationPolicy: { url in
                                                   try model.libraries?.checkDestination(url)
                                               })
            } else {
            Text("The last 100 events on this Mac clear when you quit. Queries, results and account details stay out of this log.")
                .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if library.activity.isEmpty {
                Text("No activity yet").frame(maxWidth: .infinity, minHeight: 90).foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(library.activity) { item in
                                HStack(spacing: 12) {
                                    Image(systemName: item.plugin.symbol).frame(width: 18)
                                    Text(item.plugin.name).font(.headline)
                                    Text(item.event)
                                    Spacer()
                                    Text(item.time, style: .time).foregroundStyle(.secondary)
                                }.padding(5)
                                    .background(Color.primary.opacity(target == item.id ? 0.10 : 0),
                                                in: RoundedRectangle(cornerRadius: 6)).id(item.id)
                            }
                        }.padding(6)
                    }.onAppear { if let target { proxy.scrollTo(target, anchor: .center) } }
                }.frame(height: 245)
            }
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.primary)) }
        }.padding(24).frame(width: 470)
    }
}
