import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp
import ChipmunkCore

@Suite(.serialized)
struct WorkspaceNavigationTests {
    /// NSWindow's dealloc over-releases after `close()`, and the stale pointer
    /// only crashes when a later test's main-queue job reuses the memory.
    /// Keeping closed windows alive until process exit sidesteps that.
    private static var leakedWindows: [NSWindow] = []
    private let allPages = WorkspacePage.allCases

    @MainActor
    @Test func menuVisibilityEchoesDoNotRewritePreferencesOrOverrideAnUnavailableWindow() {
        var stored = true
        var writes = [Bool]()
        let preference = Binding(get: { stored }, set: { new in stored = new; writes.append(new) })
        let hidden = ChipMenuVisibility.insertion(preference, ready: false)
        #expect(!hidden.wrappedValue)
        hidden.wrappedValue = false
        #expect(stored && writes.isEmpty)
        let menu = ChipMenuVisibility.insertion(preference, ready: true)
        for _ in 0..<100 { menu.wrappedValue = true }
        #expect(writes.isEmpty)
        menu.wrappedValue = false
        for _ in 0..<100 { menu.wrappedValue = false }
        #expect(!stored && writes == [false])
        // A Settings change must still reach an already-mounted menu.
        preference.wrappedValue = true
        #expect(menu.wrappedValue && writes == [false, true])
    }

    @MainActor
    private func makeModel() -> (ChatViewModel, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        return (model, directory)
    }

    @MainActor
    @Test func cmdNActionNavigatesToANewSelectedChatFromEveryPage() async throws {
        let (model, directory) = makeModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        await model.newSession()
        let start = try #require(model.current?.id)

        for page in allPages {
            let router = WorkspaceRouter()
            router.open(page, model: model)
            #expect(router.page == page)
            let previous = model.current?.id

            // WorkspaceCommands and the sidebar New chat button both call
            // this shared router action.
            let task = router.newChat(in: nil, model: model)
            #expect(router.page == .chat, "Navigation must happen before async session creation")
            await task?.value

            let selected = try #require(model.current?.id)
            #expect(selected != previous, "New chat from \(page.rawValue) must select a new session")
            #expect(selected != start)
            #expect(model.sessions.contains { $0.id == selected })
            #expect(router.page == .chat)
        }
        #expect(model.sessions.count == allPages.count + 1)
    }

    @MainActor
    @Test func statsIsAWorkspaceAndSettingsReturnsToIt() async throws {
        let (model, directory) = makeModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        let router = WorkspaceRouter()
        #expect(WorkspaceCommand.typed(in: "/stats") == .stats)
        router.perform(.stats, model: model)
        #expect(router.page == .stats)
        #expect(SidebarPins().more.contains(.stats))
        router.open(.settings, model: model)
        router.back(in: model)
        #expect(router.page == .stats)
        router.back(in: model)
        #expect(router.page == .chat)
    }

    @MainActor
    @Test func newChatIsBlockedWhileStreamingAndMenuAvailabilityMatches() async throws {
        let (model, directory) = makeModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        await model.newSession()
        let original = try #require(model.current?.id)
        let router = WorkspaceRouter()
        router.open(.chip, model: model)

        #expect(router.canStartNewChat(in: model))
        #expect(router.canOpenSettings(in: model))

        model.isStreaming = true
        #expect(!router.canStartNewChat(in: model))
        let task = router.newChat(in: nil, model: model)
        #expect(task == nil)
        #expect(router.page == .chip)
        #expect(model.current?.id == original)
        model.isStreaming = false
    }

    @MainActor
    @Test func settingsNavigationReturnsToChipOrChat() async throws {
        let (model, directory) = makeModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        let router = WorkspaceRouter()

        router.open(.chip, model: model)
        router.open(.settings, model: model)
        #expect(router.page == .settings)
        #expect(router.settingsFromChip)
        #expect(!router.canOpenSettings(in: model))
        router.back(in: model)
        #expect(router.page == .chip)

        router.open(.chat, model: model)
        router.open(.settings, model: model)
        #expect(!router.settingsFromChip)
        router.back(in: model)
        #expect(router.page == .chat)
    }

    @MainActor
    @Test func sidebarNewChatButtonNavigatesAndCreatesSession() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let (model, directory) = makeModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        await model.newSession()
        let original = try #require(model.current?.id)
        let router = WorkspaceRouter()

        let hosting = NSHostingView(rootView: WorkspaceRoot(model: model, router: router)
            .frame(width: 1000, height: 650))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 650),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            Self.leakedWindows.append(window)
        }
        try await Task.sleep(nanoseconds: 400_000_000)

        func click(yFromTop: CGFloat) {
            let point = CGPoint(x: 70, y: hosting.bounds.height - yFromTop)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1
                ) else { continue }
                window.sendEvent(event)
            }
        }

        // Navigate to Chip, then click the regular sidebar New chat row.
        click(yFromTop: 97)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(router.page == .chip)
        click(yFromTop: 63)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(router.page == .chat)
        try await Task.sleep(nanoseconds: 700_000_000)
        let selected = try #require(model.current?.id)
        #expect(selected != original)
        #expect(model.sessions.contains { $0.id == selected })
    }

    @MainActor
    @Test func windowsKeepIndependentPagesAndMenuCommandsFollowTheKeyWindow() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let (model, directory) = makeModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        await model.newSession()
        let original = try #require(model.current?.id)

        let windowA = NSWindow(
            contentRect: NSRect(x: 50, y: 50, width: 1000, height: 650),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        let windowB = NSWindow(
            contentRect: NSRect(x: 150, y: 100, width: 1000, height: 650),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        var keyWindow: NSWindow?
        let center = WorkspaceCommandCenter(keyWindow: { keyWindow }, mainWindow: { keyWindow })
        let routerA = WorkspaceRouter()
        let routerB = WorkspaceRouter()
        let hostingA = NSHostingView(
            rootView: WorkspaceWindow(model: model, commands: center, router: routerA)
                .frame(width: 1000, height: 650)
        )
        let hostingB = NSHostingView(
            rootView: WorkspaceWindow(model: model, commands: center, router: routerB)
                .frame(width: 1000, height: 650)
        )
        defer {
            windowA.close()
            windowB.close()
            Self.leakedWindows.append(contentsOf: [windowA, windowB])
        }
        windowA.contentView = hostingA
        windowB.contentView = hostingB

        keyWindow = windowA
        windowA.makeKeyAndOrderFront(nil)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(center.currentRouter === routerA)

        routerA.open(.chip, model: model)
        #expect(routerA.page == .chip)
        #expect(routerB.page == .chat)
        #expect(center.canOpenSettings(in: model))
        center.openSettings(in: model)
        #expect(routerA.page == .settings)
        #expect(routerA.settingsFromChip)
        #expect(routerB.page == .chat)

        keyWindow = windowB
        windowB.makeKeyAndOrderFront(nil)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(center.currentRouter === routerB)
        routerB.open(.chip, model: model)
        #expect(routerB.page == .chip)
        #expect(routerA.page == .settings)
        #expect(center.canStartNewChat(in: model))
        let task = center.newChat(in: nil, model: model)
        #expect(routerB.page == .chat)
        #expect(routerA.page == .settings)
        await task?.value
        let selected = try #require(model.current?.id)
        #expect(selected != original)
        #expect(model.sessions.contains { $0.id == selected })

        // The Settings command is disabled only while the key window is
        // already showing Settings.
        #expect(center.canOpenSettings(in: model))
        keyWindow = windowA
        windowA.makeKeyAndOrderFront(nil)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(center.currentRouter === routerA)
        #expect(!center.canOpenSettings(in: model))
        center.openSettings(in: model)
        #expect(routerA.page == .settings)
        #expect(routerB.page == .chat)
    }
}
