import AppKit
import ChipmunkCore
import Foundation

/// A personal sidebar grouping has no folder, model, permission or policy.
struct ChatSection: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var collapsed = false
}

/// Index only local UI choices. SessionStore owns all sent messages.
struct ChatIndex: Codable, Equatable {
    var version = 1
    var pins = Set<String>()
    var archived = Set<String>()
    var drafts: [String: String] = [:]
    var recent: String?
    var scratch = ""
    private(set) var templates: [PromptTemplate] = []
    private var messageBookmarks: [String: [ChatBookmark]] = [:]
    private var localContextDigests: [String: LocalContextDigest] = [:]
    private(set) var sections: [ChatSection] = []
    private var sectionMembership: [String: UUID] = [:]
    private var projectSectionMembership: [String: UUID] = [:]
    private(set) var projectSectionsMigrated = true

    private enum CodingKeys: String, CodingKey {
        case version, pins, archived, drafts, recent, scratch, templates, sections, sectionMembership
        case projectSectionMembership, projectSectionsMigrated
        case messageBookmarks, localContextDigests
    }

    init() {}

    /// Version-1 libraries predate user sections. Missing keys are legacy;
    /// malformed present keys are refused instead of overwriting the index.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        pins = try values.decode(Set<String>.self, forKey: .pins)
        archived = try values.decode(Set<String>.self, forKey: .archived)
        drafts = try values.decode([String: String].self, forKey: .drafts)
        recent = try values.decodeIfPresent(String.self, forKey: .recent)
        scratch = try values.decode(String.self, forKey: .scratch)
        if values.contains(.templates) { templates = try values.decode([PromptTemplate].self, forKey: .templates) }
        if values.contains(.messageBookmarks) { messageBookmarks = try values.decode([String: [ChatBookmark]].self, forKey: .messageBookmarks) }
        if values.contains(.localContextDigests) { localContextDigests = try values.decode([String: LocalContextDigest].self, forKey: .localContextDigests) }
        if values.contains(.sections) { sections = try values.decode([ChatSection].self, forKey: .sections) }
        if values.contains(.sectionMembership) {
            sectionMembership = try values.decode([String: UUID].self, forKey: .sectionMembership)
        }
        if values.contains(.projectSectionMembership) {
            projectSectionMembership = try values.decode([String: UUID].self, forKey: .projectSectionMembership)
            projectSectionsMigrated = try values.decodeIfPresent(Bool.self, forKey: .projectSectionsMigrated) ?? true
        } else {
            // Earlier builds grouped individual chats even within projects.
            // Reconcile after the real project/session index has loaded.
            projectSectionsMigrated = false
        }
        guard valid else { throw CocoaError(.fileReadCorruptFile) }
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func validName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 80 && trimmed.utf8.count <= 256 &&
            trimmed.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    private static func validChatID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 512 &&
            id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    var valid: Bool {
        let sectionIDs = Set(sections.map(\.id))
        return version == 1 && templates.count <= PromptTemplate.maxCount && templates.allSatisfy(\.valid)
            && Set(templates.map(\.id)).count == templates.count && Set(templates.map(\.key)).count == templates.count
            && localContextDigests.count <= LocalContextDigest.maxCount
            && Set(localContextDigests.values.map(\.id)).count == localContextDigests.count
            && localContextDigests.allSatisfy { Self.validChatID($0.key) && $0.value.valid }
            && messageBookmarks.values.reduce(0, { $0 + $1.count }) <= ChatBookmark.maxTotal
            && messageBookmarks.allSatisfy { chatID, bookmarks in
                Self.validChatID(chatID) && !bookmarks.isEmpty && bookmarks.count <= ChatBookmark.maxPerChat
                    && Set(bookmarks.map(\.messageID)).count == bookmarks.count && bookmarks.allSatisfy(\.valid)
            }
            && sections.count <= 128 && sectionMembership.count <= 50_000 &&
            projectSectionMembership.count <= 10_000 &&
            sectionIDs.count == sections.count &&
            Set(sections.map { Self.normalizedName($0.name) }).count == sections.count &&
            sections.allSatisfy { Self.validName($0.name) && $0.name == $0.name.trimmingCharacters(in: .whitespacesAndNewlines) } &&
            sectionMembership.allSatisfy { Self.validChatID($0.key) && sectionIDs.contains($0.value) } &&
            projectSectionMembership.allSatisfy { UUID(uuidString: $0.key)?.uuidString == $0.key && sectionIDs.contains($0.value) }
    }

    func localContextDigest(for chatID: String) -> LocalContextDigest? { localContextDigests[chatID] }

    mutating func saveLocalContextDigest(_ digest: LocalContextDigest, chatID: String, expected: LocalContextDigest?) -> Bool {
        guard Self.validChatID(chatID), digest.valid,
              LocalContextDigest.exact(localContextDigests[chatID], expected),
              localContextDigests[chatID] != nil || localContextDigests.count < LocalContextDigest.maxCount,
              !localContextDigests.contains(where: { $0.key != chatID && $0.value.id == digest.id }) else { return false }
        localContextDigests[chatID] = digest
        return true
    }
    mutating func removeLocalContextDigest(chatID: String, expected: LocalContextDigest) -> Bool {
        guard LocalContextDigest.exact(localContextDigests[chatID], expected) else { return false }
        localContextDigests[chatID] = nil; return true
    }

    func bookmarks(in chatID: String) -> [ChatBookmark] { messageBookmarks[chatID] ?? [] }

    func bookmark(chatID: String, messageID: UUID) -> ChatBookmark? {
        bookmarks(in: chatID).first { $0.messageID == messageID }
    }

    @discardableResult mutating func setBookmark(chatID: String, messageID: UUID, label: String?,
                                                  replacing original: ChatBookmark?) -> Bool {
        guard Self.validChatID(chatID), ChatBookmark.validLabel(label),
              bookmark(chatID: chatID, messageID: messageID) == original
        else { return false }
        var entries = bookmarks(in: chatID)
        if let original, let offset = entries.firstIndex(of: original) {
            entries[offset].label = ChatBookmark.normalized(label)
        } else {
            guard entries.count < ChatBookmark.maxPerChat,
                  messageBookmarks.values.reduce(0, { $0 + $1.count }) < ChatBookmark.maxTotal else { return false }
            entries.append(ChatBookmark(messageID: messageID, label: label))
        }
        messageBookmarks[chatID] = entries
        return true
    }

    @discardableResult mutating func removeBookmark(chatID: String, messageID: UUID) -> Bool {
        var entries = bookmarks(in: chatID)
        guard let offset = entries.firstIndex(where: { $0.messageID == messageID }) else { return false }
        entries.remove(at: offset)
        messageBookmarks[chatID] = entries.isEmpty ? nil : entries
        return true
    }

    mutating func saveTemplate(_ template: PromptTemplate, replacing original: PromptTemplate?) -> Bool {
        guard template.valid, !templates.contains(where: { $0.id != template.id && $0.key == template.key }) else { return false }
        if let original {
            guard original.id == template.id,
                  let offset = templates.firstIndex(of: original) else { return false }
            templates[offset] = template
        } else {
            guard templates.count < PromptTemplate.maxCount,
                  !templates.contains(where: { $0.id == template.id }) else { return false }
            templates.append(template)
        }
        return true
    }

    mutating func removeTemplate(_ original: PromptTemplate) -> Bool {
        guard let index = templates.firstIndex(of: original) else { return false }
        templates.remove(at: index)
        return true
    }

    func canNameSection(_ name: String, excluding id: UUID? = nil) -> Bool {
        guard Self.validName(name), id != nil || sections.count < 128 else { return false }
        return !sections.contains { $0.id != id && Self.normalizedName($0.name) == Self.normalizedName(name) }
    }

    func section(for chatID: String?) -> ChatSection? {
        guard let chatID, let id = sectionMembership[chatID] else { return nil }
        return sections.first { $0.id == id }
    }

    /// A project has one sidebar parent, separate from its folder and scope.
    func section(forProject projectID: UUID?) -> ChatSection? {
        guard let projectID, let id = projectSectionMembership[projectID.uuidString] else { return nil }
        return sections.first { $0.id == id }
    }

    func effectiveSection(for chatID: String, project: UUID?) -> ChatSection? {
        if let project { return section(forProject: project) }
        return section(for: chatID)
    }

    @discardableResult mutating func moveProjectToSection(_ projectID: UUID, sectionID: UUID?) -> Bool {
        guard sectionID == nil || sections.contains(where: { $0.id == sectionID }),
              sectionID == nil || projectSectionMembership[projectID.uuidString] != nil || projectSectionMembership.count < 10_000
        else { return false }
        projectSectionMembership[projectID.uuidString] = sectionID
        return true
    }

    /// Migrate only unambiguous old chat groupings. A project with chats
    /// grouped into multiple sections or not grouped stays ungrouped rather than choosing
    /// a parent arbitrarily. The old assignments remain available if those
    /// chats are later removed from their project.
    mutating func migrateProjectSections(projects: ChatProjects) {
        guard !projectSectionsMigrated, projects.valid else { return }
        // Old explicit sidebar assignments and the persisted project map
        // are authoritative. A listing can fail or omit damaged files.
        // Include every persisted member, including those with no section:
        // only a project wholly inside one old section is safe to infer.
        for project in projects.folders where section(forProject: project.id) == nil {
            let chatIDs = projects.chatIDs(in: project.id)
            guard let first = chatIDs.first, let sectionID = section(for: first)?.id,
                  chatIDs.allSatisfy({ section(for: $0)?.id == sectionID }) else { continue }
            _ = moveProjectToSection(project.id, sectionID: sectionID)
        }
        projectSectionsMigrated = true
    }

    mutating func createSection(_ name: String) -> UUID? {
        guard canNameSection(name) else { return nil }
        let id = UUID()
        sections.append(.init(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines)))
        return id
    }

    @discardableResult mutating func renameSection(_ id: UUID, to name: String) -> Bool {
        guard canNameSection(name, excluding: id), let index = sections.firstIndex(where: { $0.id == id })
        else { return false }
        sections[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return true
    }

    @discardableResult mutating func setSectionCollapsed(_ id: UUID, collapsed: Bool) -> Bool {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return false }
        sections[index].collapsed = collapsed
        return true
    }

    @discardableResult mutating func moveToSection(_ chatID: String, sectionID: UUID?) -> Bool {
        guard Self.validChatID(chatID),
              sectionID == nil || sections.contains(where: { $0.id == sectionID }),
              sectionID == nil || sectionMembership[chatID] != nil || sectionMembership.count < 50_000
        else { return false }
        sectionMembership[chatID] = sectionID
        return true
    }

    @discardableResult mutating func removeSection(_ id: UUID) -> Bool {
        guard sections.contains(where: { $0.id == id }) else { return false }
        sections.removeAll { $0.id == id }
        sectionMembership = sectionMembership.filter { $0.value != id }
        projectSectionMembership = projectSectionMembership.filter { $0.value != id }
        return true
    }

    /// Sidebar priority keeps one row for every chat without changing its
    /// project membership or discarding the section when pinned or archived.
    enum SidebarLocation: Equatable {
        case pinned, archived, section(UUID), project(UUID), recent
    }

    func sidebarLocation(_ chatID: String, project: UUID?) -> SidebarLocation {
        if archived.contains(chatID) { return .archived }
        if pins.contains(chatID) { return .pinned }
        if let project { return .project(project) }
        if let section = section(for: chatID) { return .section(section.id) }
        return .recent
    }

    mutating func archive(_ id: String) {
        if archived.remove(id) == nil {
            pins.remove(id)
            archived.insert(id)
        }
    }

    mutating func pin(_ id: String) {
        guard pins.remove(id) == nil else { return }
        archived.remove(id)
        pins.insert(id)
    }

    mutating func remove(_ id: String) {
        archived.remove(id)
        pins.remove(id)
        drafts[id] = nil
        messageBookmarks[id] = nil
        localContextDigests[id] = nil
        sectionMembership[id] = nil
        if recent == id { recent = nil }
    }
}

@MainActor
final class ChatHistory: ObservableObject {
    @Published private(set) var index = ChatIndex()
    @Published private(set) var issue: String?
    @Published var target: UUID?
    private let disk: WorkspaceArchive
    private var debounce: Task<Void, Never>?
    private(set) var loadFailed = false
    private var dirty = false
    private(set) var anchors: [String: UUID] = [:]

    init(directory: URL?) {
        disk = WorkspaceArchive(directory: directory, filename: "chats.json")
        reload()
    }

    func reload() {
        do {
            let record = try disk.load(ChatIndex.self) ?? ChatIndex()
            guard record.valid else { throw CocoaError(.fileReadCorruptFile) }
            index = record
            loadFailed = false
            issue = nil
        } catch {
            loadFailed = true
            issue = "Saved drafts, pins, sections, bookmarks and prompts couldn’t be loaded. The original file is unchanged."
        }
    }

    func setAnchor(_ id: UUID?, for session: String) { anchors[session] = id }

    func setDraft(_ text: String, for id: String?) {
        if let id {
            guard text != (index.drafts[id] ?? "") else { return }
            index.drafts[id] = text.isEmpty ? nil : text
        } else {
            guard text != index.scratch else { return }
            index.scratch = text
        }
        dirty = true
        debounce?.cancel()
        if text.isEmpty { flush(); return }
        debounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { self?.flush() }
        }
    }

    func select(_ id: String?, moveScratch: Bool = false) -> String {
        if moveScratch, let id, !index.scratch.isEmpty, index.drafts[id] == nil {
            index.drafts[id] = index.scratch
            index.scratch = ""
        }
        target = nil
        if id != index.recent { index.recent = id; dirty = true }
        flush()
        return id.map { index.drafts[$0] ?? "" } ?? index.scratch
    }

    func pin(_ id: String) { index.pin(id); dirty = true; flush() }
    func archive(_ id: String) { index.archive(id); dirty = true; flush() }
    func remove(_ id: String) {
        index.remove(id)
        anchors[id] = nil
        dirty = true
        flush()
    }

    /// Metadata changes are one atomic save of the current in-memory index,
    /// including any debounced prompt draft. Do not publish a successful
    /// organization change if disk storage fails or the existing file is bad.
    private func saveSectionChange(_ next: ChatIndex) -> Bool {
        guard !loadFailed, next.valid else { return false }
        if next == index { return true }
        do {
            try disk.save(next)
            debounce?.cancel()
            debounce = nil
            index = next
            dirty = false
            issue = nil
            return true
        } catch {
            issue = "Changes couldn’t be saved. Your chats and drafts remain unchanged; try again."
            return false
        }
    }

    @discardableResult func toggleBookmark(chatID: String, messageID: UUID) -> Bool {
        var next = index
        let changed = next.bookmark(chatID: chatID, messageID: messageID) == nil
            ? next.setBookmark(chatID: chatID, messageID: messageID, label: nil, replacing: nil)
            : next.removeBookmark(chatID: chatID, messageID: messageID)
        return changed && saveSectionChange(next)
    }

    @discardableResult func saveBookmark(chatID: String, messageID: UUID, label: String?,
                                        replacing original: ChatBookmark?) -> Bool {
        var next = index
        return next.setBookmark(chatID: chatID, messageID: messageID, label: label, replacing: original)
            && saveSectionChange(next)
    }

    @discardableResult func saveLocalContextDigest(_ digest: LocalContextDigest, chatID: String, expected: LocalContextDigest?) -> Bool {
        var next = index
        return next.saveLocalContextDigest(digest, chatID: chatID, expected: expected) && saveSectionChange(next)
    }
    @discardableResult func removeLocalContextDigest(chatID: String, expected: LocalContextDigest) -> Bool {
        var next = index
        return next.removeLocalContextDigest(chatID: chatID, expected: expected) && saveSectionChange(next)
    }

    @discardableResult func saveTemplate(_ item: PromptTemplate, replacing original: PromptTemplate? = nil) -> Bool {
        var next = index
        return next.saveTemplate(item, replacing: original) && saveSectionChange(next)
    }

    /// Transactional import of explicitly reviewed data-only prompt text.
    @discardableResult func importPromptRecipes(_ plan: PromptRecipeImportPlan) throws -> [PromptTemplate] {
        guard !loadFailed else { throw PromptRecipePack.Issue.changed }
        let additions = try plan.additions(current: index.templates)
        var next = index
        for template in additions {
            guard next.saveTemplate(template, replacing: nil) else { throw PromptRecipePack.Issue.duplicate }
        }
        guard saveSectionChange(next) else { throw PromptRecipePack.Issue.changed }
        return additions
    }

    @discardableResult func removeTemplate(_ original: PromptTemplate) -> Bool {
        var next = index
        return next.removeTemplate(original) && saveSectionChange(next)
    }

    func createSection(_ name: String, movingChat: String? = nil, movingProject: UUID? = nil) -> UUID? {
        var next = index
        guard let id = next.createSection(name) else { return nil }
        if let movingChat, !next.moveToSection(movingChat, sectionID: id) { return nil }
        if let movingProject, !next.moveProjectToSection(movingProject, sectionID: id) { return nil }
        return saveSectionChange(next) ? id : nil
    }

    @discardableResult func moveProjectToSection(_ projectID: UUID, sectionID: UUID?) -> Bool {
        var next = index
        return next.moveProjectToSection(projectID, sectionID: sectionID) && saveSectionChange(next)
    }

    @discardableResult func migrateProjectSections(projects: ChatProjects) -> Bool {
        guard !index.projectSectionsMigrated else { return true }
        guard projects.valid else { return false }
        var next = index
        next.migrateProjectSections(projects: projects)
        return saveSectionChange(next)
    }

    @discardableResult func renameSection(_ id: UUID, to name: String) -> Bool {
        var next = index
        return next.renameSection(id, to: name) && saveSectionChange(next)
    }

    @discardableResult func moveToSection(_ chatID: String, sectionID: UUID?) -> Bool {
        var next = index
        return next.moveToSection(chatID, sectionID: sectionID) && saveSectionChange(next)
    }

    @discardableResult func setSectionCollapsed(_ id: UUID, collapsed: Bool) -> Bool {
        var next = index
        return next.setSectionCollapsed(id, collapsed: collapsed) && saveSectionChange(next)
    }

    @discardableResult func removeSection(_ id: UUID) -> Bool {
        var next = index
        return next.removeSection(id) && saveSectionChange(next)
    }

    func flush() {
        debounce?.cancel()
        debounce = nil
        guard !loadFailed, dirty else { return }
        do {
            try disk.save(index)
            dirty = false
            issue = nil
        } catch {
            issue = "Drafts, pins, sections, bookmarks and prompts couldn’t be saved. Keep this window open and try again."
        }
    }

    func reset() throws {
        try disk.remove()
        debounce?.cancel()
        loadFailed = false
        dirty = false
        index = ChatIndex()
        anchors = [:]
        target = nil
        issue = nil
    }
}

struct ConversationMatch: Identifiable, Sendable {
    let session: SessionSummary
    var messageID: UUID?
    var excerpt: String?
    var id: String { session.id }

    static func match(in messages: [ChatMessage], summary: SessionSummary, term: String) -> Self? {
        for message in messages.reversed() {
            let text = message.content
            guard let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            let start = text.index(range.lowerBound, offsetBy: -26, limitedBy: text.startIndex) ?? text.startIndex
            let snippet = text[start...].prefix(100).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Self(session: summary, messageID: message.id, excerpt: (start == text.startIndex ? "" : "…") + snippet)
        }
        return nil
    }
}

extension ChatViewModel {
    func searchConversations(_ query: String, limit: Int) async -> [ConversationMatch] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, limit > 0 else { return [] }
        let candidates = sessions
        var matches = [ConversationMatch]()
        for summary in candidates {
            guard !Task.isCancelled, !resetting else { return [] }
            let titleMatches = summary.displayTitle.localizedStandardContains(term)
                || projects.project(for: summary.id)?.name.localizedStandardContains(term) == true
                || history.index.effectiveSection(for: summary.id, project: projects.project(for: summary.id)?.id)?.name.localizedStandardContains(term) == true
            if let loaded = try? await conversation(id: summary.id),
               let match = ConversationMatch.match(in: loaded.messages, summary: summary, term: term) {
                matches.append(match)
            } else if titleMatches {
                matches.append(ConversationMatch(session: summary))
            }
            if matches.count == limit { break }
        }
        return matches
    }

    func exportConversation(_ session: Session) throws {
        let save = NSSavePanel()
        save.nameFieldStringValue = "Conversation.md"
        save.title = "Export conversation"
        guard save.runModal() == .OK, let url = save.url else { return }
        let text = Self.chatMarkdown(session)
        try PrivateFile.write(Data(text.utf8), to: url)
    }

    static func chatMarkdown(_ session: Session) -> String {
        let turns = session.messages.map {
            let label = $0.role == .user ? "You" : "Assistant"
            let state = $0.state == .complete ? "" : " (\($0.state.rawValue))"
            return "## \(label)\(state)\n\n\($0.content)"
        }
        return (["# \(session.title)"] + turns).joined(separator: "\n\n") + "\n"
    }
}

enum PrivateFile {
    /// Publish complete bytes without following an alias or opening an existing
    /// destination for writing. The save panel owns overwrite confirmation.
    static func write(_ data: Data, to url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileWriteInvalidFileName) }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = Darwin.open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard rename(tmp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
