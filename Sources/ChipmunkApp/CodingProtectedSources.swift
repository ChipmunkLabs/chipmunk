import Foundation

/// Owner-designated read-only project files (often tests/fixtures/config).
/// They are excluded from every edit proposal and checked against immutable
/// full-file snapshots. This detects drift; it does not sandbox project test
/// code or prohibit an outside process from changing those files.
struct CodingProtectedSources {
    static let maxFiles = 4
    static let maxBytes = 24 * 1024
    let files: [ProjectFile]
    let byteCount: Int

    init(names: Set<String>, excluding editable: Set<String>, index: ProjectIndex) throws {
        guard !index.sourceScopeBlocked, names.count <= Self.maxFiles, names.isDisjoint(with: editable) else {
            throw ProjectProblem("Protect up to four distinct read-only files that are not selected for editing.")
        }
        let wanted = Set(names.map { Data($0.utf8) })
        let entries = index.entries.filter { wanted.contains(Data($0.id.utf8)) && !$0.missing }
        guard entries.count == wanted.count, Set(entries.map { Data($0.id.utf8) }) == wanted else {
            throw ProjectProblem("A protected reference is missing or unavailable. Refresh and review the current setup.")
        }
        var total = 0, snapshots: [ProjectFile] = []
        for entry in entries {
            let file = try index.root.read(entry.id)
            total += file.byteCount + file.id.utf8.count
            guard total <= Self.maxBytes else { throw ProjectProblem("Protected read-only files must fit in 24 KB total.") }
            snapshots.append(file)
        }
        files = snapshots
        byteCount = total
    }

    var names: Set<String> { Set(files.map(\.id)) }

    func validate(in root: ProjectFolderScope) throws {
        for file in files {
            guard try root.read(file.id).sameVersion(as: file) else {
                throw ProjectProblem("Protected read-only file changed: \(file.id). No result verifies the original reviewed setup.")
            }
        }
    }

    func sameVersions(as other: Self) -> Bool {
        files.count == other.files.count && zip(files, other.files).allSatisfy { $0.0.sameVersion(as: $0.1) }
    }

    /// Optional protected snapshots can be disclosed only under the same
    /// aggregate source limit as the existing guided model request. They are
    /// still not numbered editable files or candidates for replacements.
    func canDisclose(with editable: [ProjectFile]) -> Bool {
        editable.reduce(byteCount) { $0 + $1.byteCount + $1.id.utf8.count } <= ProjectQuestion.maxBytes
    }
}
