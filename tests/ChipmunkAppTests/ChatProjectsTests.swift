import Foundation
import Testing
@testable import ChipmunkApp
@testable import ChipmunkCore

/// Mirrors only the existing persisted keys in order to exercise invalid
/// metadata without adding a mutating production escape hatch.
enum ProjectMembershipFixture {
    private struct Archive: Encodable {
        var folders: [ChatProjects.Project]
        var membership: [String: UUID]
    }

    static func orphaned(_ chatID: String, retaining projects: ChatProjects = ChatProjects()) throws -> Data {
        try PropertyListEncoder().encode(Archive(folders: projects.folders, membership: [chatID: UUID()]))
    }
}

struct ChatProjectsTests {
    private func chat(_ id: String, title: String = "New session") -> SessionSummary {
        SessionSummary(id: id, title: title, model: nil, messageCount: 0, updatedAt: Date())
    }

    @Test func folderAssignmentsAreOptionalAndSurviveRelaunch() throws {
        let name = "ProjectsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var projects = ChatProjects()
        let local = ProjectFolder.local(path: "/Users/example/Local")
        let created = projects.create("Notes", folder: local)
        let id = try #require(created)
        projects.move("chat", to: id)
        projects.save(to: defaults)
        #expect(ChatProjects.load(from: defaults).project(for: "chat")?.folder == local)
        #expect(ProjectFolder.remoteLocation(host: "user:secret@studio", path: "/work") == nil)
        #expect(ProjectFolder.remoteLocation(host: "studio", path: "relative") == nil)
        #expect(ProjectFolder.remoteLocation(host: "", path: "/work") == nil)
        let remote = try #require(ProjectFolder.remoteLocation(host: "studio.local", path: "/work"))
        projects.assign(remote, to: id)
        projects.rename(id, to: "Remote")
        projects.save(to: defaults)
        #expect(ChatProjects.load(from: defaults).project(for: "chat")?.folder?.label == "studio.local:/work")
        projects.assign(nil, to: id)
        projects.save(to: defaults)
        let reopened = ChatProjects.load(from: defaults)
        #expect(reopened.project(for: "chat")?.id == id)
        #expect(reopened.project(for: "chat")?.folder == nil)
    }

    @Test func projectPolicyValidationRejectsDanglingAssignmentsWithoutRepair() throws {
        var projects = ChatProjects()
        let created = projects.create("Private")
        let id = try #require(created)
        projects.toggleLocalOnly(id)
        projects.move("existing-chat", to: id)
        projects.move("session-not-currently-indexed", to: id)
        #expect(projects.valid)
        #expect(projects.unlinked().valid)
        let corrupt = try PropertyListDecoder().decode(ChatProjects.self,
            from: ProjectMembershipFixture.orphaned("existing-chat", retaining: projects))
        #expect(corrupt.project(for: "existing-chat") == nil)
        #expect(!corrupt.valid)
        #expect(!corrupt.unlinked().valid)
        #expect(corrupt.folders == projects.folders)
    }

    @Test func namesAreTrimmedAndUnique() throws {
        var projects = ChatProjects()
        let firstID = projects.create("  Notes  ")
        let first = try #require(firstID)
        #expect(projects.create("  ") == nil)
        #expect(projects.create("notes") == nil)
        let nextID = projects.create("Drafts")
        let next = try #require(nextID)
        projects.rename(next, to: " NOTES ")
        projects.rename(first, to: "  NOTES\n")
        #expect(projects.folders.map(\.name) == ["NOTES", "Drafts"])
    }

    @Test func movingAndRemovingNeverDropsAChat() throws {
        var projects = ChatProjects()
        let aID = projects.create("Library")
        let a = try #require(aID)
        let bID = projects.create("Workshop")
        let b = try #require(bID)
        let chats = [chat("3"), chat("2", title: "Plan a trip"), chat("1")]
        projects.move("3", to: a)
        projects.move("1", to: b)
        projects.move("3", to: b)
        #expect(projects.sections(chats, matching: "")[b]?.map(\.id) == ["3", "1"])
        #expect(projects.sections(chats, matching: " shop ")[b]?.map(\.id) == ["3", "1"])
        #expect(projects.sections(chats, matching: "TRIP")[nil]?.map(\.id) == ["2"])
        #expect(projects.sections(chats, matching: "nonsense").isEmpty)
        projects.move("1", to: nil)
        projects.move("3", to: UUID())
        #expect(projects.project(for: "3")?.id == b)
        projects.remove(b)
        #expect(projects.project(for: "3") == nil)
        #expect(projects.sections(chats, matching: "")[nil]?.map(\.id) == ["3", "2", "1"])
    }

    @MainActor
    @Test func groupingSurvivesRelaunchWithoutChangingSessionFiles() async throws {
        let name = "ChipmunkTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = SessionStore(directory: directory)
        let model = ChatViewModel(store: store, preferences: defaults, autoLoad: false)
        let folderID = model.projects.create("Design")
        let folder = try #require(folderID)
        await model.newSession(in: folder)
        let session = try #require(model.current)
        let url = directory.appendingPathComponent("\(session.id).json")
        let original = try Data(contentsOf: url)
        model.projects.rename(folder, to: "Product")
        let reopened = ChatViewModel(store: store, preferences: defaults, autoLoad: false)
        await reopened.openSession(id: session.id)
        #expect(reopened.projects.project(for: session.id)?.name == "Product")
        reopened.projects.remove(folder)
        #expect(ChatProjects.load(from: defaults).project(for: session.id) == nil)
        #expect(try Data(contentsOf: url) == original)
        #expect(reopened.current?.id == session.id)
    }

    @Test func untitledChatsUseAPreviewWithoutRenamingThem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory)
        let empty = try await store.create(title: "New session", model: nil)
        #expect(try await store.listSessions().first?.displayTitle == "New chat")
        let sent = try await store.appendUserMessage(to: empty, content: " Plan \n  a\tweekend ")
        #expect(try await store.listSessions().first?.displayTitle == "Plan a weekend")
        #expect(try await store.load(id: empty.id).title == "New session")
        _ = try await store.rename(sent, title: "Paris")
        #expect(try await store.listSessions().first?.displayTitle == "Paris")
    }

    @Test func connectionsRequireAnSMBDeviceAndNoCredentials() {
        #expect(ConnectedShare.connectionURL("studio.local/work")?.absoluteString == "smb://studio.local/work")
        #expect(ConnectedShare.connectionURL("smb://host/My Share")?.host == "host")
        for value in ["", "smb://", "smb://user:pass@host", "smb://host?pwd=x", "ftp://host", "file:///tmp", "smb://host/a/../b"] {
            #expect(ConnectedShare.connectionURL(value) == nil)
        }
    }

    @Test func remoteNeedsAConnectedShareAndAFolderOnThatShare() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let volume = root.appendingPathComponent("work")
        let other = root.appendingPathComponent("work-other")
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: volume, withIntermediateDirectories: true)
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        let link = volume.appendingPathComponent("escape")
        try manager.createSymbolicLink(at: link, withDestinationURL: other)
        let device = ConnectedShare(host: "studio.local", root: volume)
        #expect(!device.contains(link))
        #expect(!device.contains(other))
        #expect(!device.contains(volume.appendingPathComponent("../work-other")))
        var choice = FolderSelection()
        #expect(choice.valid)
        choice.remote = true
        #expect(!choice.valid)
        choice.refresh([device])
        choice.deviceID = device.id
        #expect(!choice.valid)
        choice.folder = .remote(host: "wrong.local", path: volume.path)
        #expect(!choice.valid)
        choice.folder = .remote(host: device.host, path: volume.path)
        #expect(choice.valid)
        choice.refresh([])
        #expect(!choice.valid)
        choice.refresh([device])
        #expect(choice.valid)
    }

    @MainActor
    @Test func standaloneFolderNeverCreatesAProjectOrMovesHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory)
        let model = ChatViewModel(store: store, autoLoad: false)
        let folder = ProjectFolder.local(path: "/example")
        await model.newSession(folder: folder)
        let id = try #require(model.current?.id)
        #expect(model.projects.folders.isEmpty)
        #expect(model.projects.folder(for: id) == folder)
        let project = model.projects.create("Work")
        model.projects.move(id, to: project)
        #expect(model.projects.folder(for: id) == nil)
        model.projects.assign(folder, toChat: id)
        #expect(model.projects.project(for: id)?.folder == folder)
        model.projects.move(id, to: nil)
        #expect(model.projects.folder(for: id) == nil)
        #expect(try await store.load(id: id).id == id)
    }
}
