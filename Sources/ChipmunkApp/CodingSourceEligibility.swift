import Foundation

/// User-selected project source paths must match the exact original index
/// entries and current Git visibility policy. Never replace a selection with
/// newly eligible files or infer a path from an untrusted tool result.
enum CodingSourceEligibility {
    static func samePaths(_ lhs: Set<String>, _ rhs: Set<String>) -> Bool {
        Set(lhs.map { Data($0.utf8) }) == Set(rhs.map { Data($0.utf8) })
    }

    static func validate(paths: Set<String>, in index: ProjectIndex) async throws {
        guard !index.sourceScopeBlocked else { throw ProjectProblem(index.issue ?? "The selected source scope is unavailable.") }
        let wanted = Set(paths.map { Data($0.utf8) })
        let entries = index.entries.filter { !$0.missing && wanted.contains(Data($0.id.utf8)) }
        guard entries.count == wanted.count, Set(entries.map { Data($0.id.utf8) }) == wanted else {
            throw ProjectProblem("The exact selected source paths are no longer available in the reviewed index.")
        }
        try await index.validateCurrentEligibility(entries)
        try Task.checkCancellation()
    }
}
