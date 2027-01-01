import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ReferenceChatWindowTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func separateSavedReferenceDoesNotChangeCurrentChatDraftOrPolicy() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir.appendingPathComponent("sessions"))
        var source = try await store.create(title: "Reference", model: nil)
        source = try await store.appendUserMessage(to: source, content: "Saved source")
        source = try await store.appendAssistantMessage(to: source, content: "Saved answer", state: .complete)
        let active = try await store.create(title: "Active editor")
        let model = ChatViewModel(store: store, workspaceDirectory: dir.appendingPathComponent("workspace"), autoLoad: false)
        let created = model.projects.create("Private")
        let project = try #require(created)
        model.projects.move(source.id, to: project)
        model.projects.toggleLocalOnly(project)
        await model.openSession(id: active.id)
        model.draftPrompt = "Unsent active draft"
        let reference = try await model.referenceChatSnapshot(id: source.id)
        #expect(reference.sessionID == source.id)
        #expect(reference.messages.map(\.content) == ["Saved source", "Saved answer"])
        #expect(reference.scope.project?.localOnly == true)
        #expect(model.current?.id == active.id && model.draftPrompt == "Unsent active draft")
        #expect(!model.isGenerating)

        source = try await store.appendUserMessage(to: source, content: "Later saved")
        await model.refreshSessions()
        #expect(reference.messages.count == 2)
        let refreshed = try await model.referenceChatSnapshot(id: source.id)
        #expect(refreshed.messages.count == 3)
        #expect(model.current?.id == active.id && model.draftPrompt == "Unsent active draft")
        try await store.delete(id: source.id)
        await model.refreshSessions()
        await #expect(throws: ReferenceChatIssue.unavailable) { try await model.referenceChatSnapshot(id: source.id) }
    }

    @Test func exactIDAndInvalidationPreventStaleReferencePublication() async throws {
        let a = Session(id: "first", title: "First")
        let b = Session(id: "second", title: "Second")
        let scope = try #require(ReferenceChatScope(projects: ChatProjects(), sessionID: a.id))
        let first = ReferenceChatSnapshot(session: a, scope: scope)
        let second = ReferenceChatSnapshot(session: b, scope: scope)
        let state = ReferenceChatState(sessionID: a.id)
        await state.refresh { second }
        #expect(state.snapshot == nil && state.notice == ReferenceChatIssue.wrongID.localizedDescription)

        let gate = ReferenceLoadGate()
        let pending = Task { await state.refresh { await gate.wait(); return first } }
        for _ in 0..<300 where !gate.waiting { await Task.yield() }
        try #require(gate.waiting)
        #expect(state.loading)
        state.invalidate("Account changed")
        gate.release()
        await pending.value
        #expect(state.snapshot == nil && state.notice == "Account changed" && !state.loading)
        await state.refresh { first }
        #expect(state.snapshot?.sessionID == a.id && state.notice == nil)
        state.invalidate("Deleted")
        #expect(state.snapshot == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_DESKTOP_REFINEMENT_LAYOUT"] == "1"))
    func renderActualReferenceLightAndDark() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir.appendingPathComponent("sessions"))
        var source = try await store.create(title: "Synthetic reference")
        source = try await store.appendUserMessage(to: source, content: "How should we compare two algorithms?")
        source = try await store.appendAssistantMessage(to: source, content: "## Reference answer\nReview both on the same inputs.\n\n- Compare correctness\n- Compare runtime", state: .complete)
        let model = ChatViewModel(store: store, autoLoad: false)
        await model.refreshSessions()
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/desktop-refinement-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: ReferenceChatWindow(model: model, sessionID: source.id)
                .frame(width: 640, height: 660).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 640, height: 660),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("reference-\(scheme == .dark ? "dark" : "light").png"))
            #expect(bitmap.pixelsWide >= 640 && bitmap.pixelsHigh >= 660)
            #expect(png.count > 5_000)
        }
        #expect(model.current == nil && !model.isGenerating)
    }
}

@MainActor private final class ReferenceLoadGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}
