import AppKit
import SwiftUI
import Testing
@testable import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct QuickChatSwitcherTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func filtersPinnedProjectArchivedAndExactTitleWithoutStoreReads() throws {
        let older = Date(timeIntervalSince1970: 1)
        let newer = Date(timeIntervalSince1970: 2)
        let sessions = [
            SessionSummary(id: "a", title: "Build", model: nil, messageCount: 2, updatedAt: older, firstPromptPreview: "Test output"),
            SessionSummary(id: "b", title: "Build notes", model: nil, messageCount: 1, updatedAt: newer),
            SessionSummary(id: "c", title: "Archived", model: nil, messageCount: 1, updatedAt: newer)
        ]
        var projects = ChatProjects()
        let created = projects.create("Engineering")
        let project = try #require(created)
        projects.move("b", to: project)
        projects.toggleLocalOnly(project)
        var index = ChatIndex()
        index.pin("b")
        index.archive("c")
        index.drafts["a"] = "Unsent"
        let sectionCreated = index.createSection("Research")
        let section = try #require(sectionCreated)
        let moved = index.moveProjectToSection(project, sectionID: section)
        #expect(moved)
        let entries = QuickChatEntry.make(sessions: sessions, projects: projects, index: index, currentID: "a")
        #expect(QuickChatEntry.filtered(entries, scope: .active, query: "").map(\.id) == ["b", "a"])
        #expect(QuickChatEntry.filtered(entries, scope: .pinned, query: "").map(\.id) == ["b"])
        #expect(QuickChatEntry.filtered(entries, scope: .projects, query: "research engineering").map(\.id) == ["b"])
        #expect(QuickChatEntry.filtered(entries, scope: .archived, query: "").map(\.id) == ["c"])
        #expect(QuickChatEntry.filtered(entries, scope: .active, query: "build").map(\.id) == ["a", "b"])
        #expect(QuickChatEntry.filtered(entries, scope: .active, query: "test output").map(\.id) == ["a"])
        #expect(entries.first(where: { $0.id == "a" })?.hasDraft == true)
        #expect(entries.first(where: { $0.id == "a" })?.current == true)
        #expect(entries.first(where: { $0.id == "b" })?.location.contains("Local only") == true)
    }

    @Test func switchingRestoresPerChatDraftsAndRejectsStaleProject() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir.appendingPathComponent("sessions"))
        let first = try await store.create(title: "First")
        let second = try await store.create(title: "Second")
        let model = ChatViewModel(store: store, workspaceDirectory: dir.appendingPathComponent("workspace"), autoLoad: false)
        await model.openSession(id: second.id)
        model.draftPrompt = "Second draft"
        await model.openSession(id: first.id)
        model.draftPrompt = "First draft"
        model.history.archive(second.id)
        let entries = QuickChatEntry.make(sessions: model.sessions, projects: model.projects, index: model.history.index, currentID: first.id)
        let choice = try #require(entries.first(where: { $0.id == second.id }))
        #expect(choice.archived && choice.hasDraft)
        try await QuickChatNavigation.open(choice, model: model)
        #expect(model.current?.id == second.id && model.draftPrompt == "Second draft")
        #expect(model.history.index.drafts[first.id] == "First draft")
        #expect(model.history.index.archived.contains(second.id))
        #expect(!model.isGenerating)
        let previous = try #require(entries.first(where: { $0.id == first.id }))
        let created = model.projects.create("New scope")
        let project = try #require(created)
        model.projects.move(first.id, to: project)
        await #expect(throws: QuickChatIssue.changed) { try await QuickChatNavigation.open(previous, model: model) }
        #expect(model.current?.id == second.id && model.draftPrompt == "Second draft")
    }

    @Test func changedPolicyDuringStoreLoadNeverCommitsSelectionOrDraft() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = QuickOpenGateStore(directory: dir.appendingPathComponent("sessions"))
        let source = try await store.create(title: "Source", model: nil)
        let target = try await store.create(title: "Target", model: nil)
        let model = ChatViewModel(store: store, workspaceDirectory: dir.appendingPathComponent("workspace"), autoLoad: false)
        let created = model.projects.create("Private")
        let project = try #require(created)
        model.projects.move(target.id, to: project)
        model.projects.toggleLocalOnly(project)
        await model.openSession(id: target.id)
        model.draftPrompt = "Target preserved draft"
        await model.openSession(id: source.id)
        model.draftPrompt = "Source preserved draft"
        let choices = QuickChatEntry.make(sessions: model.sessions, projects: model.projects,
                                           index: model.history.index, currentID: source.id)
        let choice = try #require(choices.first(where: { $0.id == target.id }))
        await store.arm(target.id)
        let opening = Task { try await QuickChatNavigation.open(choice, model: model) }
        for _ in 0..<200 {
            if await store.isWaiting() { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let waiting = await store.isWaiting()
        if !waiting { opening.cancel(); await store.release() }
        try #require(waiting)
        // The IDs still match, but the reviewed local-only policy changed.
        model.projects.toggleLocalOnly(project)
        await store.release()
        await #expect(throws: QuickChatIssue.changed) { try await opening.value }
        #expect(model.current?.id == source.id && model.draftPrompt == "Source preserved draft")
        #expect(model.history.index.drafts[target.id] == "Target preserved draft")
        let refreshed = QuickChatEntry.make(sessions: model.sessions, projects: model.projects,
                                            index: model.history.index, currentID: source.id)
        let refreshedChoice = try #require(refreshed.first(where: { $0.id == target.id }))
        model.history.pin(target.id)
        await #expect(throws: QuickChatIssue.changed) { try await QuickChatNavigation.open(refreshedChoice, model: model) }
        #expect(model.current?.id == source.id)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_DESKTOP_REFINEMENT_LAYOUT"] == "1"))
    func renderKeyboardSwitcherLightAndDark() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir.appendingPathComponent("sessions"))
        let first = try await store.create(title: "Release checklist")
        var second = try await store.create(title: "Build logs")
        second = try await store.appendUserMessage(to: second, content: "Review the build and identify warnings.")
        let model = ChatViewModel(store: store, autoLoad: false)
        await model.openSession(id: first.id)
        model.history.pin(second.id)
        model.draftPrompt = "Synthetic draft"
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/desktop-refinement-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: QuickChatSwitcher(model: model, history: model.history, choose: { _ in })
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .tint(WorkspaceTheme.chipmunk.tint)
                .background(WorkspaceBackground())
                .environment(\.colorScheme, scheme))
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: size.width, height: size.height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("quick-switch-\(scheme == .dark ? "dark" : "light").png"))
            #expect(bitmap.pixelsWide >= 600 && bitmap.pixelsHigh >= 350)
            #expect(png.count > 5_000)
            let corner = try #require(bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
            #expect(corner.alphaComponent > 0.95)
            #expect(scheme == .light ? corner.redComponent > 0.85 : corner.redComponent < 0.3)
        }
        #expect(model.current?.id == first.id && model.draftPrompt == "Synthetic draft")
    }
}


private actor QuickOpenGateStore: SessionStoring {
    let backing: SessionStore
    private var blockedID: String?
    private var waiting: CheckedContinuation<Void, Never>?

    init(directory: URL) { backing = SessionStore(directory: directory) }
    func arm(_ id: String) { blockedID = id }
    func isWaiting() -> Bool { waiting != nil }
    func release() { blockedID = nil; waiting?.resume(); waiting = nil }
    func listSessions() async throws -> [SessionSummary] { try await backing.listSessions() }
    func load(id: String) async throws -> Session {
        if id == blockedID { await withCheckedContinuation { waiting = $0 } }
        return try await backing.load(id: id)
    }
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
}
