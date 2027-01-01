import Foundation

/// Compare independently accepted candidate replacement receipts. Agreement
/// means identical proposed bytes at the same reviewed path, not a proof of
/// correctness. Disjoint or conflicting alternatives are never merged.
struct ProjectSubagentCandidateAgreement: Equatable {
    struct Pair: Equatable {
        let firstID: UUID
        let secondID: UUID
        let identicalPaths: [String]
        let conflictingPaths: [String]
        let onlyFirstPaths: [String]
        let onlySecondPaths: [String]

        var exactSameCandidate: Bool {
            !identicalPaths.isEmpty && conflictingPaths.isEmpty &&
                onlyFirstPaths.isEmpty && onlySecondPaths.isEmpty
        }
        var disjoint: Bool { identicalPaths.isEmpty && conflictingPaths.isEmpty }
        var paths: [String] { (identicalPaths + conflictingPaths + onlyFirstPaths + onlySecondPaths).sorted() }

        var label: String {
            if exactSameCandidate { return "Both roles propose the same exact replacement bytes." }
            if disjoint { return "The alternatives change disjoint files. No combination is proposed." }
            if !conflictingPaths.isEmpty { return "Different replacement bytes are proposed for shared files." }
            return "The alternatives agree on shared changed files, but cover different paths."
        }
    }

    struct Entry: Equatable {
        let id: UUID
        let changes: [ProjectSubagentCandidatePacket.Change]
    }

    let entries: [Entry]

    init(entries: [Entry]) {
        self.entries = entries
    }

    func pair(_ first: UUID, _ second: UUID) -> Pair? {
        guard first != second, let a = entries.first(where: { $0.id == first }),
              let b = entries.first(where: { $0.id == second }),
              !a.changes.isEmpty, !b.changes.isEmpty,
              a.changes.allSatisfy(\.valid), b.changes.allSatisfy(\.valid),
              Set(a.changes.map(\.path)).count == a.changes.count,
              Set(b.changes.map(\.path)).count == b.changes.count else { return nil }
        let left = Dictionary(uniqueKeysWithValues: a.changes.map { (CodingExactPath.key($0.path), $0) })
        let right = Dictionary(uniqueKeysWithValues: b.changes.map { (CodingExactPath.key($0.path), $0) })
        let shared = Set(left.keys).intersection(right.keys)
        let same = shared.filter { left[$0] == right[$0] }
        func paths(_ keys: Set<Data>, from map: [Data: ProjectSubagentCandidatePacket.Change]) -> [String] {
            keys.sorted(by: { $0.lexicographicallyPrecedes($1) }).compactMap { map[$0]?.path }
        }
        return .init(firstID: first, secondID: second, identicalPaths: paths(same, from: left),
                     conflictingPaths: paths(shared.subtracting(same), from: left),
                     onlyFirstPaths: paths(Set(left.keys).subtracting(right.keys), from: left),
                     onlySecondPaths: paths(Set(right.keys).subtracting(left.keys), from: right))
    }

    func identicalPeers(for id: UUID) -> [UUID] {
        entries.filter { $0.id != id && pair(id, $0.id)?.exactSameCandidate == true }.map(\.id)
    }
}

extension ProjectSubagentCandidateContext {
    var agreement: ProjectSubagentCandidateAgreement {
        .init(entries: candidates.map { .init(id: $0.id, changes: $0.packet.changes) })
    }
}
