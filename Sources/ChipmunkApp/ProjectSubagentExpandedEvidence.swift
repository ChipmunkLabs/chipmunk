import Foundation
import SwiftUI

/// An editable prefill for a wholly new review. Path names are checked only
/// against the current owner-selected project index. No source bytes are read
/// and no prior model reply or approval is transferred to the new requests.
struct ProjectSubagentExpandedSetup: Identifiable {
    struct Suggestion: Identifiable {
        enum Availability: String {
            case selectable = "In current project index · owner may select"
            case alreadyReviewed = "Already included in original review"
            case unavailable = "Not in current project index"
            case unsupported = "Unsupported path · cannot select"
            case roundLimit = "Investigation limit reached · start an independent task"
        }
        let id: String
        let resultID: UUID
        let requestNumber: Int
        let role: String
        let request: ProjectSubagentEvidenceRequest
        let availability: Availability
    }
    struct QuerySuggestion: Identifiable {
        let id: String
        let resultID: UUID
        let requestNumber: Int
        let role: String
        let request: ProjectSubagentSearchRequest
        let available: Bool
    }
    let id = UUID()
    let record: ProjectSubagentRecord
    let scope: ProjectSubagentScope
    let indexID: UUID
    let root: ProjectFolderScope
    let brief: String
    let names: Set<String>
    let missingPaths: [String]
    let roles: Set<ProjectSubagentRole>
    let workerSetups: [ProjectSubagentWorkerSetup]
    let execution: MiniTaskPlan.Execution
    let format: ProjectSubagentReviewFormat
    let synthesis: Bool
    let suggestions: [Suggestion]
    let querySuggestions: [QuerySuggestion]
    var fileLimit: Int { format == .patchCandidates ? ProjectBatchSelection.maxFiles : ProjectQuestion.maxFiles }

    init(from record: ProjectSubagentRecord, currentScope: ProjectSubagentScope, index: ProjectIndex) throws {
        guard record.valid, record.phase != .working, record.scope == currentScope,
              currentScope.project == index.root.identity else {
            throw ProjectProblem("Choose a closed report in the current exact project and provider scope.")
        }
        let paths = index.entries.filter { !$0.missing }.map(\.id)
        func indexed(_ path: String) -> Bool { paths.contains(where: { $0.utf8.elementsEqual(path.utf8) }) }
        self.record = record; scope = currentScope; indexID = index.snapshot; root = index.root
        brief = record.brief
        names = Set(record.paths.filter(indexed))
        missingPaths = record.paths.filter { !indexed($0) }
        roles = Set(record.results.compactMap(\.role))
        workerSetups = record.workerSetups ?? record.results.map {
            .init(role: $0.role, modelID: record.modelName, focus: "")
        }
        execution = record.execution ?? .serial
        format = record.reviewFormat ?? .narrative
        synthesis = record.results.last?.role == nil
        suggestions = record.completedWorkers.flatMap { result -> [Suggestion] in
            guard let evidence = result.evidence, evidence.issue == nil else { return [] }
            return evidence.evidenceRequests.enumerated().map { offset, request in
                let status: Suggestion.Availability
                if !request.eligibleRelativePath { status = .unsupported }
                else if record.paths.contains(where: { $0.utf8.elementsEqual(request.path.utf8) }) { status = .alreadyReviewed }
                else if indexed(request.path) {
                    status = (record.investigationLink?.round ?? 0) >= ProjectSubagentInvestigationLink.maxAdditionalRounds ? .roundLimit : .selectable
                }
                else { status = .unavailable }
                return .init(id: "R-" + result.id.uuidString + ":" + String(offset + 1), resultID: result.id,
                             requestNumber: offset + 1, role: result.title, request: request, availability: status)
            }
        }
        querySuggestions = record.completedWorkers.flatMap { result -> [QuerySuggestion] in
            guard let evidence = result.evidence, evidence.issue == nil else { return [] }
            return evidence.searchRequests.enumerated().map { offset, request in
                .init(id: "Q-" + result.id.uuidString + ":" + String(offset + 1), resultID: result.id,
                      requestNumber: offset + 1, role: result.title, request: request,
                      available: request.valid && (record.investigationLink?.round ?? 0) < ProjectSubagentInvestigationLink.maxAdditionalRounds)
            }
        }
    }

    /// Bind chosen search hits to the exact earlier local search and original
    /// query. This is metadata only; current source bytes are inspected in
    /// the separately reviewed fresh ProjectQuestion.
    func validatedSearches(_ selections: [ProjectSubagentSearchSelection], selected: Set<String>,
                           in index: ProjectIndex, scope currentScope: ProjectSubagentScope) throws -> [ProjectSubagentAcceptedSearch] {
        guard currentScope == scope, index.snapshot == indexID, index.root == root,
              selections.count <= 6 * ProjectSubagentEvidencePacket.maxEvidenceRequests else {
            throw ProjectProblem("Reopen the original exact search and current project.")
        }
        if selections.isEmpty { return [] }
        let digest = try ProjectSubagentInvestigationLink.fingerprint(record)
        var accepted: [ProjectSubagentAcceptedSearch] = []
        for selection in selections {
            let plan = selection.receipt.plan
            guard plan.scope == scope, plan.index.root == root, plan.index.snapshot == indexID,
                  plan.originID == record.id, plan.originDigest == digest,
                  querySuggestions.contains(where: { $0.available && $0.resultID == plan.resultID &&
                      $0.requestNumber == plan.number && $0.request.exact(plan.request) }) else {
                throw ProjectProblem("The exact original literal request or approved local search changed.")
            }
            for path in selection.paths where CodingExactPath.contains(selected, path) {
                guard !record.paths.contains(where: { $0.utf8.elementsEqual(path.utf8) }),
                      index.entries.contains(where: { !$0.missing && $0.id.utf8.elementsEqual(path.utf8) }),
                      let hit = selection.receipt.hits.first(where: { $0.source.path.utf8.elementsEqual(path.utf8) }) else {
                    throw ProjectProblem("Choose only new indexed paths from these explicit literal search receipts.")
                }
                let proof = try ProjectSubagentAcceptedSearch(receipt: selection.receipt, hit: hit)
                guard proof.matches(record) else { throw ProjectProblem("The exact selected literal query is unavailable.") }
                accepted.append(proof)
            }
        }
        guard accepted.count <= 6 * ProjectSubagentEvidencePacket.maxEvidenceRequests,
              Set(accepted.map(\.id)).count == accepted.count else {
            throw ProjectProblem("Choose at most 18 distinct exact query/file observations for one new review.")
        }
        return accepted.sorted { $0.id < $1.id }
    }

    /// Pure path-selection validation. Any actual source disclosure happens
    /// later through the ordinary reviewed ProjectQuestion and new approval.
    func validateSelected(_ selected: Set<String>, in index: ProjectIndex, scope currentScope: ProjectSubagentScope,
                          searchSelections: [ProjectSubagentSearchSelection] = []) throws {
        guard currentScope == scope, index.snapshot == indexID, index.root == root, selected.count <= fileLimit else {
            throw ProjectProblem("The project or provider changed, or too many sources were selected. Reopen the evidence setup.")
        }
        let searched = try validatedSearches(searchSelections, selected: selected, in: index, scope: currentScope)
        let allowed = Array(names) + suggestions.filter { $0.availability == .selectable }.map(\.request.path) + searched.map(\.path)
        guard selected.allSatisfy({ path in
            allowed.contains(where: { $0.utf8.elementsEqual(path.utf8) }) &&
                index.entries.contains(where: { !$0.missing && $0.id.utf8.elementsEqual(path.utf8) })
        }) else {
            throw ProjectProblem("Choose only the available original or explicitly suggested indexed paths. No file was read.")
        }
    }
}

struct ProjectSubagentExpandedEvidenceView: View {
    let setup: ProjectSubagentExpandedSetup
    let replaceCurrent: Bool
    let stillCurrent: () -> Bool
    var currentIndex: (() -> ProjectIndex?)? = nil
    var verifyOrigin: (() throws -> Void)? = nil
    var applySearch: ((Set<String>, [ProjectSubagentSearchSelection]) throws -> Void)? = nil
    let apply: (Set<String>) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var issue: String?
    @State private var confirm = false
    @State private var searchSuggestion: ProjectSubagentExpandedSetup.QuerySuggestion?
    @State private var searchSelections: [ProjectSubagentSearchSelection] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "doc.badge.plus", title: "Expand evidence for a new review",
                         detail: "Explicit path choice · local searches only by separate approval")
            if (setup.record.investigationLink?.round ?? 0) >= ProjectSubagentInvestigationLink.maxAdditionalRounds {
                Label("This investigation has reached its three explicit follow-up rounds. You can start a wholly new task manually; no additional request is inherited.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Select which original and additional project paths you want to investigate. Reviewer requests are untrusted suggestions only. Path suggestions open no contents here. Literal searches require a separate local read approval. Review all selected fresh snapshots and separately approve every new model call afterward.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView { evidenceRows }.frame(maxHeight: .infinity)
            Text("\(selected.count) / \(setup.fileLimit) current paths · duplicate suggestions for the same path select it once. No previous model response or approval is included in the new task brief.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Use selected paths in fresh setup") {
                    if replaceCurrent { confirm = true } else { submit() }
                }.buttonStyle(ActionStyle(.primary)).disabled(!stillCurrent() || selected.count > setup.fileLimit)
            }
        }.padding(22).frame(width: 730, height: 650)
            .onAppear { selected = setup.names }
            .sheet(item: $searchSuggestion) { suggestion in
                if let index = currentIndex?(), let verifyOrigin, index.root == setup.root, index.snapshot == setup.indexID {
                    ProjectSubagentLiteralSearchView(setup: setup, suggestion: suggestion, index: index, existingSelection: selected,
                        stillCurrent: { stillCurrent() && currentIndex?()?.snapshot == setup.indexID },
                        verifyOrigin: verifyOrigin, apply: acceptSearch)
                } else {
                    Text("The original exact indexed project changed. Close and reopen the evidence setup.").padding(25)
                }
            }
            .confirmationDialog("Replace the current unsent review setup?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Replace setup") { submit() }
            } message: { Text("Only the editable source and role setup changes. Existing saved reports remain intact.") }
    }

    private struct PathRow: Identifiable {
        let path: String
        var id: Data { CodingExactPath.key(path) }
    }
    private var evidenceRows: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Original source paths").font(.headline)
            ForEach(setup.record.paths.map { PathRow(path: $0) }) { row in originalRow(row.path) }
            Divider()
            Text("Model-requested additional evidence").font(.headline)
            if setup.suggestions.isEmpty {
                Text("No typed additional-path requests were saved. You can still adjust the fresh task's source choices manually afterward.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(setup.suggestions) { suggestion in pathSuggestionRow(suggestion) }
            queryRows
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private func originalRow(_ path: String) -> some View {
        if CodingExactPath.contains(setup.names, path) { selectablePathRow(path) }
        else {
            Label { Text(verbatim: path + " · no longer indexed") } icon: { Image(systemName: "exclamationmark.triangle") }
                .foregroundStyle(.orange).font(.caption)
        }
    }
    private func selectablePathRow(_ path: String) -> some View {
        Toggle(isOn: selection(path)) { Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path) }
            .disabled(!canSelect(path))
    }
    private func canSelect(_ path: String) -> Bool {
        if CodingExactPath.contains(selected, path) { return true }
        // Swift String Set cannot represent two canonically equivalent raw
        // path spellings. Never silently substitute a selected alias.
        return !selected.contains(path) && selected.count < setup.fileLimit
    }
    private func pathSuggestionRow(_ suggestion: ProjectSubagentExpandedSetup.Suggestion) -> some View {
        let subtitle = suggestion.role + " · " + suggestion.availability.rawValue
        let color = suggestion.availability == .unsupported ? Color.orange : Color.secondary
        return VStack(alignment: .leading, spacing: 4) {
            pathSuggestionHeading(suggestion)
            Text(verbatim: subtitle).font(.caption).foregroundStyle(color)
            Text(verbatim: suggestion.request.reason).font(.caption).textSelection(.enabled)
            Text(verbatim: suggestion.id).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
    @ViewBuilder private func pathSuggestionHeading(_ suggestion: ProjectSubagentExpandedSetup.Suggestion) -> some View {
        let path = suggestion.request.path
        if suggestion.availability == .selectable {
            Toggle(isOn: selection(path)) { Text(verbatim: path).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).help(path) }
                .disabled(!canSelect(path))
        } else {
            Label { Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path) } icon: {
                Image(systemName: suggestion.availability == .alreadyReviewed ? "checkmark.circle" : "exclamationmark.triangle")
            }.font(.callout.weight(.medium))
        }
    }
    @ViewBuilder private var queryRows: some View {
        if !setup.querySuggestions.isEmpty {
            Divider()
            Text("Suggested literal searches").font(.headline)
            ForEach(setup.querySuggestions) { query in querySuggestionRow(query) }
            if !searchSelections.isEmpty {
                Text("Owner-selected local search hits").font(.headline)
                ForEach(exactSearchRows) { row in
                    selectablePathRow(row.path)
                }
                Text("Search excerpts are not forwarded. The exact source version and literal match must be revalidated in the next source review.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var exactSearchRows: [PathRow] {
        var seen = Set<Data>()
        return searchSelections.flatMap { Array($0.paths) }
            .sorted(by: { CodingExactPath.key($0).lexicographicallyPrecedes(CodingExactPath.key($1)) })
            .filter { seen.insert(CodingExactPath.key($0)).inserted }.map { PathRow(path: $0) }
    }
    private func querySuggestionRow(_ query: ProjectSubagentExpandedSetup.QuerySuggestion) -> some View {
        let subtitle = query.role + " · " + query.id
        let disabled = !query.available || currentIndex == nil || verifyOrigin == nil || applySearch == nil || !stillCurrent()
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: query.request.query).font(.system(.callout, design: .monospaced).weight(.medium)).textSelection(.enabled)
            Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: query.request.reason).font(.caption).textSelection(.enabled)
            Button("Review local search scope…") { searchSuggestion = query }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(disabled)
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
    private func selection(_ path: String) -> Binding<Bool> {
        Binding(get: { CodingExactPath.contains(selected, path) }, set: { included in
            if included { if canSelect(path) { selected.insert(path) } }
            else if CodingExactPath.contains(selected, path) { selected.remove(path) }
        })
    }
    private func acceptSearch(_ selection: ProjectSubagentSearchSelection) throws {
        guard stillCurrent(), let current = currentIndex?(), applySearch != nil, let verifyOrigin,
              current.snapshot == setup.indexID else { throw ProjectProblem("The original indexed project changed.") }
        try verifyOrigin()
        let plan = selection.receipt.plan
        let sameQuery: (ProjectSubagentSearchSelection) -> Bool = {
            $0.receipt.plan.resultID == plan.resultID && $0.receipt.plan.number == plan.number
        }
        let replaced = searchSelections.filter(sameQuery)
        let next = searchSelections.filter { !sameQuery($0) } + [selection]
        let allowedKeys = Set((Array(setup.names) + setup.suggestions.filter { $0.availability == .selectable }.map(\.request.path)
            + next.flatMap { Array($0.paths) }).map(CodingExactPath.key))
        let oldOnlyKeys = Set(replaced.flatMap { Array($0.paths) }.map(CodingExactPath.key)).subtracting(allowedKeys)
        let updated = Set(selected.filter { !oldOnlyKeys.contains(CodingExactPath.key($0)) }).union(selection.paths)
        guard updated.count <= setup.fileLimit, selection.paths.allSatisfy({ CodingExactPath.contains(updated, $0) }) else {
            throw ProjectProblem("Choose fewer original or additional paths, or remove a selected canonically equivalent path, before adding these exact search hits.")
        }
        try setup.validateSelected(updated, in: current, scope: setup.scope, searchSelections: next)
        selected = updated; searchSelections = next; issue = nil
    }
    private func submit() {
        do {
            guard stillCurrent() else { throw ProjectProblem("The current project or provider changed.") }
            if let applySearch { try applySearch(selected, searchSelections) }
            else { guard searchSelections.isEmpty else { throw ProjectProblem("Reopen the current evidence setup.") }; try apply(selected) }
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
