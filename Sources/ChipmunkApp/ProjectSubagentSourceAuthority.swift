import Foundation

/// Ephemeral exact indexed path eligibility for a reviewed source action.
/// The index inventory check is metadata-only; raw source disclosure still
/// requires the ordinary explicit owner-selected ProjectQuestion snapshots.
struct ProjectSubagentSourceAuthority: Sendable {
    let index: ProjectIndex
    let entries: [ProjectEntry]

    init(index: ProjectIndex, names: Set<String>, maximum: Int = ProjectQuestion.maxFiles) throws {
        guard (1...maximum).contains(names.count) else { throw ProjectProblem("Choose a bounded source selection.") }
        let keys = Set(names.map { Data($0.utf8) })
        let selected = index.entries.filter { !$0.missing && keys.contains(Data($0.id.utf8)) }
        guard selected.count == names.count, Set(selected.map { Data($0.id.utf8) }) == keys else {
            throw ProjectProblem("The selected exact source paths are no longer in the current project index.")
        }
        self.index = index; entries = selected
    }

    func matches(_ request: ProjectQuestion) -> Bool {
        index.root == request.root && index.snapshot == request.source &&
            Set(entries.map { Data($0.id.utf8) }) == Set(request.files.map { Data($0.id.utf8) })
    }

    func matches(root: ProjectFolderScope, snapshot: UUID, receipts: [ProjectSubagentSourceReceipt]) -> Bool {
        index.root == root && index.snapshot == snapshot &&
            Set(entries.map { Data($0.id.utf8) }) == Set(receipts.map { Data($0.path.utf8) }) && entries.count == receipts.count
    }

    func validate() async throws {
        try Task.checkCancellation()
        try await index.validateCurrentEligibility(entries)
        try Task.checkCancellation()
    }
}
