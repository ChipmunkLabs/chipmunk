import Foundation
import SwiftUI

/// Pure filtering over the already captured bounded local inventory. The
/// original indices and exact identities survive filtering; a selected item
/// stays visible even if it no longer matches. No refresh or Git operation.
struct ProjectGitLocalSearchResult<Value> {
    struct Row: Identifiable {
        let inventoryIndex: Int
        let value: Value
        let retainedOutsideSearch: Bool
        var id: Int { inventoryIndex }
    }
    let rows: [Row]
    let matchCount: Int
    let inventoryCount: Int
    let queryIsActive: Bool
    var retainedCount: Int { rows.filter(\.retainedOutsideSearch).count }
}

enum ProjectGitLocalSearch {
    static let maxQueryBytes = 512

    /// Limit even a pasted multi-scalar query without splitting a UTF-8
    /// scalar or substituting text. Ordinary short Unicode queries preserve
    /// their exact spelling; matching itself is friendly and case-insensitive.
    static func boundedQuery(_ input: String) -> String {
        let prefix = input.utf8.prefix(maxQueryBytes)
        for omitted in 0...min(3, prefix.count) {
            let bytes = prefix.dropLast(omitted)
            let decoded = String(decoding: bytes, as: UTF8.self)
            if bytes.elementsEqual(decoded.utf8) { return decoded }
        }
        return ""
    }

    static func refs(_ inventory: [ProjectGitHistory.Ref], query: String, retaining: Set<Int>) -> ProjectGitLocalSearchResult<ProjectGitHistory.Ref> {
        filter(inventory, query: query, retaining: retaining) { ref in
            [ref.id, ref.title, ref.kind, ref.historyPickerLabel, ref.oid]
        }
    }

    static func commits(_ inventory: [ProjectGitHistory.Commit], query: String, selectedID: String?) -> ProjectGitLocalSearchResult<ProjectGitHistory.Commit> {
        let selected = selectedID.flatMap { id in inventory.firstIndex { $0.id.utf8.elementsEqual(id.utf8) } }
        return filter(inventory, query: query, retaining: Set([selected].compactMap { $0 })) { commit in
            [commit.id, commit.author, commit.subject]
        }
    }

    static func selectedRefIndex(_ inventory: [ProjectGitHistory.Ref], id: String) -> Int? {
        inventory.firstIndex { $0.id.utf8.elementsEqual(id.utf8) }
    }

    private static func filter<Value>(_ inventory: [Value], query: String, retaining: Set<Int>,
                                      fields: (Value) -> [String]) -> ProjectGitLocalSearchResult<Value> {
        let query = boundedQuery(query).trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [ProjectGitLocalSearchResult<Value>.Row] = [], matchCount = 0
        for (offset, value) in inventory.enumerated() {
            let matches = query.isEmpty || fields(value).contains { $0.localizedStandardContains(query) }
            if matches { matchCount += 1 }
            if matches || retaining.contains(offset) {
                rows.append(.init(inventoryIndex: offset, value: value, retainedOutsideSearch: !matches))
            }
        }
        return .init(rows: rows, matchCount: matchCount, inventoryCount: inventory.count, queryIsActive: !query.isEmpty)
    }

    static func refStatus(_ result: ProjectGitLocalSearchResult<ProjectGitHistory.Ref>, partial: Bool) -> String? {
        if result.inventoryCount == 0 { return "No local snapshots available to search." }
        guard result.queryIsActive else { return nil }
        var message = result.matchCount == 0 ? "No matching local snapshots." : "\(result.matchCount) matching local " + (result.matchCount == 1 ? "snapshot." : "snapshots.")
        if result.retainedCount > 0 { message += " " + (result.retainedCount == 1 ? "The selected snapshot stays visible outside the filter." : "Selected snapshots stay visible outside the filter.") }
        if partial { message += " Only the captured local inventory is searched." }
        return message
    }

    static func retainedCommitStatus(_ result: ProjectGitLocalSearchResult<ProjectGitHistory.Commit>, partial: Bool) -> String? {
        guard result.retainedCount > 0 else { return nil }
        var message = result.matchCount == 0 ? "No matching commits. " : ""
        message += "Your selected commit is retained outside the search."
        if partial { message += " Only the captured local history is searched." }
        return message
    }
}

struct ProjectGitRefSearchField: View {
    @Binding var query: String
    let result: ProjectGitLocalSearchResult<ProjectGitHistory.Ref>
    let partial: Bool
    let loading: Bool
    static let fieldTitle = "Find local branch, tag or commit ID"
    static let clearTitle = "Clear reference search"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField(Self.fieldTitle, text: Binding(get: { query }, set: { query = ProjectGitLocalSearch.boundedQuery($0) }))
                    .workspaceField().accessibilityLabel(Self.fieldTitle)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).help(Self.clearTitle).accessibilityLabel(Self.clearTitle)
                }
            }
            if !loading, let message = ProjectGitLocalSearch.refStatus(result, partial: partial) {
                Text(message).font(.caption).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
