import Foundation

/// Guided coding owns local exact snapshots independently of the much smaller
/// model disclosure budget. Unlike ProjectQuestion, this type has no remote
/// answer operation; the only disclosure route is the workflow's prompt.
struct CodingWorkflowSelection {
    static let maxLocalBytes = 256 * 1024
    let question: String
    let files: [ProjectFile]
    let root: ProjectFolderScope
    let source: UUID

    var requiresFocusedSource: Bool {
        files.reduce(0) { $0 + $1.byteCount + $1.id.utf8.count } > ProjectQuestion.maxBytes
    }

    init(question: String, names: Set<String>, index: ProjectIndex) throws {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !index.sourceScopeBlocked, (1...4096).contains(trimmed.utf8.count), (1...ProjectBatchSelection.maxFiles).contains(names.count) else {
            throw ProjectProblem("Provide a goal of up to 4 KB and choose one to five local source files.")
        }
        let wanted = Set(names.map { Data($0.utf8) })
        let entries = index.entries.filter { wanted.contains(Data($0.id.utf8)) && !$0.missing }
        guard entries.count == wanted.count, Set(entries.map { Data($0.id.utf8) }) == wanted else { throw ProjectProblem("Refresh and choose the same project files again.") }
        var snapshots = [ProjectFile](), total = 0
        for entry in entries {
            let file = try index.root.read(entry.id)
            total += file.byteCount
            guard total <= Self.maxLocalBytes else { throw ProjectProblem("Keep the local exact source snapshots within 256 KB in total; model disclosure has a separate smaller limit.") }
            snapshots.append(file)
        }
        self.question = trimmed; files = snapshots; root = index.root; source = index.snapshot
    }
}
