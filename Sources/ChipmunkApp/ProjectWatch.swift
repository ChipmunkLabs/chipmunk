import Foundation

/// The grant follows the selected relative filename through normal atomic
/// saves. It never follows a new project root, hidden entry or symbolic link.
struct ProjectWatch: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let projectID: UUID
    let relative: String
    private(set) var identity: Data?

    var valid: Bool {
        ProjectFolderScope.permitted(relative) && (identity == nil || identity?.count == 32)
    }
    var name: String { (relative as NSString).lastPathComponent }
    var authorized: Bool { identity != nil }
    mutating func revoke() { identity = nil }

    init(project: UUID, root: ProjectFolderScope, path: String) throws {
        id = UUID()
        projectID = project
        relative = path
        identity = root.identity
        guard valid, try root.url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
            throw ProjectProblem("Choose one text file inside a linked project on this Mac.")
        }
    }

    static func choose(_ file: URL, project: ChatProjects.Project) throws -> (Self, ProjectFile) {
        guard case .local(let path) = project.folder, file.isFileURL else {
            throw ProjectProblem("Link a local folder to this project first.")
        }
        let root = try ProjectFolderScope(URL(fileURLWithPath: path))
        // Normalize a system /var or /tmp alias at the project boundary
        // only. Do not resolve any link in the selected relative filename.
        let parts = file.pathComponents
        let rootCount = root.url.standardizedFileURL.pathComponents.count
        let selectedCount = URL(fileURLWithPath: path).pathComponents.count
        for count in Set([rootCount, selectedCount, root.url.pathComponents.count]) where count < parts.count {
            let prefix = URL(fileURLWithPath: NSString.path(withComponents: Array(parts.prefix(count))))
            guard (try? ProjectFolderScope(prefix)) == root else { continue }
            let relative = parts.dropFirst(count).joined(separator: "/")
            let watch = try Self(project: project.id, root: root, path: relative)
            return (watch, try watch.read(from: root))
        }
        throw ProjectProblem("Choose a file inside the selected project.")
    }

    func projectPath(in projects: ChatProjects) -> String? {
        guard authorized,
              case .local(let path) = projects.folders.first(where: { $0.id == projectID })?.folder else { return nil }
        return path
    }

    func openRoot(_ path: String) throws -> ProjectFolderScope {
        let root = try ProjectFolderScope(URL(fileURLWithPath: path))
        guard identity == root.identity, valid,
              try root.url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
            throw ProjectProblem("The project folder changed. Choose the source file again.")
        }
        return root
    }

    func read(from root: ProjectFolderScope) throws -> ProjectFile {
        guard identity == root.identity, valid else { throw ProjectProblem("Choose the source file again.") }
        let file = try root.read(relative)
        guard file.byteCount <= ScheduleEvidence.limit else {
            throw ProjectProblem("The project file exceeds 24 KB. Choose a smaller source.")
        }
        return file
    }

    func capture(in path: String, at date: Date) async throws -> ScheduleEvidence {
        try Task.checkCancellation()
        let file = try read(from: openRoot(path))
        try Task.checkCancellation()
        return ScheduleEvidence(file: file, watch: self, at: date)
    }
}

extension ScheduleArchive {
    /// Exported bytes and imported data never confer permission to read a
    /// local file, even when restoring onto the same Mac and project name.
    func withoutFileGrants() -> Self {
        var copy = self
        for index in copy.tasks.indices { copy.tasks[index].scope?.file?.revoke() }
        return copy
    }
}
