import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ArtifactTableEditorSheet: View {
    let original: Artifact
    let snapshot: ArtifactTableSnapshot?
    @ObservedObject var library: ArtifactLibrary
    let libraries: LibraryLocations?
    @State private var grid: ArtifactTableGrid
    @State private var selectedRow = 0
    @State private var selectedColumn = 0
    @State private var markdownPreview = false
    @State private var issue: String?
    @State private var exporting = false
    @State private var loading: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(original: Artifact, snapshot: ArtifactTableSnapshot?, library: ArtifactLibrary, libraries: LibraryLocations?) {
        self.original = original
        self.snapshot = snapshot
        self.library = library
        self.libraries = libraries
        _grid = State(initialValue: snapshot?.grid ?? .blank)
    }

    private var rendered: String? { try? grid.markdown(lineEnding: snapshot?.newline ?? "\n") }
    private var changed: Bool { snapshot.map { $0.grid != grid } ?? true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "tablecells", title: snapshot == nil ? "Insert table" : "Edit Markdown table",
                         detail: snapshot?.label ?? "Create a local table or import a UTF-8 CSV. Cells are text, not executable formulas.")
            HStack(spacing: 8) {
                if snapshot == nil {
                    Button("Import CSV…", action: chooseCSV).buttonStyle(ActionStyle(compact: true))
                        .disabled(loading != nil)
                }
                Button("Add row") {
                    grid.rows.append(Array(repeating: "", count: grid.header.count))
                    selectedRow = grid.rows.count - 1
                }.buttonStyle(ActionStyle(compact: true)).disabled(grid.rows.count >= ArtifactTableGrid.maxRows)
                Button("Remove row") {
                    guard grid.rows.indices.contains(selectedRow) else { return }
                    grid.rows.remove(at: selectedRow)
                    selectedRow = max(0, min(selectedRow, grid.rows.count - 1))
                }.buttonStyle(ActionStyle(compact: true)).disabled(!grid.rows.indices.contains(selectedRow))
                Button("Add column") {
                    grid.header.append("Column \(grid.header.count + 1)")
                    grid.alignments.append(.plain)
                    for i in grid.rows.indices { grid.rows[i].append("") }
                    selectedColumn = grid.header.count - 1
                }.buttonStyle(ActionStyle(compact: true)).disabled(grid.header.count >= ArtifactTableGrid.maxColumns)
                Button("Remove column") {
                    guard grid.header.count > 1, grid.header.indices.contains(selectedColumn) else { return }
                    grid.header.remove(at: selectedColumn)
                    grid.alignments.remove(at: selectedColumn)
                    for i in grid.rows.indices { grid.rows[i].remove(at: selectedColumn) }
                    selectedColumn = min(selectedColumn, grid.header.count - 1)
                }.buttonStyle(ActionStyle(compact: true)).disabled(grid.header.count <= 1)
                Spacer()
            }
            HStack {
                Picker("Active row", selection: $selectedRow) {
                    if grid.rows.isEmpty { Text("No rows").tag(0) }
                    ForEach(grid.rows.indices, id: \.self) { i in Text("Row \(i + 1)").tag(i) }
                }.frame(maxWidth: 140).disabled(grid.rows.isEmpty)
                Picker("Active column", selection: $selectedColumn) {
                    ForEach(grid.header.indices, id: \.self) { i in Text("Column \(i + 1)").tag(i) }
                }.frame(maxWidth: 180)
                Picker("Alignment", selection: Binding(get: {
                    grid.alignments.indices.contains(selectedColumn) ? grid.alignments[selectedColumn] : .plain
                }, set: { value in
                    if grid.alignments.indices.contains(selectedColumn) { grid.alignments[selectedColumn] = value }
                })) {
                    ForEach(ArtifactTableGrid.Alignment.allCases, id: \.self) { option in Text(option.rawValue.capitalized).tag(option) }
                }.frame(maxWidth: 145)
                Spacer()
                Toggle("Markdown preview", isOn: $markdownPreview).toggleStyle(.checkbox)
            }
            if markdownPreview {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: rendered ?? "Enter valid single-line cells before previewing.").font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.frame(height: 280).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            } else {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 2) {
                            Text("#").font(.caption).frame(width: 38)
                            ForEach(grid.header.indices, id: \.self) { column in
                                TextField("Column name", text: headerBinding(column)).textFieldStyle(.roundedBorder)
                                    .frame(width: 145).accessibilityLabel("Column \(column + 1) name")
                            }
                        }
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(grid.rows.indices, id: \.self) { row in
                                HStack(spacing: 2) {
                                    Text(String(row + 1)).font(.caption.monospacedDigit()).frame(width: 38)
                                        .foregroundStyle(Color.readableSecondary)
                                    ForEach(grid.header.indices, id: \.self) { column in
                                        TextField("", text: cellBinding(row, column)).textFieldStyle(.roundedBorder)
                                            .frame(width: 145).accessibilityLabel("Row \(row + 1), column \(column + 1)")
                                    }
                                }.background(selectedRow == row ? Color.primary.opacity(0.04) : Color.clear)
                            }
                        }
                    }.padding(5)
                }.frame(height: 280).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            }
            if loading != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Reading CSV locally…").font(.caption)
                    Button("Cancel read") { loading?.cancel(); loading = nil }.buttonStyle(.link)
                }
            }
            Text("1–12 named columns · up to 200 rows · single-line cells, 4 KB each, 80 KB table. Markdown cell text is preserved; unescaped pipes are escaped on save.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let issue { Text(issue).font(.caption).foregroundStyle(Color.orange) }
            else if rendered == nil { Text("Use nonempty column names and single-line cells without outer whitespace or control characters.").font(.caption).foregroundStyle(Color.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Export CSV…") { exporting = true }.buttonStyle(ActionStyle()).disabled(rendered == nil || loading != nil)
                Spacer()
                Button(snapshot == nil ? "Insert reviewed table" : "Apply table edits") {
                    do { try library.applyTable(grid, snapshot: snapshot, original: original); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(rendered == nil || !changed || loading != nil)
            }
        }.padding(20).frame(width: 780)
            .onDisappear { loading?.cancel() }
            .confirmationDialog("Export text CSV?", isPresented: $exporting, titleVisibility: .visible) {
                Button("Choose location…") { exportCSV() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Exports cell source text, quotes every value and prefixes common formula-looking values with an apostrophe. Other spreadsheet apps may still interpret values, especially after re-saving. Import untrusted CSV as text; this file is not encrypted.")
            }
    }

    private func headerBinding(_ column: Int) -> Binding<String> {
        Binding(get: { grid.header.indices.contains(column) ? grid.header[column] : "" },
                set: { if grid.header.indices.contains(column) { grid.header[column] = $0 } })
    }

    private func cellBinding(_ row: Int, _ column: Int) -> Binding<String> {
        Binding(get: {
            guard grid.rows.indices.contains(row), grid.rows[row].indices.contains(column) else { return "" }
            return grid.rows[row][column]
        }, set: {
            if grid.rows.indices.contains(row), grid.rows[row].indices.contains(column) { grid.rows[row][column] = $0 }
        })
    }

    private func chooseCSV() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.prompt = "Review CSV"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        issue = nil
        let existing = grid
        loading = Task { @MainActor in
            defer { if !Task.isCancelled { loading = nil } }
            do {
                let extracted = try await ComposerReference.load(url)
                try Task.checkCancellation()
                guard extracted.source == .text, grid == existing else { throw ArtifactTableGrid.Issue.stale }
                grid = try ArtifactTableGrid.csv(extracted.text)
                selectedRow = 0
                selectedColumn = 0
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = (original.exportName as NSString).deletingPathExtension + ".csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try libraries?.checkDestination(url)
            try PrivateFile.write(Data(grid.spreadsheetCSV().utf8), to: url)
        } catch { issue = error.localizedDescription }
    }
}
