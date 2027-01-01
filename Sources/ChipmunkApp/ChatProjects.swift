import ChipmunkCore
import Foundation

/// A working folder is separate from the app-owned session store.
/// Finder manages network credentials and mounts.
enum ProjectFolder: Codable, Equatable {
    case local(path: String)
    case remote(host: String, path: String)

    var label: String {
        switch self {
        case .local(let path): return path
        case .remote(let host, let path): return "\(host):\(path)"
        }
    }

    static func remoteLocation(host: String, path: String) -> Self? {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }),
              path.hasPrefix("/"), !path.contains(where: \.isNewline) else { return nil }
        return .remote(host: host, path: path)
    }
}

struct ChatProjects: Codable, Equatable {
    enum Tint: String, Codable, CaseIterable {
        case theme, red, yellow, green, blue, purple, pink
    }

    struct Project: Identifiable, Codable, Equatable {
        let id: UUID
        var name: String
        var folder: ProjectFolder?
        var tint: Tint?
        var localOnly: Bool?
        var instructionBrief: ProjectInstructionBrief? = nil
    }

    static let key = "chatProjects.v1"
    private(set) var folders: [Project] = []
    private var membership: [String: UUID] = [:]
    // Optional for migration from the project-only preferences format.
    private var chatFolders: [String: ProjectFolder]?

    static func load(from defaults: UserDefaults?, name: String = Self.key) -> Self {
        guard let data = defaults?.data(forKey: name),
              let decoded = try? PropertyListDecoder().decode(Self.self, from: data)
        else { return Self() }
        return decoded
    }

    func save(to defaults: UserDefaults?, name: String = Self.key) {
        guard let defaults, let data = try? PropertyListEncoder().encode(self) else { return }
        defaults.set(data, forKey: name)
    }

    func unlinked() -> Self {
        var copy = self
        copy.chatFolders = nil
        for index in copy.folders.indices { copy.folders[index].folder = nil }
        return copy
    }

    func project(for chatID: String?) -> Project? {
        guard let chatID, let id = membership[chatID] else { return nil }
        return folders.first { $0.id == id }
    }

    /// Use the persisted membership index, not the visible session list.
    /// Missing/corrupt session summaries must not hide an assignment during
    /// conservative sidebar section migration.
    func chatIDs(in projectID: UUID) -> [String] {
        guard folders.contains(where: { $0.id == projectID }) else { return [] }
        return membership.compactMap { $0.value == projectID ? $0.key : nil }
    }

    /// An orphaned assignment cannot be treated as an ordinary unassigned chat:
    /// its missing project may have carried a local-only policy. Preserve the
    /// stored bytes and let launch/restore fail closed rather than guessing.
    var valid: Bool {
        let ids = Set(folders.map(\.id))
        return ids.count == folders.count && membership.values.allSatisfy(ids.contains)
            && folders.allSatisfy { $0.instructionBrief?.valid != false }
    }

    func folder(for chatID: String?) -> ProjectFolder? {
        guard let chatID else { return nil }
        if let project = project(for: chatID) { return project.folder }
        return chatFolders?[chatID]
    }

    mutating func assign(_ folder: ProjectFolder?, toChat chatID: String) {
        if let project = project(for: chatID) {
            assign(folder, to: project.id)
        } else {
            if chatFolders == nil, folder != nil { chatFolders = [:] }
            chatFolders?[chatID] = folder
        }
    }

    func canName(_ name: String, excluding id: UUID? = nil) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !folders.contains {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    @discardableResult
    mutating func create(_ name: String, folder: ProjectFolder? = nil) -> UUID? {
        guard canName(name) else { return nil }
        let id = UUID()
        folders.append(Project(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), folder: folder))
        return id
    }

    mutating func rename(_ id: UUID, to name: String) {
        guard canName(name, excluding: id),
              let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func setTint(_ tint: Tint, for id: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].tint = tint == .theme ? nil : tint
    }

    mutating func toggleLocalOnly(_ id: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].localOnly = folders[index].localOnly == true ? nil : true
    }

    /// The editor may only replace the exact revision it opened. Empty text
    /// explicitly removes the brief; subsequent replacement has a new revision.
    @discardableResult
    mutating func setInstructionBrief(_ text: String, for id: UUID, expectedRevision: UUID?) -> Bool {
        guard valid, text.utf8.count <= ProjectInstructionBrief.maximumBytes,
              let index = folders.firstIndex(where: { $0.id == id }),
              folders[index].instructionBrief?.revision == expectedRevision else { return false }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            folders[index].instructionBrief = nil
        } else if folders[index].instructionBrief?.text.utf8.elementsEqual(text.utf8) != true {
            folders[index].instructionBrief = ProjectInstructionBrief(text: text)
        }
        return true
    }

    mutating func assign(_ folder: ProjectFolder?, to projectID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == projectID }) else { return }
        folders[index].folder = folder
    }

    mutating func move(_ chatID: String, to id: UUID?) {
        if let id, !folders.contains(where: { $0.id == id }) { return }
        chatFolders?[chatID] = nil
        membership[chatID] = id
    }

    mutating func remove(_ id: UUID) {
        folders.removeAll { $0.id == id }
        membership = membership.filter { $0.value != id }
    }

    /// Preserve the store's recency order within each section. A missing
    /// project must never make a chat disappear from the sidebar.
    func sections(_ chats: [SessionSummary], matching query: String) -> [UUID?: [SessionSummary]] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let projects = Set(folders.map(\.id))
        let matches = Set(folders.filter { $0.name.localizedStandardContains(term) }.map(\.id))
        var sections: [UUID?: [SessionSummary]] = [:]
        for chat in chats {
            let id = membership[chat.id].flatMap { projects.contains($0) ? $0 : nil }
            if term.isEmpty || chat.displayTitle.localizedStandardContains(term)
                || id.map(matches.contains) == true {
                sections[id, default: []].append(chat)
            }
        }
        return sections
    }
}

extension SessionSummary {
    var displayTitle: String {
        guard title == "New session" || title.isEmpty else { return title }
        return firstPromptPreview.flatMap { $0.isEmpty ? nil : $0 } ?? "New chat"
    }
}
