import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@Suite @MainActor
struct ChatHistoryTests {
    @Test func draftsArePerChatAndSurviveRelaunch() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let model = f.model
        model.draftPrompt = "Unsent first prompt"
        await model.newSession()
        let first = try #require(model.current?.id)
        #expect(model.draftPrompt == "Unsent first prompt")
        await model.newSession()
        #expect(model.draftPrompt.isEmpty)
        let second = try #require(model.current?.id)
        model.draftPrompt = "Second only"
        model.history.pin(second)
        model.history.archive(second)
        #expect(!model.history.index.pins.contains(second))
        await model.openSession(id: first)
        #expect(model.draftPrompt == "Unsent first prompt")
        let next = ChatViewModel(store: SessionStore(directory: f.directory.appendingPathComponent("sessions")),
                                 workspaceDirectory: f.directory.appendingPathComponent("workspace"), autoLoad: false)
        await next.loadAll()
        #expect(next.current?.id == first)
        #expect(next.draftPrompt == "Unsent first prompt")
        await next.openSession(id: second)
        #expect(next.draftPrompt == "Second only")
        next.history.pin(second)
        #expect(next.history.index.archived.isEmpty)
    }

    @Test func searchIncludesMessagesAndDoesNotResendDrafts() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let model = f.model
        model.draftPrompt = "How does naïve matching work?"
        model.sendDraft()
        try await f.finish()
        let sent = try #require(model.current)
        let body = ChatViewModel.chatMarkdown(sent)
        #expect(body.contains("## You") && body.contains("## Assistant"))
        await model.newSession()
        model.draftPrompt = "unsent"
        let results = await model.searchConversations("NAIVE", limit: 1)
        #expect(results.count == 1)
        #expect(results.first?.messageID == sent.messages.first?.id)
        #expect(await model.searchConversations("unsent", limit: 10).isEmpty)
        await model.openSession(id: sent.id, messageID: results.first?.messageID)
        #expect(model.history.target == sent.messages.first?.id)
        #expect(model.draftPrompt.isEmpty)
        try await model.fullReset()
        #expect(model.history.index == ChatIndex())
        #expect(!FileManager.default.fileExists(atPath: f.directory.appendingPathComponent("workspace/chats.json").path))
    }

    @Test func preserveNewerIndexAndExportExactSnapshot() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let index = dir.appendingPathComponent("chats.json")
        var record = ChatIndex()
        record.version += 1
        let data = try JSONEncoder().encode(record)
        try data.write(to: index)
        let history = ChatHistory(directory: dir)
        #expect(history.loadFailed)
        history.pin("test")
        #expect(try Data(contentsOf: index) == data)
        let out = dir.appendingPathComponent("Export.md")
        try PrivateFile.write(Data("✓ 中文".utf8), to: out)
        #expect(try String(contentsOf: out, encoding: .utf8) == "✓ 中文")
        #expect(try FileManager.default.attributesOfItem(atPath: out.path)[.posixPermissions] as? Int == 0o600)
    }
}
