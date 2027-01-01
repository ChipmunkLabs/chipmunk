import SwiftUI
import AppKit

extension Artifact.Kind {
    var color: Color {
        switch self {
        case .document: return .warmAccent
        case .checklist: return .teal
        case .code: return .indigo
        }
    }
}

struct ArtifactsView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var library: ArtifactLibrary
    let back: () -> Void
    let settings: () -> Void
    @State private var query = ""
    @State private var newKind: Artifact.Kind?
    @State private var removing: Artifact?
    @State private var memo = false
    @State private var portableCandidate: PortableCandidate?
    @State private var packetCandidate: PacketCandidate?
    @State private var packetExport: PacketExport?
    @State private var importError: String?

    private struct PortableCandidate: Identifiable {
        let id = UUID()
        let copy: ArtifactPortableCopy
    }
    private struct PacketCandidate: Identifiable {
        let id = UUID()
        let packet: ArtifactPacket
    }
    private struct PacketExport: Identifiable {
        let id = UUID()
        let available: [Artifact]
    }
    @State private var filter = "All"
    @State private var projectFilter = ArtifactCollectionQuery.Project.all
    @State private var pinnedOnly = false
    @State private var order = ArtifactCollectionQuery.Order.recent
    @State private var tagFilter: String?
    @State private var organizing: Artifact?

    private var knownProjects: Set<UUID> { Set(model.projects.folders.map(\.id)) }

    private var matches: [Artifact] {
        ArtifactCollectionQuery(query: query, kind: Artifact.Kind(rawValue: filter),
                                project: projectFilter, pinnedOnly: pinnedOnly, order: order, tag: tagFilter)
            .matching(library.items, knownProjects: knownProjects)
    }

    private var projectLabel: String {
        switch projectFilter {
        case .all: return "All projects"
        case .unfiled: return "Unfiled"
        case .project(let id): return model.projects.folders.first { $0.id == id }?.name ?? "Removed project"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let message = library.issue {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if library.unsaved { Button("Try saving") { library.flush() } }
                    else if !library.loadFailed {
                        Button { library.clearIssue() } label: { Image(systemName: "xmark") }.accessibilityLabel("Dismiss")
                    }
                }
                .buttonStyle(ActionStyle(compact: true)).padding(11).background(Color.orange.opacity(0.13))
            }
            if let item = library.selected {
                ArtifactEditor(model: model, library: library, item: item, settings: settings,
                               remove: { removing = item }).id(item.id)
            } else { collection }
        }
        .sheet(isPresented: $memo) { MemoDraft(model: model, library: library) }
        .sheet(item: $organizing) { item in ArtifactMetadataSheet(original: item, library: library) }
        .sheet(item: $portableCandidate) { candidate in
            ArtifactPortableImportSheet(copy: candidate.copy, library: library)
        }
        .sheet(item: $packetCandidate) { candidate in
            ArtifactPacketImportSheet(packet: candidate.packet, library: library)
        }
        .sheet(item: $packetExport) { request in
            ArtifactPacketExportSheet(available: request.available, library: library, libraries: model.libraries)
        }
        .alert("Couldn’t open the artifact transfer", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
        .sheet(item: $newKind) { kind in
            NewArtifact(library: library, kind: kind, project: model.projects.project(for: model.current?.id))
        }
        .confirmationDialog("Delete this artifact?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("Delete artifact", role: .destructive) { library.delete(item.id) }
        } message: { item in
            Text("“\(item.displayTitle)” and its saved versions will be deleted. Original chats will stay intact.")
        }
        .onDisappear { library.flush() }
    }

    private var collection: some View {
        let items = matches
        let blocks = ChatArtifact.extract(from: model.current?.messages ?? [])
        return VStack(alignment: .leading, spacing: 0) {
            BackToChat(action: back).foregroundStyle(Color.readableSecondary).padding(.horizontal, 16).padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    HStack {
                        Text("Artifacts").font(.system(size: 28, weight: .semibold, design: .rounded))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Menu {
                            Button("Import portable artifact…", action: choosePortable)
                            Button("Import artifact packet…", action: choosePacket)
                            Divider()
                            Button("Export artifact packet…") { packetExport = PacketExport(available: items) }
                                .disabled(items.count < 2)
                        } label: { Label("Transfer", systemImage: "arrow.left.arrow.right") }
                            .menuStyle(.borderlessButton).fixedSize().disabled(library.loadFailed)
                            .help("Import a portable artifact or transfer a checked collection")
                        Button { memo = true } label: { Label("Memo", systemImage: "doc.on.doc") }
                            .buttonStyle(ActionStyle()).disabled(library.loadFailed)
                        Button { newKind = .document } label: { Label("New artifact", systemImage: "plus") }
                            .buttonStyle(ActionStyle(.primary)).disabled(library.loadFailed)
                    }
                    if library.items.isEmpty {
                        Text("Start a page here or save a reply from chat. Everything stays on this Mac.")
                            .font(.system(size: 14)).foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 12) {
                            ForEach(Artifact.Kind.allCases) { kind in
                                Button { newKind = kind } label: {
                                    VStack(alignment: .leading, spacing: 25) {
                                        Image(systemName: kind.symbol).font(.system(size: 22)).foregroundStyle(kind.color)
                                            .frame(height: 32)
                                        HStack {
                                            Text(kind.rawValue).fontWeight(.semibold)
                                            Spacer(minLength: 2)
                                            Image(systemName: "plus").foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(kind.color.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                                }.buttonStyle(WorkspaceButtonStyle(radius: 16))
                            }
                        }.disabled(library.loadFailed)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) {
                                categories.frame(width: 308)
                                Spacer()
                                search.frame(minWidth: 144, maxWidth: 230)
                            }
                            VStack(spacing: 10) { categories; search }
                        }
                        organizationFilters
                        if items.isEmpty {
                            Text("No matching artifacts.").foregroundStyle(Color.readableSecondary).padding(.vertical, 12)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 225), spacing: 13)], spacing: 13) {
                                ForEach(items) { item in card(item) }
                            }
                        }
                    }
                    if !blocks.isEmpty && query.isEmpty && (filter == "All" || filter == "Code") &&
                        projectFilter == .all && !pinnedOnly && tagFilter == nil {
                        Text("Code from this chat").font(.headline).padding(.top, 9)
                        ForEach(blocks) { block in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Label(block.language, systemImage: "chevron.left.forwardslash.chevron.right").font(.headline)
                                    Spacer()
                                    Button("Copy") { MessageClipboard.copy(block.code) }.buttonStyle(ActionStyle(.quiet, compact: true))
                                    Button("Save to library") {
                                        library.create(title: "\(block.language) snippet", body: block.code, kind: .code,
                                                       language: block.language,
                                                       projectID: model.projects.project(for: model.current?.id)?.id,
                                                       label: "Saved from chat")
                                    }.buttonStyle(ActionStyle(compact: true)).disabled(library.loadFailed)
                                }
                                ScrollView([.vertical, .horizontal]) {
                                    Text(verbatim: block.code).font(.system(.callout, design: .monospaced))
                                        .textSelection(.enabled).fixedSize()
                                }.frame(maxHeight: 190)
                            }
                            .padding(16).background(Color.primary.opacity(0.038), in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
                }
                .frame(maxWidth: 820).padding(.horizontal, 26).padding(.top, 14).padding(.bottom, 26)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func choosePortable() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.allowedContentTypes = [ArtifactPortableCopy.contentType]
        panel.prompt = "Review"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { portableCandidate = PortableCandidate(copy: try ArtifactPortableCopy.read(url)) }
        catch { importError = error.localizedDescription }
    }

    private func choosePacket() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.allowedContentTypes = [ArtifactPacket.contentType]
        panel.prompt = "Review packet"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { packetCandidate = PacketCandidate(packet: try ArtifactPacket.read(url)) }
        catch { importError = error.localizedDescription }
    }

    private var availableTags: [String] { ArtifactMetadata.availableTags(in: library.items) }

    private var organizationFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
            Menu {
                Button {
                    projectFilter = .all
                } label: {
                    if projectFilter == .all { Label("All projects", systemImage: "checkmark") }
                    else { Text("All projects") }
                }
                Button {
                    projectFilter = .unfiled
                } label: {
                    if projectFilter == .unfiled { Label("Unfiled or removed project", systemImage: "checkmark") }
                    else { Text("Unfiled or removed project") }
                }
                ForEach(model.projects.folders) { project in
                    Button {
                        projectFilter = .project(project.id)
                    } label: {
                        if projectFilter == .project(project.id) { Label(project.name, systemImage: "checkmark") }
                        else { Text(project.name) }
                    }
                }
            } label: { Label(projectLabel, systemImage: "folder").lineLimit(1) }
                .menuIndicator(.visible).fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $pinnedOnly) { Label("Pinned", systemImage: "pin") }.toggleStyle(.checkbox)
            Spacer(minLength: 2)
            Menu {
                ForEach(ArtifactCollectionQuery.Order.allCases, id: \.self) { item in
                    Button { order = item } label: {
                        if order == item { Label(item.rawValue, systemImage: "checkmark") }
                        else { Text(item.rawValue) }
                    }
                }
            } label: { Label(order.rawValue, systemImage: "arrow.up.arrow.down").lineLimit(1) }
                .menuIndicator(.visible).fixedSize(horizontal: false, vertical: true)
        }.font(.callout)
            .onChange(of: knownProjects) { projects in
                if case .project(let id) = projectFilter, !projects.contains(id) { projectFilter = .unfiled }
            }
            if !availableTags.isEmpty || tagFilter != nil {
                HStack {
                    Menu {
                        Button("All tags") { tagFilter = nil }
                        ForEach(availableTags, id: \.self) { tag in
                            Button {
                                tagFilter = tag
                            } label: {
                                if tagFilter.map(ArtifactMetadata.key) == ArtifactMetadata.key(tag) {
                                    Label(tag, systemImage: "checkmark")
                                } else { Text(tag) }
                            }
                        }
                    } label: { Label(tagFilter ?? "All tags", systemImage: "tag") }
                        .fixedSize()
                    if tagFilter != nil {
                        Button("Clear tag") { tagFilter = nil }.buttonStyle(.link)
                    }
                    Spacer()
                }.font(.callout)
            }
        }.onChange(of: availableTags) { tags in
            if let filter = tagFilter, !tags.contains(where: { ArtifactMetadata.key($0) == ArtifactMetadata.key(filter) }) {
                tagFilter = nil
            }
        }
    }

    private var categories: some View {
        WorkspaceTabs(options: ["All"] + Artifact.Kind.allCases.map(\.rawValue), selection: $filter, title: { $0 })
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search artifacts", text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }.padding(.horizontal, 11).frame(height: 34).background(Color.primary.opacity(0.05), in: Capsule())
    }

    private func card(_ item: Artifact) -> some View {
        let project = model.projects.folders.first { $0.id == item.projectID }
        return Button { library.select(item.id) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: item.kind.symbol).foregroundStyle(item.kind.color)
                    Text(item.kind == .code && !item.language.isEmpty ? item.language : item.kind.rawValue)
                        .font(.callout).foregroundStyle(Color.readableSecondary).lineLimit(1)
                    Spacer()
                    if item.pinned { Image(systemName: "pin.fill").foregroundStyle(Color.warmAccent) }
                    if library.revising == item.id { ProgressView().controlSize(.small) }
                    if library.proposal?.id == item.id { Text("Review edits").font(.caption).foregroundStyle(Color.warmAccent) }
                }
                Text(verbatim: item.displayTitle).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(verbatim: item.body.isEmpty ? "Empty" : String(item.body.prefix(220)))
                    .font(item.kind == .code ? .system(.callout, design: .monospaced) : .callout)
                    .foregroundStyle(Color.readableSecondary).lineLimit(3, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                if !item.tags.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "tag")
                        Text(item.tags.prefix(3).joined(separator: " · ")).lineLimit(1)
                    }.font(.caption).foregroundStyle(Color.readableSecondary)
                }
                Spacer(minLength: 0)
                HStack {
                    if let project { Label(project.name, systemImage: "folder").lineLimit(1) }
                    Spacer()
                    Text(item.modified, style: .relative).lineLimit(1)
                }.font(.caption).foregroundStyle(Color.readableSecondary)
            }
            .padding(17).frame(maxWidth: .infinity, minHeight: 173, alignment: .leading)
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Color.primary.opacity(0.1)))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 17)).help(item.displayTitle)
        .contextMenu {
            Button(item.pinned ? "Unpin" : "Pin") { library.pin(item.id) }
            Button("Duplicate") {
                library.create(title: item.displayTitle + " copy", body: item.body, kind: item.kind,
                               language: item.language, projectID: item.projectID, sources: item.sources)
            }
            Button("Organize tags & links…") { organizing = item }
                .disabled(library.revising == item.id || library.proposal?.id == item.id)
            Menu("Move to project") {
                Button("No project") { library.move(item, to: nil, knownProjects: knownProjects) }
                ForEach(model.projects.folders) { project in
                    Button(project.name) { library.move(item, to: project.id, knownProjects: knownProjects) }
                }
            }.disabled(library.revising == item.id || library.proposal?.id == item.id)
            Divider()
            Button("Delete…", role: .destructive) { removing = item }.disabled(library.revising == item.id)
        }
    }
}

extension Artifact.Kind: Identifiable {
    var id: String { rawValue }
}

private struct NewArtifact: View {
    @ObservedObject var library: ArtifactLibrary
    @State var kind: Artifact.Kind
    let project: ChatProjects.Project?
    @State private var name = ""
    @State private var language = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            SheetHeading(icon: kind.symbol, title: "New artifact", detail: project.map { "In \($0.name)" } ?? "Saved in your local library")
            WorkspaceTabs(options: Artifact.Kind.allCases, selection: $kind, title: { $0.rawValue }, symbol: { $0.symbol })
            TextField("Title", text: $name).focused($focused).workspaceField(focused: focused)
            if kind == .code { TextField("Language, e.g. Swift", text: $language).workspaceField() }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Create") {
                    library.create(title: name, body: kind == .checklist ? "- [ ] " : "", kind: kind,
                                   language: kind == .code ? language : "", projectID: project?.id)
                    dismiss()
                }.keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
            }
        }
        .padding(24).frame(width: 436).onAppear { focused = true }
    }
}
