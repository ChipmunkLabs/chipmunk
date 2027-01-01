import AppKit
import SwiftUI

struct ArtifactEditor: View {
    enum Tab: String, CaseIterable { case edit = "Edit", split = "Split", preview = "Preview", history = "History" }
    @ObservedObject var model: ChatViewModel
    @ObservedObject var library: ArtifactLibrary
    let item: Artifact
    let settings: () -> Void
    let remove: () -> Void
    @State private var tab = Tab.edit
    @State private var request = ""
    @State private var exportError: String?
    @State private var evidence = false
    @State private var exportingPortable = false
    @State private var exportingPDF = false
    @State private var organizing: Artifact?
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var copied = false
    @State private var nativeSelection: NSRange?
    @State private var jump: ArtifactEditorJump?
    @State private var targeting: ArtifactSelection?
    @State private var find = false
    @State private var query = ""
    @State private var matchIndex: Int?
    @State private var caseSensitive = false
    @State private var outline = false
    @State private var reviewSelection = false
    @State private var editingTable: TableRequest?
    private struct TableRequest: Identifiable {
        let id = UUID()
        let original: Artifact
        let snapshot: ArtifactTableSnapshot?
    }
    @FocusState private var requesting: Bool

    private var working: Bool { library.revising == item.id }
    private var proposed: ArtifactLibrary.Proposal? { library.proposal.flatMap { $0.id == item.id ? $0 : nil } }
    private var source: Binding<String> {
        Binding(get: { library.items.first { $0.id == item.id }?.body ?? item.body },
                set: { if library.selectedID == item.id { library.edit(item.id, body: $0) } })
    }
    private var selectedSpan: ArtifactSelection? {
        guard let nativeSelection else { return nil }
        return try? ArtifactSelection(artifact: item, range: nativeSelection)
    }
    private var selectionValid: Bool { targeting.map { $0.matches(item) } ?? true }
    private var outlineHeadings: [ArtifactOutline.Heading] {
        item.kind == .code ? [] : ArtifactOutline.headings(in: item.body)
    }
    private var outgoing: [Artifact] {
        item.relatedIDs.compactMap { id in library.items.first { $0.id == id } }
    }
    private var incoming: [Artifact] {
        library.items.filter { $0.relatedIDs.contains(item.id) && $0.id != item.id }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    private var searchRanges: [NSRange] {
        ArtifactOutline.matches(query, in: item.body, caseSensitive: caseSensitive)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let proposal = proposed {
                if let selected = proposal.selection, let replacement = proposal.replacement {
                    DisclosureGroup("Inspect selected text and replacement", isExpanded: $reviewSelection) {
                        HStack(alignment: .top, spacing: 12) {
                            exactReview("Original selection", text: selected.text)
                            exactReview("Proposed replacement", text: replacement)
                        }.padding(.top, 8)
                    }.padding(12)
                    Divider()
                }
                DiffViewer(files: proposal.diff.files).id(proposal.diff.id)
                Divider()
                if let sources = item.sources {
                    let before = MemoSource.needsReview(proposal.original, count: sources.count).count
                    let after = MemoSource.needsReview(proposal.revised, count: sources.count).count
                    Label("Numeric citation review: \(before) → \(after) lines needing attention. Verify claims against the saved sources after applying.",
                          systemImage: "text.book.closed")
                        .font(.caption).foregroundStyle(after > before ? Color.orange : Color.readableSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 8)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(proposal.selection == nil ? "Suggested changes" : "Selected-text changes").font(.headline)
                        if let selected = proposal.selection {
                            Text("Only the selected \(selected.text.count) characters can change.").font(.caption)
                                .foregroundStyle(Color.readableSecondary)
                        }
                    }
                    Spacer()
                    Button("Discard") {
                        if library.finishProposal(apply: false) { targeting = nil }
                    }.buttonStyle(ActionStyle())
                    Button("Apply changes") {
                        if library.finishProposal(apply: true) {
                            request = ""
                            targeting = nil
                            tab = .preview
                        }
                    }.buttonStyle(ActionStyle(.primary))
                }.padding(16)
            } else if tab == .history {
                RevisionBrowser(library: library, item: item, libraries: model.libraries) { tab = .edit }
            } else {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Image(systemName: item.kind.symbol).foregroundStyle(item.kind.color)
                        Text(item.kind.rawValue).font(.callout)
                        if let sources = item.sources {
                            Button("Sources · \(sources.count)") { evidence = true }.buttonStyle(.link)
                        }
                        if !item.language.isEmpty { Text(verbatim: item.language).lineLimit(1) }
                        if let id = item.projectID {
                            Label(model.projects.folders.first(where: { $0.id == id })?.name ?? "Removed project",
                                  systemImage: "folder").lineLimit(1)
                        }
                        Spacer()
                        Text(library.unsaved ? (library.issue == nil ? "Saving…" : "Unsaved") : "Saved on this Mac").font(.caption)
                    }
                    .foregroundStyle(Color.readableSecondary)
                    Group {
                        if tab == .preview {
                            Text(verbatim: item.displayTitle).lineLimit(2).textSelection(.enabled)
                        } else {
                            TextField("Untitled", text: Binding(get: { item.title }, set: { library.edit(item.id, title: $0) }))
                                .textFieldStyle(.plain).accessibilityLabel("Artifact title").disabled(working)
                        }
                    }.font(.system(size: 25, weight: .semibold, design: .rounded))
                    if !item.tags.isEmpty || !item.relatedIDs.isEmpty || !incoming.isEmpty {
                        organizationSummary
                    }
                    if tab != .preview { editingTools }
                    workspace
                    HStack(spacing: 10) {
                        Text(item.kind == .code ? "\(item.body.components(separatedBy: "\n").count) lines" :
                             "\(item.body.split(whereSeparator: \.isWhitespace).count) words")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                        if item.kind == .checklist && (tab == .edit || tab == .split) {
                            Button { library.edit(item.id, body: item.body + "\n- [ ] ") } label: {
                                Label("Add item", systemImage: "plus")
                            }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(working)
                        }
                        Spacer()
                        Button("Save version") { library.checkpoint(item.id) }
                            .buttonStyle(ActionStyle(compact: true)).keyboardShortcut("s")
                            .disabled(!item.hasChanges || working)
                    }
                    assistant
                }
                .padding(.horizontal, 24).padding(.vertical, 17)
                .frame(maxWidth: tab == .split ? 1250 : 860).frame(maxWidth: .infinity)
            }
        }
        .onAppear { if !item.body.isEmpty && item.body != "- [ ] " { tab = .preview } }
        .onChange(of: item.revisionNumber) { _ in
            nativeSelection = nil
            jump = nil
            matchIndex = nil
        }
        .onChange(of: tab) { next in
            if next == .preview || next == .history { nativeSelection = nil; jump = nil }
        }
        .onDisappear { library.flush() }
        .sheet(item: $organizing) { captured in
            ArtifactMetadataSheet(original: captured, library: library)
        }
        .sheet(item: $editingTable) { request in
            ArtifactTableEditorSheet(original: request.original, snapshot: request.snapshot,
                                     library: library, libraries: model.libraries)
        }
        .sheet(isPresented: $exportingPDF) {
            ArtifactPDFExportSheet(item: item, libraries: model.libraries)
        }
        .sheet(isPresented: $exportingPortable) {
            ArtifactPortableExportSheet(item: item, libraries: model.libraries)
        }
        .sheet(isPresented: $evidence) {
            if let notes = item.sources { MemoEvidence(item: item, notes: notes) }
        }
        .alert("Couldn’t complete this action", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Button { library.select(nil) } label: { Label("Artifacts", systemImage: "chevron.left") }
                .buttonStyle(ActionStyle(.quiet, compact: true))
            Spacer(minLength: 0)
            if proposed == nil {
                WorkspaceTabs(options: Tab.allCases, selection: $tab, title: { $0.rawValue })
                    .frame(maxWidth: 308).disabled(working)
            }
            Spacer(minLength: 0)
            Button { copied = MessageClipboard.copy(item.body) } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 27, height: 29)
            }.buttonStyle(WorkspaceButtonStyle()).help("Copy content").accessibilityLabel("Copy content")
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                if !Task.isCancelled { copied = false }
            }
            if !item.body.isEmpty {
                AskChipButton(chip: model.chip, title: item.displayTitle, text: item.body)
            }
            Menu {
                Button { library.pin(item.id) } label: {
                    Label(item.pinned ? "Unpin" : "Pin", systemImage: item.pinned ? "pin.slash" : "pin")
                }
                Button { organizing = item } label: { Label("Organize tags & links…", systemImage: "tag") }
                    .disabled(working || proposed != nil)
                Menu("Move to project") {
                    Button("No project") {
                        library.move(item, to: nil, knownProjects: Set(model.projects.folders.map(\.id)))
                    }
                    ForEach(model.projects.folders) { project in
                        Button {
                            library.move(item, to: project.id, knownProjects: Set(model.projects.folders.map(\.id)))
                        } label: {
                            if item.projectID == project.id { Label(project.name, systemImage: "checkmark") }
                            else { Text(project.name) }
                        }
                    }
                }.disabled(working || proposed != nil)
                if item.kind != .code {
                    Menu("Tables") {
                        Button("Insert new or import CSV…") { editingTable = TableRequest(original: item, snapshot: nil) }
                        ForEach(ArtifactTableSnapshot.tables(in: item)) { table in
                            Button(table.label) { editingTable = TableRequest(original: item, snapshot: table) }
                        }
                    }.disabled(working || proposed != nil)
                }
                Button(action: export) { Label("Export text…", systemImage: "square.and.arrow.up") }
                Button { exportingPortable = true } label: { Label("Export portable artifact…", systemImage: "doc.badge.arrow.up") }
                Button { exportingPDF = true } label: { Label("Export reading PDF…", systemImage: "doc.richtext") }
                Button { handoff(sources: false) } label: { Label("Draft a MiniChips review", systemImage: "person.2") }
                    .disabled(item.body.isEmpty)
                if item.sources != nil {
                    Button("Draft team review with source copies") { handoff(sources: true) }
                }
                Button {
                    library.create(title: item.displayTitle + " copy", body: item.body, kind: item.kind,
                                   language: item.language, projectID: item.projectID, sources: item.sources)
                } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                Divider()
                Button(role: .destructive, action: remove) { Label("Delete…", systemImage: "trash") }.disabled(working)
            } label: { Image(systemName: "ellipsis").frame(width: 27, height: 29) }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(WorkspaceButtonStyle()).fixedSize()
            .accessibilityLabel("Artifact options")
        }
        .padding(.horizontal, 12).frame(height: 54)
    }

    @ViewBuilder private var assistant: some View {
        if let other = library.proposal, other.id != item.id {
            Button("Review pending edits in another artifact") { library.select(other.id) }.buttonStyle(.link)
        } else if model.models.isEmpty {
            Button("Connect a local model to suggest edits", action: settings).buttonStyle(.link)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                if let targeting {
                    HStack(spacing: 8) {
                        Label(selectionValid ? "Selected text only · \(targeting.text.count) characters" : "Selection changed · select again",
                              systemImage: selectionValid ? "selection.pin.in.out" : "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(selectionValid ? Color.readableSecondary : Color.orange)
                        Spacer()
                        Button("Clear selection scope") { self.targeting = nil }.buttonStyle(.link)
                            .disabled(working)
                    }
                    Text(verbatim: targeting.text).font(.caption.monospaced())
                        .lineLimit(2).foregroundStyle(Color.readableSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(7).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                }
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.stars").foregroundStyle(Color.warmAccent)
                    if working {
                    Text("Preparing changes…").foregroundStyle(Color.readableSecondary)
                    Spacer()
                    ProgressView().controlSize(.small)
                    Button("Stop") { model.stopWorkspaceTask(for: .artifacts) }.buttonStyle(ActionStyle(compact: true))
                } else {
                        TextField(targeting == nil ? "Ask for a whole-artifact edit" : "How should this selection change?", text: $request)
                            .textFieldStyle(.plain).focused($requesting).onSubmit { requestRevision() }
                        Button(targeting == nil ? "Suggest edits" : "Suggest selection") { requestRevision() }
                            .buttonStyle(ActionStyle(.primary, compact: true))
                            .disabled(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.canPickModel || !selectionValid)
                    }
                }
                .help(targeting == nil ? "Send the current text and your edit request to \(model.selectedModel). Review changes before applying." :
                      "Send only the selected text and request to \(model.selectedModel). The rest of your artifact is not sent.")
                .padding(.leading, 13).padding(.trailing, 8).frame(height: 46)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var organizationSummary: some View {
        HStack(spacing: 9) {
            if !item.tags.isEmpty {
                Button { organizing = item } label: {
                    Label(item.tags.joined(separator: " · "), systemImage: "tag").lineLimit(1)
                }.buttonStyle(.link).disabled(working)
            }
            Spacer(minLength: 2)
            if !item.relatedIDs.isEmpty || !incoming.isEmpty {
                Menu {
                    if !outgoing.isEmpty {
                        Section("Related from this artifact") {
                            ForEach(outgoing) { target in
                                Button(target.displayTitle) { library.select(target.id) }
                            }
                        }
                    }
                    if !incoming.isEmpty {
                        Section("Linked here from") {
                            ForEach(incoming) { source in
                                Button(source.displayTitle) { library.select(source.id) }
                            }
                        }
                    }
                    if item.relatedIDs.count > outgoing.count {
                        Text("\(item.relatedIDs.count - outgoing.count) removed artifact link(s)")
                    }
                    Button("Edit tags & links…") { organizing = item }.disabled(working)
                } label: { Label("Related · \(Set(outgoing.map(\.id) + incoming.map(\.id)).count)", systemImage: "link") }
                    .menuStyle(.borderlessButton).help("Open a related artifact or inspect backlinks")
            }
        }.font(.caption).foregroundStyle(Color.readableSecondary)
    }

    private func exactReview(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold))
            Text("\(text.utf8.count) bytes · \(text.components(separatedBy: "\r\n").count - 1) CRLF endings")
                .font(.caption2).foregroundStyle(Color.readableSecondary)
            ScrollView {
                Text(verbatim: text).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 115)
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
    }

    private func requestRevision() {
        guard selectionValid, !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              model.canPickModel else { return }
        library.revise(request, model: model, selection: targeting)
    }

    private var editor: some View {
        ArtifactNativeEditor(text: source, selection: $nativeSelection, jump: jump, editable: !working,
                             code: item.kind == .code,
                             reportLimit: { exportError = "This edit exceeds 256 KB. Use a shorter excerpt." })
            .overlay(alignment: .topLeading) {
                if item.body.isEmpty {
                    Text(item.kind == .code ? "Start writing code…" : "Start writing in Markdown…")
                        .foregroundStyle(Color.readablePlaceholder).font(.system(size: 15))
                        .padding(.leading, 7).padding(.top, 8).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private var preview: some View {
        ArtifactPreview(item: item) { task, checked in
            do { try library.setChecklistTask(task, checked: checked, original: item) }
            catch { exportError = error.localizedDescription }
        }.disabled(working)
    }

    @ViewBuilder private var workspace: some View {
        if tab == .preview { preview }
        else if tab == .split {
            HSplitView {
                VStack(alignment: .leading, spacing: 5) {
                    Text("SOURCE").font(.caption2.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                    editor
                }.frame(minWidth: 190, idealWidth: 350, maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 5) {
                    Text("PREVIEW").font(.caption2.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                    preview
                }.padding(.leading, 9).frame(minWidth: 190, idealWidth: 350, maxWidth: .infinity)
            }
        } else { editor }
    }

    private var editingTools: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Button { find.toggle() } label: { Label("Find", systemImage: "magnifyingglass") }
                    .buttonStyle(ActionStyle(.quiet, compact: true))
                if item.kind != .code {
                    Button { outline.toggle() } label: { Label("Outline", systemImage: "list.bullet.indent") }
                        .buttonStyle(ActionStyle(.quiet, compact: true)).popover(isPresented: $outline) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Document outline").font(.headline).padding(.bottom, 5)
                                    if outlineHeadings.isEmpty { Text("Add Markdown headings to navigate your document.").font(.caption) }
                                    ForEach(outlineHeadings) { heading in
                                        Button {
                                            outline = false
                                            go(to: heading.range)
                                        } label: {
                                            Text(heading.title).lineLimit(2).multilineTextAlignment(.leading)
                                                .padding(.leading, CGFloat(heading.level - 1) * 10)
                                                .frame(maxWidth: .infinity, alignment: .leading).padding(5)
                                        }.buttonStyle(WorkspaceButtonStyle(radius: 6))
                                    }
                                }.padding(12)
                            }.frame(width: 278, height: min(330, CGFloat(max(2, outlineHeadings.count + 1)) * 34 + 20))
                        }
                }
                Spacer(minLength: 4)
                Button {
                    if let selectedSpan { targeting = selectedSpan; requesting = true }
                } label: {
                    Label("Edit selection", systemImage: "wand.and.stars")
                }.buttonStyle(ActionStyle(compact: true)).disabled(selectedSpan == nil || working)
                    .help("Send only the selected text for a reviewed edit")
            }
            if find {
                HStack(spacing: 6) {
                    TextField("Find text", text: $query).textFieldStyle(.plain)
                        .onSubmit { moveMatch(forward: true) }
                    Text(query.isEmpty ? "" : searchRanges.isEmpty ? "No matches" :
                         "\((matchIndex ?? -1) + 1) / \(searchRanges.count)\(searchRanges.count == 1000 ? "+" : "")")
                        .font(.caption).foregroundStyle(Color.readableSecondary).monospacedDigit()
                    Button { caseSensitive.toggle(); matchIndex = nil } label: { Text("Aa") }
                        .buttonStyle(ActionStyle(caseSensitive ? .primary : .quiet, compact: true))
                        .help("Match case").accessibilityLabel("Match case")
                    Button { moveMatch(forward: false) } label: { Image(systemName: "chevron.up") }
                        .disabled(searchRanges.isEmpty).accessibilityLabel("Previous match")
                    Button { moveMatch(forward: true) } label: { Image(systemName: "chevron.down") }
                        .disabled(searchRanges.isEmpty).accessibilityLabel("Next match")
                    Button { find = false } label: { Image(systemName: "xmark") }.accessibilityLabel("Close find")
                }.buttonStyle(ActionStyle(.quiet, compact: true))
                    .padding(8).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                    .onChange(of: query) { _ in matchIndex = nil }
            }
        }.disabled(working)
    }

    private func go(to range: NSRange) {
        nativeSelection = range
        jump = ArtifactEditorJump(original: item.body, range: range)
    }

    private func moveMatch(forward: Bool) {
        let ranges = searchRanges
        guard !ranges.isEmpty else { return }
        let next = ((matchIndex ?? (forward ? -1 : 0)) + (forward ? 1 : ranges.count - 1) + ranges.count) % ranges.count
        matchIndex = next
        go(to: ranges[next])
    }

    private func handoff(sources: Bool) {
        do {
            try model.stageTeamReview(item, includeSources: sources)
            navigate(.team)
        } catch { exportError = error.localizedDescription }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.exportName
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.libraries?.checkDestination(url)
            try PrivateFile.write(Data(item.body.utf8), to: url)
        }
        catch { exportError = error.localizedDescription }
    }
}

private struct ArtifactPreview: View {
    let item: Artifact
    let toggle: (ArtifactChecklist.TaskItem, Bool) -> Void
    enum TaskFilter: String, CaseIterable { case all = "All", open = "Open", done = "Done" }
    @State private var filter = TaskFilter.all

    var body: some View {
        ScrollView {
            Group {
                if item.body.isEmpty {
                    Text("Switch to Edit to start writing.").foregroundStyle(.secondary)
                } else if item.kind == .code {
                    Text(verbatim: item.body).font(.system(size: 14, design: .monospaced)).textSelection(.enabled)
                } else if item.kind == .checklist {
                    let rows = ArtifactChecklist.rows(in: item.body)
                    let tasks = rows.compactMap(\.task)
                    let checked = tasks.filter(\.checked).count
                    LazyVStack(alignment: .leading, spacing: 11) {
                        if !tasks.isEmpty {
                            HStack {
                                Text("\(checked) of \(tasks.count) complete").font(.callout.weight(.semibold))
                                Spacer()
                                ProgressView(value: Double(checked), total: Double(tasks.count)).frame(maxWidth: 120)
                            }
                            WorkspaceTabs(options: TaskFilter.allCases, selection: $filter, title: { $0.rawValue })
                                .frame(maxWidth: 235)
                        }
                        ForEach(rows) { row in
                            if let task = row.task {
                                if filter == .all || (filter == .done && task.checked) || (filter == .open && !task.checked) {
                                    Toggle(isOn: Binding(get: { task.checked }, set: { toggle(task, $0) })) {
                                        Text(verbatim: task.title.isEmpty ? "Untitled task" : task.title).strikethrough(task.checked)
                                            .foregroundStyle(task.checked ? Color.readableSecondary : Color.primary)
                                    }.toggleStyle(.checkbox)
                                }
                            } else { Text(verbatim: row.text).textSelection(.enabled) }
                        }
                    }
                } else {
                    MarkdownView(content: item.body).equatable().textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
        }
    }
}

private struct RevisionBrowser: View {
    @ObservedObject var library: ArtifactLibrary
    let item: Artifact
    let libraries: LibraryLocations?
    let restored: () -> Void
    @State private var selected: UUID?
    @State private var comparing = false
    @State private var confirming = false
    @State private var restoreRequest: RestoreRequest?
    private struct RestoreRequest {
        let artifact: Artifact
        let revision: UUID
    }
    @State private var exportIssue: String?

    var body: some View {
        if let version = item.revisions.first(where: { $0.id == selected }) ?? item.revisions.last {
            VStack(spacing: 0) {
                HStack {
                    WorkspaceChoice(label: "Saved versions", icon: "clock.arrow.circlepath",
                                    values: item.revisions.reversed().map(\.id),
                                    selection: Binding(get: { version.id }, set: { selected = $0 }), title: { id in
                        guard let v = item.revisions.first(where: { $0.id == id }) else { return "" }
                        return "\(v.label) · \(v.created.formatted(date: .abbreviated, time: .shortened))"
                    })
                    Spacer()
                    Button {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = item.exportName
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        do {
                            try libraries?.checkDestination(url)
                            try PrivateFile.write(Data(version.body.utf8), to: url)
                        }
                        catch { exportIssue = error.localizedDescription }
                    } label: { Image(systemName: "square.and.arrow.up").frame(width: 24, height: 24) }
                    .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Export this version").help("Export this version")
                    .alert("Couldn’t export", isPresented: Binding(get: { exportIssue != nil },
                           set: { if !$0 { exportIssue = nil } })) { Button("OK") {} } message: { Text(exportIssue ?? "") }
                    Button(comparing ? "Read" : "Compare") { comparing.toggle() }
                        .buttonStyle(ActionStyle(compact: true)).disabled(item.body == version.body && !comparing)
                    Button("Restore") {
                        restoreRequest = RestoreRequest(artifact: item, revision: version.id)
                        confirming = true
                    }.buttonStyle(ActionStyle(.primary, compact: true))
                        .disabled(version.body.utf8.elementsEqual(item.body.utf8) &&
                                  version.title.utf8.elementsEqual(item.title.utf8))
                }.padding(14)
                Divider()
                if comparing && version.body != item.body {
                    if let patch = try? ReviewPatch.compare(version.body, item.body, name: item.displayTitle) {
                        DiffViewer(files: patch.files).id(version.id)
                    } else { Text("This version is too large to compare.").padding(); Spacer() }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(verbatim: version.title).font(.title2.bold())
                            Text(verbatim: version.body).textSelection(.enabled)
                                .font(item.kind == .code ? .system(.body, design: .monospaced) : .body)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
                    }
                }
            }
            .confirmationDialog("Restore this version?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Restore version") {
                    guard let request = restoreRequest else { return }
                    if library.restore(request.artifact.id, revision: request.revision, expected: request.artifact) { restored() }
                    restoreRequest = nil
                }
                Button("Cancel", role: .cancel) { restoreRequest = nil }
            } message: { Text("The current text will also be saved in history.") }
        } else {
            Text("Use Save version while editing to start a history.").foregroundStyle(Color.readableSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
