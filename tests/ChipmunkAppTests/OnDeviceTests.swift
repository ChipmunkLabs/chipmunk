import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor struct OnDeviceTests {
    @Test func onlyAnExplicitChoiceCanUseTheSystemModel() async throws {
        #expect(LocalAPIEndpoint(LocalAPIEndpoint.onDevice.url.absoluteString) == nil)
        #expect(LocalAPIEndpoint.stored(LocalAPIEndpoint.onDevice.url.absoluteString) == .onDevice)
        #expect(LocalAPIEndpoint.stored("chipmunk-local://arbitrary") == nil)
        let client = OMLXClient(endpoint: .onDevice)
        await #expect(throws: AppleOnDevice.Issue.wrongModel) {
            try await client.streamChat(model: "other", messages: [], onDelta: { _ in })
        }
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let previous = fixture.model.endpoint
        await fixture.model.applyEndpoint(.onDevice, apiKey: "not-a-key")
        #expect(fixture.model.endpoint == previous)
    }

    private actor FirstDelta {
        private(set) var uptime: TimeInterval?
        func mark() {
            if uptime == nil { uptime = ProcessInfo.processInfo.systemUptime }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_DEVICE_SMOKE"] == "1"))
    func exerciseRealOnDeviceModelWithDisposableData() async throws {
        try #require(AppleOnDevice.available)
        try await exercise(.onDevice, id: AppleOnDevice.modelID)
    }

    /// No provider discovery by default. Only the explicitly requested model
    /// on an IPv4 loopback server can be selected for this rehearsal.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_SERVER_SMOKE"] == "1"))
    func exerciseRealLocalServerWithDisposableData() async throws {
        let portText = ProcessInfo.processInfo.environment["CHIPMUNK_SERVER_PORT"] ?? ""
        let model = ProcessInfo.processInfo.environment["CHIPMUNK_SERVER_MODEL"] ?? ""
        let port = try #require(UInt16(portText))
        try #require(port > 0 && !model.isEmpty)
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:\(port)/v1"))
        try await exercise(endpoint, id: model, key: ProcessInfo.processInfo.environment["CHIPMUNK_SERVER_SMOKE_KEY"])
    }

    private func exercise(_ endpoint: LocalAPIEndpoint, id: String, key: String? = nil) async throws {
        let route = endpoint.isOnDevice ? "On-device" : "Local server"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let m = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("chats")),
                              miniChipsDirectory: directory.appendingPathComponent("team"),
                              workspaceDirectory: directory.appendingPathComponent("workspace"), autoLoad: false)
        await m.applyEndpoint(endpoint, apiKey: key)
        try #require(m.endpoint == endpoint && m.models.contains { $0.name == id })
        if endpoint.isOnDevice { try #require(m.selectedModel == id) }
        m.selectedModel = id
        m.chip.modelID = id
        let first = FirstDelta()
        let client = OMLXClient(endpoint: endpoint, apiKey: key)
        let request = ChatMessage(position: 1, role: .user, content: "List two colors.", state: .complete)
        let began = ProcessInfo.processInfo.systemUptime
        _ = try await client.streamChat(model: m.selectedModel, messages: [request]) { delta in
            if !delta.isEmpty { await first.mark() }
        }
        let measured = await first.uptime
        let seconds = try #require(measured) - began
        print("\(route) first nonempty text delta \(Int((seconds * 1000).rounded())) ms")
        func finish(_ label: String) async throws {
            for _ in 0..<3600 where m.isGenerating { try await Task.sleep(nanoseconds: 25_000_000) }
            try #require(!m.isGenerating)
            print("\(route) \(label) finished")
        }
        #expect(m.send("Name a fruit in one word."))
        try await finish("chat")
        #expect(m.current?.messages.last?.role == .assistant && m.current?.messages.last?.state == .complete)
        #expect(m.send("Give one color of that fruit. Answer with just the color."))
        try await finish("follow-up")
        #expect(m.current?.messages.count == 4 && m.current?.messages.last?.state == .complete)
        let sessionID = try #require(m.current?.id)
        let saved = try await SessionStore(directory: directory.appendingPathComponent("chats")).load(id: sessionID)
        #expect(saved.messages.count == 4)
        let receipt = try #require(saved.messages.last?.receipt)
        #expect(receipt.provider == (endpoint.isOnDevice ? "Apple on device" : "Local API"))
        #expect(receipt.model == id && !receipt.remote)
        #expect(saved.messages.filter { $0.role == .assistant }.allSatisfy { !$0.content.isEmpty })
        m.chip.draft = "Give a one-sentence hint for adding two fractions."
        m.sendToChip()
        try await finish("Chip")
        #expect(m.chip.messages.last?.state == .complete)
        #expect(m.chip.messages.last?.content.isEmpty == false)
        m.miniChips.draft = "@Scout @Sage Check 2 + 3 = 5. One sentence each."
        try m.miniChips.send(using: m)
        try await finish("MiniChips")
        let turns = try #require(m.miniChips.assignments.first?.turns)
        #expect(turns.count == 2 && turns.allSatisfy { $0.model == id && $0.state == .complete && !$0.text.isEmpty })
        m.codeReview.openLocal(try ReviewPatch.compare("let price = items.first", "let price = items[0]", name: "Shop.swift"), name: "Shop")
        m.codeReview.focus = "Check the empty list case. One sentence."
        m.codeReview.review(using: m)
        try await finish("review")
        #expect(!m.codeReview.feedback.isEmpty && m.codeReview.issue == nil && m.codeReview.reviewedBy == id)
        let task = m.schedule.draft(model: m, prompt: "Name a weekday in one word.", title: "Lesson")
        try #require(m.schedule.save(task))
        try #require(m.schedule.run(task.id, using: m))
        try await finish("manual scheduled task")
        #expect(m.schedule.runs.first?.state == .complete && m.schedule.runs.first?.modelID == id)
        let usage = m.usage.snapshot()
        #expect(usage.day.requests == 7 && usage.day.completed == 7)
        if endpoint.isOnDevice, #available(macOS 27.0, *) {
            #expect((usage.day.knownInputTokens ?? 0) > 0 && (usage.day.knownOutputTokens ?? 0) > 0)
            print("Apple-reported tokens: input \(usage.day.knownInputTokens ?? -1), output \(usage.day.knownOutputTokens ?? -1)")
        }
        #expect(m.sessions.count == 1 && m.current?.messages.count == 4)

        let noteURL = directory.appendingPathComponent("Plan.md")
        try "The demo takes place on Friday.".write(to: noteURL, atomically: true, encoding: .utf8)
        let notes = [MemoSource(title: "Day", text: try ComposerReference.read(noteURL)),
                     MemoSource(title: "Room", text: "The group reserved Room 8 for the demo.")]
        let memo = try await MemoSource.generate(brief: "When and where is the demo? Keep this to three sentences.",
                                                 sources: notes, client: client, model: id)
        try #require(!memo.isEmpty)
        let memoID = try #require(m.artifacts.create(title: "Demo", body: memo, sources: notes))
        let edited = memo + "\n\nConfirm attendance."
        m.artifacts.edit(memoID, body: edited)
        m.artifacts.checkpoint(memoID)
        m.draftPrompt = "Review before sending"
        let backup = try await m.librarySnapshot()
        let backupURL = directory.appendingPathComponent("Library.chipbackup")
        try await backup.write(to: backupURL)
        let restored = try await LibraryBackup.read(backupURL)
        let workspace = directory.appendingPathComponent("recovered")
        let profile = UUID()
        try await restored.install(in: workspace, id: profile)
        let library = workspace.appendingPathComponent(profile.uuidString)
        let reopened = ChatViewModel(store: SessionStore(directory: library.appendingPathComponent("sessions")),
                                     miniChipsDirectory: library.appendingPathComponent("MiniChips"),
                                     workspaceDirectory: library.appendingPathComponent("Workspace"), autoLoad: false)
        await reopened.loadAll()
        let copy = try #require(reopened.artifacts.selected ?? reopened.artifacts.items.first)
        #expect(copy.id == memoID && copy.body == edited && copy.sources == notes)
        #expect(copy.revisions.map(\.body) == [memo, edited])
        #expect(reopened.schedule.tasks.first?.paused == true && reopened.schedule.runs.first?.state == .complete)
        let resumed = try #require(reopened.current)
        #expect(resumed.id == sessionID && resumed.messages.map(\.id) == saved.messages.map(\.id))
        #expect(resumed.messages.map(\.content) == saved.messages.map(\.content))
        #expect(resumed.messages.map(\.receipt) == saved.messages.map(\.receipt))
        #expect(reopened.draftPrompt == "Review before sending" && reopened.chip.messages.isEmpty)
        #expect(reopened.miniChips.assignments.first?.turns.count == 2)
        #expect(reopened.endpoint == nil && !reopened.hasAPIKey && reopened.plugins.enabled.isEmpty)
        print("\(route) memo, two sources, two versions and restored workspace verified")
    }
}
