import SwiftUI

struct CodingDiffFindCommands {
    let find: () -> Void
    let next: () -> Void
    let previous: () -> Void
    let canFind: Bool
    let canNavigate: Bool
}

private struct CodingDiffFindKey: FocusedValueKey {
    typealias Value = CodingDiffFindCommands
}

extension FocusedValues {
    var codingDiffFind: CodingDiffFindCommands? {
        get { self[CodingDiffFindKey.self] }
        set { self[CodingDiffFindKey.self] = newValue }
    }
}

enum WorkspaceFindSurface: Equatable {
    case draftEditor, diff, source, conversation, none
    static func resolve(hasDraftEditor: Bool = false, hasDiff: Bool, hasSource: Bool, conversationReady: Bool) -> Self {
        if hasDraftEditor { return .draftEditor }
        if hasDiff { return .diff }
        if hasSource { return .source }
        return conversationReady ? .conversation : .none
    }
}

enum CodingDiffNavigation {
    static func next(current: DiffLine.ID?, stops: [DiffLine.ID], forward: Bool) -> DiffLine.ID? {
        guard !stops.isEmpty else { return nil }
        let index = current.flatMap { stops.firstIndex(of: $0) }
        let position = ((index ?? (forward ? -1 : 0)) + (forward ? 1 : -1) + stops.count) % stops.count
        return stops[position]
    }
}

/// One scrolling surface keeps both halves of a split diff locked together.
struct DiffViewer: View {
    let files: [ReviewPatch.File]
    var review: CodeReview? = nil
    @State private var documents: [LineDiff] = []
    @State private var layout = Layout.unified
    @State private var current: DiffLine.ID?
    @State private var query = ""
    @State private var editing: DiffLine?
    @State private var collapsed: Set<Int> = []
    @State private var expanded: Set<DiffLine.ID> = []
    @FocusState private var finding: Bool
    private enum Layout: String, CaseIterable { case unified = "Unified", split = "Split" }

    var body: some View {
        let rows = documents.flatMap { layout == .split ? $0.split : $0.unified }
        let open = collapsed.isEmpty ? rows : rows.filter { $0.line.kind == .file || !collapsed.contains($0.id.file) }
        let visible = query.isEmpty ? DiffRow.folding(open, expanded: expanded, notes: Set((review?.notes ?? [:]).keys)) : rows
        let stops = visible.filter { row in
            if query.isEmpty { return row.startsChange }
            return row.line.text.localizedCaseInsensitiveContains(query) ||
                row.paired?.text.localizedCaseInsensitiveContains(query) == true
        }.map(\.id)
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                controls(stops, proxy)
                Divider()
                if documents.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(visible) { row in
                                content(row)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .overlay(alignment: .leading) {
                                        if current == row.id { Rectangle().fill(Color.warmAccent).frame(width: 3) }
                                    }
                                    .id(row.id)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    .onChange(of: layout) { _ in current = nil }
                    .onChange(of: query) { _ in
                        current = stops.first
                        if let current { proxy.scrollTo(current, anchor: .center) }
                    }
                }
            }
            .focusedSceneValue(\.codingDiffFind, CodingDiffFindCommands(
                find: { finding = true }, next: { step(forward: true, stops: stops, proxy: proxy) },
                previous: { step(forward: false, stops: stops, proxy: proxy) },
                canFind: !documents.isEmpty, canNavigate: !stops.isEmpty))
        }
        .task {
            let result = await Self.prepare(files)
            if !Task.isCancelled { documents = result }
        }
        .sheet(item: $editing) { line in
            if let review { LineNoteEditor(review: review, line: line) }
        }
    }

    private static func prepare(_ files: [ReviewPatch.File]) async -> [LineDiff] {
        var output = [LineDiff]()
        for file in files {
            if Task.isCancelled { break }
            output.append(LineDiff(file: file))
        }
        return output
    }

    private func controls(_ stops: [DiffLine.ID], _ proxy: ScrollViewProxy) -> some View {
        let index = current.flatMap { stops.firstIndex(of: $0) }
        return HStack(spacing: 7) {
            CompactWorkspaceTabs(label: "Diff layout", options: Layout.allCases, selection: $layout, title: { $0.rawValue })
                .frame(width: 142)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in diff", text: $query).textFieldStyle(.plain)
                    .focused($finding).accessibilityIdentifier("coding-diff-find-query")
                    .onSubmit { step(forward: true, stops: stops, proxy: proxy) }
                    .onExitCommand { query = ""; finding = false }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9).frame(minWidth: 80, maxWidth: 205, minHeight: 28)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            Text(index.map { "\($0 + 1)/\(stops.count)" } ?? "\(stops.count)")
                .font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                .help(query.isEmpty ? "Change groups" : "Matching lines")
            Group {
                Button { step(forward: false, stops: stops, proxy: proxy) } label: { Image(systemName: "chevron.up").frame(width: 24, height: 27) }
                    .help("Previous change or match (⇧⌘G)")
                    .accessibilityLabel("Previous change or match")
                Button { step(forward: true, stops: stops, proxy: proxy) } label: { Image(systemName: "chevron.down").frame(width: 24, height: 27) }
                    .help("Next change or match (⌘G)")
                    .accessibilityLabel("Next change or match")
            }
            .buttonStyle(WorkspaceButtonStyle()).disabled(stops.isEmpty)
        }
        .padding(.horizontal, 13).frame(height: 47)
    }

    private func step(forward: Bool, stops: [DiffLine.ID], proxy: ScrollViewProxy) {
        guard let next = CodingDiffNavigation.next(current: current, stops: stops, forward: forward) else { return }
        current = next
        proxy.scrollTo(next, anchor: .center)
    }

    @ViewBuilder
    private func content(_ row: DiffRow) -> some View {
        let line = row.line
        if row.folded > 0 {
            Button { expanded.insert(row.id) } label: {
                Label("Show \(row.folded) unchanged lines", systemImage: "arrow.up.and.down")
                    .font(.callout).foregroundStyle(Color.readableSecondary)
                    .padding(.horizontal, 15).frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                    .background(Color.primary.opacity(0.035))
            }.buttonStyle(WorkspaceButtonStyle(radius: 0))
        } else {
            detail(row, line: line)
        }
    }

    @ViewBuilder private func detail(_ row: DiffRow, line: DiffLine) -> some View {
        switch line.kind {
        case .file:
            HStack(spacing: 8) {
                Button {
                    if !collapsed.insert(line.id.file).inserted { collapsed.remove(line.id.file) }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: query.isEmpty && collapsed.contains(line.id.file) ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .bold)).frame(width: 12)
                        Image(systemName: "doc.text").foregroundStyle(.secondary)
                        Text(verbatim: line.text).font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle).help(line.text)
                    }.frame(height: 27)
                }.buttonStyle(WorkspaceButtonStyle()).disabled(!query.isEmpty)
                Spacer(minLength: 0)
                if let review {
                    let viewed = review.viewed.contains(line.id.file)
                    Button { review.toggleViewed(line.id.file) } label: {
                        Label("Viewed", systemImage: viewed ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(viewed ? Color.green : Color.readableSecondary).font(.callout)
                    }.buttonStyle(WorkspaceButtonStyle()).accessibilityValue(viewed ? "Yes" : "No")
                }
                Button { MessageClipboard.copy(line.text) } label: {
                    Image(systemName: "doc.on.doc").frame(width: 24, height: 24)
                }.buttonStyle(WorkspaceButtonStyle()).help("Copy path").accessibilityLabel("Copy path")
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.primary.opacity(0.052))
        case .hunk, .information:
            Text(verbatim: line.text).font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(line.kind == .hunk ? Color.blue : Color.readableSecondary)
                .textSelection(.enabled).padding(.horizontal, 16).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(line.kind == .hunk ? 0.065 : 0))
        default:
            if layout == .split {
                HStack(alignment: .top, spacing: 0) {
                    cell(line.kind == .insertion ? nil : line, side: .left)
                    Divider()
                    cell(line.kind == .context ? line : row.paired ?? (line.kind == .insertion ? line : nil), side: .right)
                }
            } else { cell(line, side: .both) }
        }
    }

    private func cell(_ line: DiffLine?, side: DiffCell.Side) -> some View {
        let note = line.flatMap { review?.notes[$0.id] }
        return DiffCell(line: line, side: side, query: query, note: note,
                        canEdit: review != nil && review?.reviewing == false) {
            editing = line
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct DiffCell: View {
    enum Side { case left, right, both }
    let line: DiffLine?
    let side: Side
    let query: String
    let note: String?
    let canEdit: Bool
    let edit: () -> Void
    @State private var hover = false

    var body: some View {
        if let line {
            let tint: Color = line.kind == .deletion ? .red : .green
            let match = !query.isEmpty && line.text.localizedCaseInsensitiveContains(query)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if side != .right { number(line.old) }
                    if side != .left { number(line.new) }
                    Text(line.kind == .deletion ? "−" : line.kind == .insertion ? "+" : " ")
                        .foregroundStyle(tint).frame(width: 20).accessibilityHidden(true)
                    code(line, tint: tint).font(.system(size: 12.5, design: .monospaced))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    if canEdit {
                        Button(action: edit) {
                            Image(systemName: note == nil ? "plus.bubble" : "bubble.left.fill")
                                .font(.system(size: 11)).frame(width: 23, height: 19)
                        }
                        .buttonStyle(WorkspaceButtonStyle(radius: 5))
                        .foregroundStyle(note == nil ? Color.secondary : Color.warmAccent)
                        .opacity(hover || note != nil ? 1 : 0.17)
                        .accessibilityLabel("Note on \(line.location)").help("Add or edit a line note")
                    }
                }
                if let detail = line.byteDetail {
                    Text(verbatim: detail).font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.readableSecondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).padding(.leading, 44)
                        .accessibilityLabel("Exact source: " + detail)
                }
                if let note, side != .left || line.kind == .deletion {
                    Button(action: edit) {
                        Label { Text(verbatim: note).multilineTextAlignment(.leading) } icon: {
                            Image(systemName: "text.bubble")
                        }
                        .font(.callout).padding(8).background(Color.warmAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).disabled(!canEdit).padding(.leading, 44)
                }
            }
            .padding(.vertical, 2).padding(.trailing, 5)
            .frame(minHeight: 23, alignment: .leading)
            .background(tint.opacity(line.changed ? (line.kind == .deletion ? 0.115 : 0.135) : 0))
            .background(Color.yellow.opacity(match ? 0.2 : 0))
            .background(Color.primary.opacity(hover ? 0.04 : 0))
            .contentShape(Rectangle()).onHover { hover = $0 }
            .contextMenu {
                Button("Copy displayed line") { MessageClipboard.copy(line.text) }
                if let exact = line.exactSource, let source = String(data: exact.bytes, encoding: .utf8) {
                    Button("Copy exact source line") { MessageClipboard.copy(source) }
                }
                if canEdit { Button(note == nil ? "Add note…" : "Edit note…", action: edit) }
            }
        } else {
            Color.primary.opacity(0.025).frame(height: 23).accessibilityHidden(true)
        }
    }

    private func number(_ n: Int?) -> some View {
        Text(n.map(String.init) ?? "").font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color.readableSecondary).frame(width: 41, alignment: .trailing)
            .lineLimit(1).minimumScaleFactor(0.7)
    }

    private func code(_ line: DiffLine, tint: Color) -> Text {
        if line.emphasis.isEmpty { return Text(verbatim: line.text.isEmpty ? " " : line.text) }
        var text = AttributedString(line.text)
        for range in line.emphasis {
            let start = text.characters.index(text.startIndex, offsetBy: range.lowerBound)
            let end = text.characters.index(start, offsetBy: range.count)
            text[start..<end].backgroundColor = tint.opacity(0.24)
        }
        return Text(text)
    }
}

private struct LineNoteEditor: View {
    @ObservedObject var review: CodeReview
    let line: DiffLine
    @State private var note = ""
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SheetHeading(icon: "text.bubble", title: "Review note", detail: line.location.capitalized)
            Text(verbatim: String(line.text.prefix(400))).font(.system(.callout, design: .monospaced))
                .lineLimit(4).foregroundStyle(Color.readableSecondary)
            TextField("What should the reviewer check here?", text: $note, axis: .vertical)
                .lineLimit(3...7).workspaceField(focused: focused).focused($focused)
            Text("This note goes to the local model with your next review. It stays off GitHub.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            HStack {
                if review.notes[line.id] != nil {
                    Button("Remove", role: .destructive) { review.saveNote("", on: line); dismiss() }
                        .buttonStyle(ActionStyle(.quiet))
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle())
                Button("Save note") { review.saveNote(note, on: line); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || note.count > 2000 || review.reviewing)
            }
        }
        .padding(23).frame(width: 480)
        .onAppear { note = review.notes[line.id] ?? ""; focused = true }
    }
}
