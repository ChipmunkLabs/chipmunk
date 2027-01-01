import ChipmunkCore
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryBackup: Codable {
    enum Issue: String, LocalizedError {
        case busy = "Finish the active work and save any pending changes before backing up or restoring."
        case format = "This backup is damaged or requires a newer version of Chipmunk."
        case size = "The backup exceeds 256 MB. Export individual conversations or use a filesystem backup."
        case destination = "Choose a location outside Chipmunk’s data folder."
        var errorDescription: String? { rawValue }
    }

    var version = 1
    var created = Date()
    var sessions: [Session]
    var projects: ChatProjects
    var chats: ChatIndex
    var team: MiniChipArchive
    var artifacts: [Artifact]
    var schedule: ScheduleArchive
    var chip: ChipHistoryArchive? = nil
    static let maximum = 256 * 1024 * 1024

    var summary: String {
        "\(sessions.count) chats · \(projects.folders.count) projects · \(artifacts.count) artifacts · \(schedule.tasks.count) tasks"
    }

    // The digest detects accidental corruption. Never trust a backup's paths,
    // approvals, account settings or schedule grants.
    private static let header = Data("ChipmunkBackup1\n".utf8)

    func write(to url: URL) async throws {
        try validate()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        var bytes = Self.header
        bytes.append(contentsOf: SHA256.hash(data: data))
        guard data.count + bytes.count <= Self.maximum else { throw Issue.size }
        bytes.append(data)
        try Task.checkCancellation()
        try PrivateFile.write(bytes, to: url)
    }

    static func read(_ url: URL) async throws -> Self {
        guard url.isFileURL else { throw Issue.format }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw Issue.format }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Issue.format }
        guard info.st_size <= maximum else { throw Issue.size }
        let bytes = try file.read(upToCount: maximum + 1) ?? Data()
        let offset = header.count + SHA256.byteCount
        guard bytes.count > offset, bytes.count <= maximum, bytes.starts(with: header) else { throw Issue.format }
        let data = Data(bytes.dropFirst(offset))
        guard SHA256.hash(data: data).elementsEqual(bytes[header.count..<offset]),
              let backup = try? PropertyListDecoder().decode(Self.self, from: data) else { throw Issue.format }
        try backup.validate()
        return backup
    }

    func validate() throws {
        guard version == 1, (Date.distantPast...Date.distantFuture).contains(created),
              chats.valid, team.version == 1, schedule.valid, chip?.valid != false,
              projects.valid,
              Set(artifacts.map(\.id)).count == artifacts.count,
              Set(sessions.map(\.id)).count == sessions.count,
              artifacts.allSatisfy(\.validForStorage),
              team.rooms.values.allSatisfy({ jobs in
                  Set(jobs.map(\.id)).count == jobs.count && jobs.allSatisfy {
                      $0.turns.count <= MiniChipArchive.maxMembers && Set($0.turns.map(\.id)).count == $0.turns.count
                  }
              }) else { throw Issue.format }
    }

    /// Stage a clean library. Publishing the directory is the last step.
    /// A restored profile cannot initiate work until the owner opts back in.
    func install(in parent: URL, id: UUID) async throws {
        try validate()
        let fm = FileManager.default
        let final = parent.appendingPathComponent(id.uuidString, isDirectory: true)
        let stage = parent.appendingPathComponent(".restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              !fm.fileExists(atPath: final.path) else { throw Issue.destination }
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let store = SessionStore(directory: stage.appendingPathComponent("sessions"))
        try await store.importSnapshot(sessions)
        let teamURL = stage.appendingPathComponent("MiniChips")
        try team.save(to: teamURL)
        _ = try MiniChipArchive.load(from: teamURL)
        let workspace = stage.appendingPathComponent("Workspace")
        try WorkspaceArchive(directory: workspace, filename: "artifacts.json")
            .save(ArtifactLibrary.Archive(items: artifacts))
        try WorkspaceArchive(directory: workspace, filename: "chats.json").save(chats)
        if let chip { try ChipHistoryArchive.storage(workspace).save(chip) }
        var paused = schedule.withoutFileGrants()
        paused.hold = nil // A restored library starts with its individual tasks paused.
        for index in paused.tasks.indices { paused.tasks[index].paused = true }
        try WorkspaceArchive(directory: workspace, filename: "schedule.json").save(paused)
        try Task.checkCancellation()
        try fm.moveItem(at: stage, to: final)
    }
}

/// Switching on the next launch leaves the original library and any running
/// storage leases intact. Project links and credentials are never imported.
@MainActor
final class LibraryLocations: ObservableObject {
    static var standard: LibraryLocations {
        LibraryLocations(base: SessionStore.defaultDirectory.deletingLastPathComponent(), preferences: .standard)
    }

    /// An explicit clean start for a temporary workspace. Never accept a path
    /// from the command line or fall back to the primary library on failure.
    static func temporary() -> LibraryLocations {
        let name = "Chipmunk-Temporary-" + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        guard let preferences = UserDefaults(suiteName: name) else {
            fatalError("Cannot open temporary preferences.")
        }
        let locations = LibraryLocations(base: folder, preferences: preferences, temporary: true)
        atexit_b {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        return locations
    }

    struct Profile: Identifiable, Codable, Hashable {
        var id: UUID
        var date: Date
        var label: String { "Restored \(date.formatted(date: .abbreviated, time: .shortened)) · \(id.uuidString.prefix(4))" }
    }

    private static let profilesKey = "libraries.v1"
    private static let nextKey = "nextLibrary.v1"
    let base: URL
    let isTemporary: Bool
    let active: UUID?
    let preferences: UserDefaults
    @Published private(set) var next: UUID?
    @Published private(set) var profiles: [Profile]
    @Published private(set) var restoring = false
    private let indexUnreadable: Bool
    private var launchWriter: FileHandle?
    private var parent: URL { base.appendingPathComponent("Libraries", isDirectory: true) }
    var directory: URL { active.map { parent.appendingPathComponent($0.uuidString, isDirectory: true) } ?? base }
    var projectsKey: String { Self.projectKey(active) }
    static func projectKey(_ id: UUID?) -> String { ChatProjects.key + (id.map { "." + $0.uuidString } ?? "") }
    func label(_ id: UUID?) -> String { profiles.first { $0.id == id }?.label ?? "Original library" }

    init(base: URL, preferences: UserDefaults, temporary: Bool = false) {
        self.base = base
        isTemporary = temporary
        self.preferences = preferences
        let decoded = preferences.data(forKey: Self.profilesKey).flatMap {
            try? PropertyListDecoder().decode([Profile].self, from: $0)
        }
        let all = decoded ?? []
        indexUnreadable = (preferences.object(forKey: Self.profilesKey) != nil && decoded == nil)
            || Set(all.map(\.id)).count != all.count || all.contains { !(Date.distantPast...Date.distantFuture).contains($0.date) }
        let selected = preferences.string(forKey: Self.nextKey).flatMap(UUID.init(uuidString:))
        active = all.first { $0.id == selected }?.id
        next = active
        profiles = all
    }

    deinit { WorkspaceArchiveStamp.releaseWriter(launchWriter) }

    /// Settings and account references are shared across restored libraries.
    /// Take one app-wide lease before constructing the model or reading chats.
    func prepareForLaunch() throws {
        if launchWriter != nil { return }
        let writer: FileHandle?
        do {
            writer = try WorkspaceArchive(directory: base, filename: "library").acquireWriter()
        } catch let error as CocoaError where error.code == .fileLocking {
            throw LibraryLaunch.Issue.inUse
        } catch {
            throw LibraryLaunch.Issue.storage
        }
        var retained = false
        defer { if !retained { WorkspaceArchiveStamp.releaseWriter(writer) } }
        guard !indexUnreadable else { throw LibraryLaunch.Issue.index }
        if preferences.object(forKey: Self.nextKey) != nil || active != nil {
            guard let active, preferences.string(forKey: Self.nextKey).flatMap(UUID.init(uuidString:)) == active,
                  Self.safeFolder(parent), Self.safeFolder(directory) else {
                throw LibraryLaunch.Issue.missing
            }
        }
        // Falling back to an empty project list also loses the local-only
        // policy on each assigned chat. Validate before creating any clients.
        if preferences.object(forKey: projectsKey) != nil {
            guard let bytes = preferences.data(forKey: projectsKey),
                  let projects = try? PropertyListDecoder().decode(ChatProjects.self, from: bytes),
                  projects.valid else {
                throw LibraryLaunch.Issue.projects
            }
        }
        for name in ["sessions", "MiniChips", "Workspace"] {
            let child = directory.appendingPathComponent(name)
            var info = stat()
            if lstat(child.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { throw LibraryLaunch.Issue.storage }
            } else if errno != ENOENT { throw LibraryLaunch.Issue.storage }
            else if active != nil {
                // A published restore always includes all three directories.
                // Recreating one silently would mask a partial move or loss.
                throw LibraryLaunch.Issue.missing
            }
        }
        launchWriter = writer
        retained = true
    }

    private static func safeFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    func makeModel(autoLoad: Bool = true) -> ChatViewModel {
        ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("sessions")),
                      preferences: preferences, miniChipsDirectory: directory.appendingPathComponent("MiniChips"),
                      workspaceDirectory: directory.appendingPathComponent("Workspace"), libraries: self, autoLoad: autoLoad)
    }

    func restore(_ backup: LibraryBackup) async throws {
        guard !isTemporary, !indexUnreadable else { throw LibraryBackup.Issue.destination }
        // Settings can be open in several windows. Serialize publication
        // across the await or two restores can overwrite each other's index.
        guard !restoring else { throw LibraryBackup.Issue.busy }
        restoring = true
        defer { restoring = false }
        let profile = Profile(id: UUID(), date: Date())
        let updated = profiles + [profile]
        let encoded = try PropertyListEncoder().encode(updated)
        let projects = try PropertyListEncoder().encode(backup.projects.unlinked())
        try await backup.install(in: parent, id: profile.id)
        preferences.set(projects, forKey: Self.projectKey(profile.id))
        preferences.set(encoded, forKey: Self.profilesKey)
        profiles = updated
        select(profile.id)
    }

    func select(_ id: UUID?) {
        guard id == nil || profiles.contains(where: { $0.id == id }) else { return }
        next = id
        preferences.set(id?.uuidString, forKey: Self.nextKey)
    }

    func checkDestination(_ url: URL) throws {
        guard url.isFileURL else { throw LibraryBackup.Issue.destination }
        // The save panel may name a file that doesn't exist yet. Check
        // the existing parent, including aliases on case-insensitive disks.
        let directory = base.resolvingSymlinksInPath()
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let target = url.resolvingSymlinksInPath().path
        var relation = FileManager.URLRelationship.other
        try FileManager.default.getRelationship(&relation, ofDirectoryAt: directory, toItemAt: parent)
        guard relation == .other, !target.utf8.elementsEqual(directory.path.utf8), !target.utf8.starts(with: (directory.path + "/").utf8) else {
            throw LibraryBackup.Issue.destination
        }
    }
}

struct LibrarySettings: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var libraries: LibraryLocations
    @State private var candidate: LibraryBackup?
    @State private var result = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Library backups", systemImage: "archivebox").font(.headline)
            Text("Back up chats, drafts, projects, MiniChips, artifacts, schedules and results. Save the unencrypted file somewhere private.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Includes saved source snapshots. Excludes accounts, keys, folder links, file permissions, project folders and Chip’s temporary chat.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Back up…", action: export).buttonStyle(ActionStyle(.primary))
                Button("Restore…", action: chooseBackup).buttonStyle(ActionStyle())
                if busy { ProgressView().controlSize(.small) }
            }.disabled(busy || libraries.restoring || !model.canReset)
            if !result.isEmpty { Text(result).font(.callout).textSelection(.enabled) }
            if !libraries.profiles.isEmpty {
                Text("Active · \(libraries.label(libraries.active))").font(.callout.weight(.medium))
                Menu {
                    Button("Original library") { libraries.select(nil) }
                    ForEach(libraries.profiles) { item in Button(item.label) { libraries.select(item.id) } }
                } label: { Text("Open on launch · \(libraries.label(libraries.next))") }
                .fixedSize().disabled(libraries.restoring)
                if libraries.active != libraries.next {
                    Text("Quit and reopen Chipmunk to switch libraries. Only the active library runs scheduled tasks.")
                        .font(.callout).foregroundStyle(Color.warmAccent)
                }
            }
        }
        .confirmationDialog("Restore as a separate library?", isPresented: Binding(
            get: { candidate != nil }, set: { if !$0 { candidate = nil } }
        ), titleVisibility: .visible, presenting: candidate) { backup in
            Button("Restore on this Mac") {
                perform {
                    try await libraries.restore(backup)
                    return "Restore complete. Your current library is unchanged."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { backup in
            Text("\(backup.created.formatted())\n\(backup.summary)\nThe restored copy opens on next launch. Tasks start paused and project folders must be linked again.")
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Chipmunk-\(Date.now.ISO8601Format().prefix(10)).chipbackup"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            try libraries.checkDestination(url)
            let snapshot = try await model.librarySnapshot()
            try await snapshot.write(to: url)
            return "Backed up \(snapshot.summary) to \(url.lastPathComponent)."
        }
    }

    private func chooseBackup() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            candidate = try await LibraryBackup.read(url)
            return ""
        }
    }

    private func perform(_ action: @escaping () async throws -> String) {
        guard !busy else { return }
        result = ""
        busy = true
        Task {
            defer { busy = false }
            do { result = try await action() }
            catch { result = "Couldn’t complete the operation. \(error.localizedDescription)" }
        }
    }
}
