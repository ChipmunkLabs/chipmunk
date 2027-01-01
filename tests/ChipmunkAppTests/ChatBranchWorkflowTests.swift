import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private actor BranchFailStore: SessionStoring {
    let backing: SessionStore
    private(set) var attemptedID: String?

    init(directory: URL) { backing = SessionStore(directory: directory) }
    func listSessions() async throws -> [SessionSummary] { try await backing.listSessions() }
    func load(id: String) async throws -> Session { try await backing.load(id: id) }
    func create(title: String, model: String?) async throws -> Session { try await backing.create(title: title, model: model) }
    func save(_ session: Session) async throws { try await backing.save(session) }
    func delete(id: String) async throws { try await backing.delete(id: id) }
    func appendMessage(_ message: ChatMessage, to session: Session) async throws -> Session {
        try await backing.appendMessage(message, to: session)
    }
    func appendUserMessage(to session: Session, content: String) async throws -> Session {
        try await backing.appendUserMessage(to: session, content: content)
    }
    func appendAssistantMessage(to session: Session, content: String, state: MessageState) async throws -> Session {
        try await backing.appendAssistantMessage(to: session, content: content, state: state)
    }
    func rename(_ session: Session, title: String) async throws -> Session { try await backing.rename(session, title: title) }
    func createBranch(id: String, source: Session, through messageID: UUID,
                      mode: ChatBranchMode, title: String) async throws -> Session {
        attemptedID = id
        throw CocoaError(.fileWriteNoPermission)
    }
}

@MainActor
struct ChatBranchWorkflowTests {
    @Test func scopedBranchAndEditPreserveOriginalDraftAndPolicyAfterReload() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "BranchWorkflowTests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let workspace = dir.appendingPathComponent("workspace")
        let store = SessionStore(directory: dir.appendingPathComponent("sessions"))
        var original = try await store.create(title: "Project conversation", model: "offline")
        original = try await store.appendUserMessage(to: original, content: "original prompt")
        original = try await store.appendAssistantMessage(to: original, content: "first answer", state: .complete)
        original = try await store.appendUserMessage(to: original, content: "later prompt")
        let firstID = try #require(original.messages.first?.id)
        let replyID = original.messages[1].id
        let model = ChatViewModel(store: store, preferences: prefs, workspaceDirectory: workspace, autoLoad: false)
        let createdProject = model.projects.create("Private project")
        let project = try #require(createdProject)
        model.projects.toggleLocalOnly(project)
        model.projects.move(original.id, to: project)
        let section = try #require(model.history.createSection("Projects", movingProject: project))
        await model.openSession(id: original.id)
        model.draftPrompt = "unfinished original draft"

        let review = try #require(model.branchReview(messageID: replyID, mode: .throughMessage))
        #expect(review.project?.localOnly == true && review.sectionID == section)
        let branchID = try await model.branchChat(review, title: "Alternate")
        #expect(model.current?.id == branchID && model.draftPrompt.isEmpty)
        #expect(model.current?.messages.map(\.content) == ["original prompt", "first answer"])
        #expect(model.projects.project(for: branchID)?.id == project)
        #expect(!model.cloudAllowed)
        #expect(model.history.index.drafts[original.id] == "unfinished original draft")
        #expect(try await store.load(id: original.id).messages.count == 3)
        #expect(try await store.load(id: branchID).branchOrigin?.sourceMessageID == replyID)

        await model.openSession(id: original.id)
        #expect(model.draftPrompt == "unfinished original draft")
        let edit = try #require(model.branchReview(messageID: firstID, mode: .editPrompt))
        let editID = try await model.branchChat(edit, title: "Revised prompt")
        #expect(model.current?.messages.isEmpty == true && model.draftPrompt == "original prompt")
        #expect(model.projects.project(for: editID)?.id == project)
        #expect(!model.isGenerating)
        #expect(try await store.listSessions().count == 3)

        let reopened = ChatViewModel(store: store, preferences: prefs, workspaceDirectory: workspace, autoLoad: false)
        await reopened.openSession(id: editID)
        #expect(reopened.draftPrompt == "original prompt")
        #expect(reopened.current?.branchOrigin?.mode == .editPrompt)
        #expect(reopened.projects.project(for: editID)?.localOnly == true && !reopened.cloudAllowed)
        await reopened.openSession(id: original.id)
        #expect(reopened.draftPrompt == "unfinished original draft")
    }

    @Test func branchRespectsStandaloneFolderAndUserSectionAndRejectsChangedScope() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "BranchScopeTests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = SessionStore(directory: dir.appendingPathComponent("sessions"))
        var original = try await store.create(title: "Folder chat")
        original = try await store.appendUserMessage(to: original, content: "prompt")
        let messageID = try #require(original.messages.first?.id)
        let model = ChatViewModel(store: store, preferences: prefs,
                                  workspaceDirectory: dir.appendingPathComponent("workspace"), autoLoad: false)
        let folder = ProjectFolder.local(path: "/synthetic/project")
        model.projects.assign(folder, toChat: original.id)
        let section = try #require(model.history.createSection("Research", movingChat: original.id))
        await model.openSession(id: original.id)
        let review = try #require(model.branchReview(messageID: messageID, mode: .throughMessage))
        model.projects.assign(.local(path: "/synthetic/changed"), toChat: original.id)
        await #expect(throws: ChatBranchIssue.changed) { try await model.branchChat(review, title: "Stale scope") }
        #expect(try await store.listSessions().count == 1)
        model.projects.assign(folder, toChat: original.id)
        let updated = try #require(model.branchReview(messageID: messageID, mode: .throughMessage))
        let id = try await model.branchChat(updated, title: "Folder branch")
        #expect(model.projects.folder(for: id) == folder && model.projects.project(for: id) == nil)
        #expect(model.history.index.section(for: id)?.id == section)
    }

    @Test func branchWriteFailureRollsBackOnlyGeneratedMetadataAndKeepsOriginal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "BranchFailureTests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = BranchFailStore(directory: dir.appendingPathComponent("sessions"))
        var original = try await store.create(title: "Existing", model: nil)
        original = try await store.appendUserMessage(to: original, content: "original")
        let model = ChatViewModel(store: store, preferences: prefs,
                                  workspaceDirectory: dir.appendingPathComponent("workspace"), autoLoad: false)
        let createdProject = model.projects.create("Private")
        let project = try #require(createdProject)
        model.projects.toggleLocalOnly(project)
        model.projects.move(original.id, to: project)
        await model.openSession(id: original.id)
        model.draftPrompt = "do not change this"
        let point = try #require(original.messages.first?.id)
        let review = try #require(model.branchReview(messageID: point, mode: .editPrompt))
        await #expect(throws: ChatBranchIssue.write) { try await model.branchChat(review, title: "Fail") }
        let attempted = try #require(await store.attemptedID)
        #expect(model.current?.id == original.id && model.draftPrompt == "do not change this")
        #expect(model.history.index.drafts[attempted] == nil)
        #expect(model.projects.project(for: attempted) == nil)
        #expect(model.projects.project(for: original.id)?.id == project)
        #expect(try await store.listSessions().count == 1)
        #expect(!model.branchingChat)
    }
}
