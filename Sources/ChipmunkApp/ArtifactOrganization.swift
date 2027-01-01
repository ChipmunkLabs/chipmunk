import Foundation

struct ArtifactCollectionQuery {
    enum Project: Equatable, Hashable {
        case all, unfiled, project(UUID)
    }

    enum Order: String, CaseIterable, Hashable {
        case recent = "Recently edited", name = "Title", oldest = "Oldest edited"
    }

    var query = ""
    var kind: Artifact.Kind?
    var project: Project = .all
    var pinnedOnly = false
    var order: Order = .recent
    var tag: String?

    func matching(_ items: [Artifact], knownProjects: Set<UUID>) -> [Artifact] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            if let kind, kind != item.kind { return false }
            if pinnedOnly && !item.pinned { return false }
            if let tag, !item.tags.contains(where: { ArtifactMetadata.key($0) == ArtifactMetadata.key(tag) }) { return false }
            switch project {
            case .all: break
            case .unfiled:
                if let id = item.projectID, knownProjects.contains(id) { return false }
            case .project(let id): if item.projectID != id || !knownProjects.contains(id) { return false }
            }
            return term.isEmpty || item.displayTitle.localizedStandardContains(term) ||
                item.language.localizedStandardContains(term) || item.body.localizedStandardContains(term) ||
                item.tags.contains { $0.localizedStandardContains(term) }
        }.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            switch order {
            case .recent:
                if $0.modified != $1.modified { return $0.modified > $1.modified }
            case .oldest:
                if $0.modified != $1.modified { return $0.modified < $1.modified }
            case .name:
                let compare = $0.displayTitle.localizedStandardCompare($1.displayTitle)
                if compare != .orderedSame { return compare == .orderedAscending }
            }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}
