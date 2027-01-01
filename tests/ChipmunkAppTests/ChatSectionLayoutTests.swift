import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// A native rendering of the actual sidebar with synthetic chats and project
/// metadata. No account, user library, model inference or project access.
@MainActor
struct ChatSectionLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_LAYOUT"] == "1"))
    func renderSyntheticSectionsAlongsideProjects() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory.appendingPathComponent("sessions"))
        let draft = try await store.create(title: "Design notes", model: nil)
        let reviewed = try await store.create(title: "Research outline", model: nil)
        let pinned = try await store.create(title: "Quick reference", model: nil)
        let projectChat = try await store.create(title: "Build checklist", model: nil)
        _ = try await store.create(title: "Unsorted ideas", model: nil)
        let model = ChatViewModel(store: store, workspaceDirectory: directory.appendingPathComponent("Workspace"),
                                  autoLoad: false)
        await model.loadAll()
        let projectID = model.projects.create("Chipmunk demo")
        let project = try #require(projectID)
        model.projects.move(reviewed.id, to: project)
        let unsectionedID = model.projects.create("Personal project")
        let unsectioned = try #require(unsectionedID)
        model.projects.move(projectChat.id, to: unsectioned)
        let researchID = model.history.createSection("Research", movingProject: project)
        let research = try #require(researchID)
        let moved = model.history.moveToSection(draft.id, sectionID: research)
        #expect(moved)
        _ = model.history.createSection("Reading list")
        model.history.pin(pinned.id)

        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let content = ChatSidebar(model: model, history: model.history, page: .chat, open: { _ in }, newChat: { _ in })
                .frame(width: 280, height: 700)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme)
            let hosting = NSHostingView(rootView: content)
            // SwiftUI List rows are lazy AppKit-backed views. Match the
            // offscreen synthetic WorkspaceRoot capture; never activate or
            // front the test window or include another application's view.
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 280, height: 700),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(nanoseconds: 350_000_000)
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("sections-sidebar-\(scheme == .dark ? "dark" : "light").png"))
            #expect(bitmap.pixelsWide >= 280 && bitmap.pixelsHigh >= 700)
            #expect(png.count > 5_000, "Native sidebar capture must contain actual rendered content")
        }
    }
}
