import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ThreeHourRootLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_THREE_HOUR_ROOT_LAYOUT"] == "1"))
    func nativeReadinessPromptImportConventionAndStoragePanelsRenderBothAppearancesWithoutInference() async throws {
        _ = NSApplication.shared
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let project = ScratchProject()
        defer { f.cleanup(); project.cleanup() }
        try project.write("AGENTS.md", "Synthetic conventions\nReview exact source before edit.")
        let model = f.model
        let createdProject = model.projects.create("Synthetic coding project", folder: .local(path: project.url.path))
        let projectID = try #require(createdProject)
        let pack = try PromptRecipePack(entries: [.init(name: "Focused code review", body: "Review {{file}} and explain one verified risk."),
                                                 .init(name: "Release checklist", body: "List the tested features and blockers.")])
        let libraryName = "Chipmunk-Layout-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: libraryName))
        defer { preferences.removePersistentDomain(forName: libraryName) }
        let locations = LibraryLocations(base: f.directory, preferences: preferences, temporary: true)
        await model.newSession()
        let usage = model.usage.snapshot().day.requests
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/three-hour-root-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let palette = try ThemePassport(name: "Quiet slate", accent: .init(red: 53, green: 133, blue: 189), surface: .slate)
        let paletteReview = ThemeImportReview(passport: palette, baseline: .init(theme: .chipmunk, remembered: WorkspaceCustomAccent.initial.rawValue, name: ThemePassport.defaultName))
        let panels: [(String, CGFloat, CGFloat, AnyView)] = [
            ("readiness", 665, 440, AnyView(LocalModelReadinessSheet(model: model))),
            ("prompt-import", 725, 500, AnyView(PromptRecipeImportSheet(history: model.history, baseline: model.history.index.templates, pack: pack))),
            ("convention-preview", 620, 390, AnyView(ProjectConventionsReviewSheet(model: model, projectID: projectID, draft: "Existing owner note", accept: { _ in false }))),
            ("storage", 690, 680, AnyView(ScrollView { StorageSettings(model: model, libraries: locations, schedule: model.schedule).padding(18) })),
            ("theme-palette-v2", 470, 500, AnyView(ThemeImportSheet(review: paletteReview, apply: { _ in })))
        ]
        for (name, width, height, panel) in panels {
            for scheme in [ColorScheme.light, .dark] {
                let host = NSHostingView(rootView: panel.frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .environment(\.colorScheme, scheme).background(WorkspaceBackground()))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                    styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host; window.orderBack(nil)
                try await Task.sleep(for: .milliseconds(300))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
                try png.write(to: output.appendingPathComponent(name + (scheme == .dark ? "-dark.png" : "-light.png")))
                window.orderOut(nil); Self.retainedWindows.append(window)
            }
        }
        #expect(!model.isGenerating && model.usage.snapshot().day.requests == usage)
    }
}
