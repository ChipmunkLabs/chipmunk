import SwiftUI

/// Explicit local search review. No read starts merely from opening this
/// inspector; no search result automatically enters a model prompt.
struct ProjectSubagentLiteralSearchView: View {
    let setup: ProjectSubagentExpandedSetup
    let suggestion: ProjectSubagentExpandedSetup.QuerySuggestion
    let index: ProjectIndex
    let existingSelection: Set<String>
    let stillCurrent: () -> Bool
    let verifyOrigin: () throws -> Void
    let apply: (ProjectSubagentSearchSelection) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scopePaths: Set<String> = []
    @State private var filter = ""
    @State private var receipt: ProjectSubagentLiteralSearchReceipt?
    @State private var chosen: Set<String> = []
    @State private var task: Task<Void, Never>?
    @State private var issue: String?

    private var visible: [ProjectEntry] {
        CodingWorkingSet.visibleChoices(index: index, selected: scopePaths, query: filter).filter { !$0.missing }
    }
    private var scopeCurrent: Bool { stillCurrent() && index.root == setup.root && index.snapshot == setup.indexID }
    private var canScan: Bool { task == nil && scopeCurrent && !scopePaths.isEmpty && scopePaths.count <= ProjectSubagentLiteralSearchPlan.maxFiles }
    private func eligible(_ hit: ProjectSubagentLiteralSearchReceipt.Hit) -> Bool {
        !setup.record.paths.contains(where: { $0.utf8.elementsEqual(hit.source.path.utf8) }) &&
            (!existingSelection.contains(hit.source.path) || CodingExactPath.contains(existingSelection, hit.source.path))
    }
    private func unavailableReason(_ hit: ProjectSubagentLiteralSearchReceipt.Hit) -> String {
        setup.record.paths.contains(where: { $0.utf8.elementsEqual(hit.source.path.utf8) })
            ? "original reviewed file" : "different raw path spelling already selected; deselect it in the setup"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "magnifyingglass", title: "Review literal project search",
                         detail: suggestion.id + " · " + suggestion.role)
            Text(verbatim: suggestion.request.query).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
            Text(verbatim: suggestion.request.reason).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if let receipt {
                Text("Local search finished: \(receipt.hits.count) file match(es) · \(receipt.scannedCount) scanned · \(receipt.skippedCount) skipped · \(receipt.notScanned) not scanned · \(receipt.bytesRead) bytes charged.")
                    .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                if receipt.partial {
                    Text("This bounded search is incomplete. Absence of a match is not evidence that a symbol or file doesn't exist.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(receipt.hits) { hit in
                            VStack(alignment: .leading, spacing: 5) {
                                if eligible(hit) {
                                    Toggle(isOn: Binding(get: { CodingExactPath.contains(chosen, hit.source.path) }, set: { flag in
                                        if flag {
                                            if existingSelection.union(chosen).union([hit.source.path]).count <= setup.fileLimit { chosen.insert(hit.source.path) }
                                        } else { chosen.remove(hit.source.path) }
                                    })) {
                                        Text(verbatim: hit.source.path + ":" + String(hit.line)).font(.callout.weight(.medium))
                                    }.disabled(!CodingExactPath.contains(chosen, hit.source.path) && existingSelection.union(chosen).union([hit.source.path]).count > setup.fileLimit)
                                } else {
                                    Label(hit.source.path + ":" + String(hit.line) + " · " + unavailableReason(hit), systemImage: "info.circle")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text(verbatim: hit.excerpt).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.frame(maxHeight: .infinity)
                HStack {
                    Button("Choose new search scope") { receiptBack() }.buttonStyle(ActionStyle(.quiet))
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Spacer()
                    Button("Use \(chosen.count) selected paths") {
                        do {
                            guard scopeCurrent else { throw ProjectProblem("The exact original project scope changed.") }
                            try apply(.init(receipt: receipt, paths: chosen)); dismiss()
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.primary)).disabled(chosen.isEmpty || !scopeCurrent)
                }
            } else {
                Text("Choose the exact indexed files to search. The model cannot choose the scope. The scan uses literal case-sensitive UTF-8 text, at most 120 files, 64 KB per file, 4 MB total and 30 file matches. No regex, model-directed command, model call or network access. The current index is checked read-only for eligibility.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Filter file names (metadata only)", text: $filter).workspaceField()
                    Button("Select visible names") {
                        for entry in visible where scopePaths.count < ProjectSubagentLiteralSearchPlan.maxFiles { scopePaths.insert(entry.id) }
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                    Button("Clear") { scopePaths = [] }.buttonStyle(ActionStyle(.quiet, compact: true))
                }.disabled(task != nil)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(visible, id: \.codingPathKey) { entry in
                            Toggle(isOn: Binding(get: { CodingExactPath.contains(scopePaths, entry.id) }, set: { flag in
                                if flag { if scopePaths.count < ProjectSubagentLiteralSearchPlan.maxFiles { scopePaths.insert(entry.id) } }
                                else { scopePaths.remove(entry.id) }
                            })) {
                                Text(verbatim: entry.id).lineLimit(1).truncationMode(.middle).help(entry.id)
                            }.disabled(!CodingExactPath.contains(scopePaths, entry.id) && scopePaths.count >= ProjectSubagentLiteralSearchPlan.maxFiles)
                        }
                    }
                }.frame(maxHeight: .infinity).disabled(task != nil)
                if task != nil { HStack { ProgressView().controlSize(.small); Text("Searching only the approved current files…").font(.caption) } }
                HStack {
                    Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Spacer()
                    Text("\(scopePaths.count)/\(ProjectSubagentLiteralSearchPlan.maxFiles) paths").font(.caption).foregroundStyle(.secondary)
                    Button("Approve local search") { run() }.buttonStyle(ActionStyle(.primary)).disabled(!canScan)
                }
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }.padding(22).frame(width: 760, height: 650)
            .onDisappear { task?.cancel() }
    }

    private func receiptBack() {
        receipt = nil; chosen = []; issue = nil
    }
    private func run() {
        guard canScan else { return }
        do {
            try verifyOrigin()
            let captured = scopePaths
            let plan = try ProjectSubagentLiteralSearchPlan(origin: setup.record, resultID: suggestion.resultID,
                number: suggestion.requestNumber, request: suggestion.request, currentScope: setup.scope, index: index, selected: captured)
            issue = nil; chosen = []
            task = Task { @MainActor in
                defer { task = nil }
                do {
                    let found = try await ProjectSubagentLiteralSearchReceipt.scan(plan, stillCurrent: { scopeCurrent && Set(scopePaths.map(CodingExactPath.key)) == Set(captured.map(CodingExactPath.key)) })
                    try Task.checkCancellation()
                    guard scopeCurrent, Set(scopePaths.map(CodingExactPath.key)) == Set(captured.map(CodingExactPath.key)) else { throw ProjectProblem("The exact approved search context changed.") }
                    try verifyOrigin()
                    receipt = found
                } catch is CancellationError {} catch { issue = error.localizedDescription }
            }
        } catch { issue = error.localizedDescription }
    }
}
