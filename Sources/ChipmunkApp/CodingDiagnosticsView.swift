import SwiftUI
import AppKit

struct CodingDiagnosticsView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let presentation: CodingDiagnosticsPresentation
    let open: (CodingDiagnosticSourceTarget) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Int?
    @State private var filter = ""
    @State private var severity: CodingDiagnostic.Severity?
    @State private var selectedPath: Data?
    @State private var mappedOnly = false
    @State private var collapse = true
    @State private var showRaw = false
    @State private var showExport = false
    @State private var inspection: CodingDiagnosticInspection?
    @State private var inspectionIssue: String?
    @State private var inspecting = false
    @State private var navigationTask: Task<Void, Never>?
    @State private var navigationID: UUID?
    @State private var revision = 0
    @FocusState private var problemListFocused: Bool

    private struct InspectionKey: Equatable {
        let diagnostic: Int?
        let current: Bool
        let revision: Int
        let snapshot: UUID?
    }

    private struct PathChoice: Identifiable {
        let id: Data
        let path: String
        let display: String
    }

    init(model: ChatViewModel, presentation: CodingDiagnosticsPresentation,
         open: @escaping (CodingDiagnosticSourceTarget) async throws -> Void) {
        self.model = model; self.work = model.coding; self.actions = model.projectActions
        self.presentation = presentation; self.open = open
    }
    private var report: CodingDiagnosticsReport { presentation.report }
    private var status: String { presentation.status }
    private var current: Bool { presentation.isCurrent(model: model) && !work.reading && work.index?.sourceScopeBlocked == false }
    private var key: InspectionKey { .init(diagnostic: selection, current: current, revision: revision, snapshot: work.index?.snapshot) }

    private var paths: [PathChoice] {
        let unique = Dictionary(report.diagnostics.compactMap(\.entryID).map { (CodingExactPath.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let collisions = Dictionary(grouping: unique.values, by: { $0 })
        return unique.map { key, path in
            PathChoice(id: key, path: path, display: path + ((collisions[path]?.count ?? 0) > 1 ? " · " + CodingExactPath.detail(path) : ""))
        }.sorted { a, b in
            if a.path != b.path { return a.path < b.path }
            return a.id.lexicographicallyPrecedes(b.id)
        }
    }
    private var visible: [CodingDiagnosticGroup] {
        let groups = collapse ? presentation.groups : report.diagnostics.map { CodingDiagnosticGroup(diagnostic: $0, occurrences: [$0.id]) }
        return groups.filter { group in
            let item = group.diagnostic
            return (severity == nil || item.severity == severity) &&
                (!mappedOnly || item.entryID != nil) &&
                (selectedPath == nil || CodingExactPath.optionalKey(item.entryID) == selectedPath) &&
                CodingDiagnosticsFilter.matches(item, query: filter)
        }
    }
    private var selectedGroup: CodingDiagnosticGroup? { visible.first { $0.id == selection } }
    private var selected: CodingDiagnostic? { selectedGroup?.diagnostic }
    private var locationTarget: CodingDiagnosticSourceTarget? {
        guard current, !inspecting, navigationTask == nil, inspection?.location?.diagnosticID == selected?.id else { return nil }
        return inspection?.location
    }
    private var currentFileTarget: CodingDiagnosticSourceTarget? {
        guard current, !inspecting, navigationTask == nil, inspection?.currentFile?.diagnosticID == selected?.id else { return nil }
        return inspection?.currentFile
    }

    var body: some View {
        let rows = visible
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "exclamationmark.triangle", title: "Problems",
                         detail: problemSummary)
            receiptBanner
            TextField("Find a file, line, severity, compiler, or message", text: $filter).workspaceField()
                .accessibilityIdentifier("coding-problems-filter")
            HStack(spacing: 9) {
                Picker("Severity", selection: $severity) {
                    Text("All").tag(CodingDiagnostic.Severity?.none)
                    ForEach(CodingDiagnostic.Severity.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(Optional(item))
                    }
                }.fixedSize().accessibilityLabel("Problem severity")
                Picker("File", selection: $selectedPath) {
                    Text("All files").tag(Data?.none)
                    ForEach(paths) { choice in
                        Text(verbatim: choice.display).tag(Optional(choice.id))
                    }
                }.frame(maxWidth: 260).accessibilityLabel("Problem source file")
                Spacer(minLength: 3)
                Toggle("Indexed only", isOn: $mappedOnly)
                Toggle("Group repeats", isOn: $collapse)
            }.font(.caption)
            HStack {
                Text("\(rows.count) \(collapse ? "problem groups" : "captured rows") shown · \(presentation.groups.count) distinct groups")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                if report.truncated { Label("Parser limits reached", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.warmAccent) }
            }
            if rows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle").font(.system(size: 29)).foregroundStyle(Color.readableSecondary)
                    Text(report.diagnostics.isEmpty ? "No recognized file diagnostics" : "No matching problems").font(.headline)
                    Text("Open raw output for runner results without recognized file locations.").font(.callout)
                        .foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(selection: $selection) {
                        ForEach(rows) { group in row(group).tag(group.id) }
                    }.accessibilityLabel("Project diagnostics").accessibilityIdentifier("coding-problems-list")
                        .focused($problemListFocused).frame(minWidth: 340, idealWidth: 440)
                    detail.frame(minWidth: 250, maxWidth: .infinity)
                }
            }
            DisclosureGroup("Raw check output", isExpanded: $showRaw) {
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: report.rawOutput).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 80, maxHeight: 125)
            }
            if !current {
                Label("The project, chat or output changed. Reopen Problems to navigate.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Color.warmAccent)
            } else {
                Text("Mappings come from the original check index. Only matching captured versions can open a historical line.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let issue = inspectionIssue {
                Text(verbatim: issue).font(.caption).foregroundStyle(Color.warmAccent).lineLimit(2).help(issue)
            }
            HStack(spacing: 8) {
                Button("Done") { navigationTask?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Copy selected") {
                    guard let selected else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selected.copyText, forType: .string)
                }.buttonStyle(ActionStyle(.quiet)).disabled(selected == nil)
                Button("Save report…") { showExport = true }.buttonStyle(ActionStyle(.quiet))
                Spacer(minLength: 3)
                if navigationTask != nil {
                    ProgressView().controlSize(.small)
                    Text("Rechecking source…").font(.caption).foregroundStyle(Color.readableSecondary)
                }
                if locationTarget == nil, let target = currentFileTarget {
                    Button("Open current file") { navigate(target) }.buttonStyle(ActionStyle(.secondary))
                        .help("Open the exact current file without using the historical diagnostic line")
                        .accessibilityIdentifier("coding-problems-current-file")
                }
                Button("Open captured line") {
                    if let target = locationTarget { navigate(target) }
                }.buttonStyle(ActionStyle(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(locationTarget == nil).accessibilityIdentifier("coding-problems-open")
            }
        }.padding(20).frame(width: 920, height: 650)
            .onAppear {
                selection = rows.first(where: { $0.diagnostic.entryID != nil && $0.diagnostic.severity == .error })?.id ??
                    rows.first(where: { $0.diagnostic.entryID != nil })?.id ??
                    rows.first(where: { $0.diagnostic.severity == .error })?.id ?? rows.first?.id
                problemListFocused = selection != nil
            }
            .onChange(of: rows.map(\.id)) { ids in
                if let selection, ids.contains(selection) { return }
                selection = ids.first
            }
            .task(id: key) { await inspect(key) }
            .onChange(of: key) { _ in navigationTask?.cancel() }
            .onDisappear { navigationTask?.cancel() }
            .sheet(isPresented: $showExport) {
                CodingDiagnosticsExportView(report: report, status: presentation.exportStatus, groups: visible, library: model.artifacts)
            }
    }

    private var problemSummary: String {
        let notes = report.diagnostics.filter { $0.severity == .note }.count
        return "\(report.errors) \(report.errors == 1 ? "error" : "errors") · \(report.warnings) \(report.warnings == 1 ? "warning" : "warnings") · \(notes) \(notes == 1 ? "note" : "notes") · \(report.unresolved) unmapped"
    }

    private var receiptBanner: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: presentation.receipt == nil ? "exclamationmark.triangle" : "clock.arrow.circlepath")
                    .foregroundStyle(presentation.receipt == nil ? Color.warmAccent : Color.readableSecondary)
                Text(presentation.header(model: model)).font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                if let receipt = presentation.receipt {
                    Text(receipt.capturedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
            }
            Text(verbatim: status).font(.caption).foregroundStyle(Color.readableSecondary)
                .lineLimit(3).truncationMode(.middle).help(status).textSelection(.enabled)
            if let receipt = presentation.receipt {
                Text("\(receipt.capturedCount) mapped source \(receipt.capturedCount == 1 ? "version" : "versions") captured after the check; exact execution bytes are not inferred.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            } else {
                Text("No terminal source fingerprints are available. Locations remain plain text.")
                    .font(.caption).foregroundStyle(Color.warmAccent)
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }

    @ViewBuilder private var detail: some View {
        if let group = selectedGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text(verbatim: group.diagnostic.location).font(.caption.monospaced())
                        .foregroundStyle(Color.readableSecondary).textSelection(.enabled)
                    Text(group.diagnostic.format.rawValue + " · " + group.diagnostic.severity.rawValue).font(.headline)
                    Text(verbatim: group.diagnostic.message).font(.callout).textSelection(.enabled)
                    ForEach(Array(group.diagnostic.context.enumerated()), id: \.offset) { pair in
                        Text(verbatim: pair.element).font(.callout).foregroundStyle(Color.readableSecondary).textSelection(.enabled)
                    }
                    Divider()
                    HStack {
                        Text("Current source version").font(.callout.weight(.semibold))
                        Spacer(minLength: 0)
                        Button("Check again") { revision &+= 1 }.buttonStyle(ActionStyle(.quiet, compact: true))
                            .disabled(!current || group.diagnostic.entryID == nil || presentation.receipt == nil || inspecting || navigationTask != nil)
                    }
                    if inspecting {
                        HStack { ProgressView().controlSize(.small); Text("Reading scoped source version…").font(.caption) }
                    } else if let inspection {
                        Label(inspection.description, systemImage: inspection.location != nil ? "checkmark.shield" : "info.circle")
                            .font(.caption).foregroundStyle(inspection.location != nil ? Color.readableSecondary : Color.warmAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Select a mapped diagnostic to compare its captured source fingerprint with current bytes.")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                    Divider()
                    Text("\(group.occurrences.count) captured \(group.occurrences.count == 1 ? "occurrence" : "occurrences")").font(.caption)
                    Text(verbatim: "Log rows: " + group.occurrences.prefix(20).map { String($0 + 1) }.joined(separator: ", ") +
                         (group.occurrences.count > 20 ? "…" : ""))
                        .font(.caption.monospaced()).foregroundStyle(Color.readableSecondary).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
        } else {
            Text("Select a problem to inspect its message and source version.").foregroundStyle(Color.readableSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ group: CodingDiagnosticGroup) -> some View {
        let item = group.diagnostic
        let label = presentation.receipt?.locationLabel(item) ?? "Unbound historical location"
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: item.severity == .error ? "xmark.circle.fill" : item.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(item.severity == .error ? Color.red : item.severity == .warning ? Color.warmAccent : Color.readableSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.message).font(.callout.weight(.medium)).lineLimit(2)
                Text(verbatim: item.location).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary).lineLimit(2).truncationMode(.middle)
                Text(label).font(.caption2).foregroundStyle(Color.readableSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if group.occurrences.count > 1 { Text("×\(group.occurrences.count)").font(.caption.monospaced()) }
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
            .accessibilityLabel(item.severity.rawValue + ", " + item.message + ", " + item.location + ", " + label +
                                ", \(group.occurrences.count) occurrence(s)")
    }

    private func inspect(_ request: InspectionKey) async {
        inspection = nil; inspecting = false; inspectionIssue = nil
        guard request.current, current, let diagnostic = selected, request.diagnostic == diagnostic.id,
              let receipt = presentation.receipt, let index = work.index else {
            if selected != nil { inspection = .unavailable("No exact current check source receipt can be validated.") }
            return
        }
        inspecting = true
        let worker = Task.detached(priority: .userInitiated) { await receipt.inspectReviewed(diagnostic, index: index) }
        let result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard !Task.isCancelled, key == request, current else { return }
        inspection = result; inspecting = false
    }

    private func navigate(_ target: CodingDiagnosticSourceTarget) {
        guard current, navigationTask == nil, target.diagnosticID == selected?.id else { return }
        let token = UUID(); navigationID = token
        navigationTask = Task { @MainActor in
            defer { if navigationID == token { navigationID = nil; navigationTask = nil } }
            do {
                try await open(target)
                try Task.checkCancellation()
                dismiss()
            } catch {
                if !Task.isCancelled, navigationID == token {
                    inspectionIssue = error.localizedDescription; inspection = nil
                }
            }
        }
    }
}

private struct CodingDiagnosticsExportView: View {
    let report: CodingDiagnosticsReport
    let status: String
    let groups: [CodingDiagnosticGroup]
    let library: ArtifactLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var includeRaw = false
    @State private var issue: String?
    @State private var finished = false

    var body: some View {
        let preview = report.export(status: status, groups: groups, includeRaw: includeRaw)
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "doc.text", title: "Save diagnostics", detail: "\(groups.count) groups from the current filter")
            Toggle("Include bounded excerpt of raw check output", isOn: $includeRaw).disabled(finished)
            Text("Review the exact report before saving. Tool output, including individual messages, can contain private paths or values.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: preview).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(8).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            if let issue { Text(issue).foregroundStyle(.orange).font(.callout) }
            HStack {
                Button(finished ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                if !finished {
                    Button("Save in Artifacts") {
                        library.flush()
                        guard !library.unsaved, library.create(title: "Project check diagnostics", body: preview, label: "Check report") != nil else {
                            issue = library.issue ?? "Could not save the report."; return
                        }
                        if library.unsaved { issue = "Report remains in memory because it could not be saved to disk." }
                        finished = true
                    }.buttonStyle(ActionStyle(.primary))
                } else if issue == nil { Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            }
        }.padding(22).frame(width: 680, height: 520)
    }
}
