import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct DesktopRefinementLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_DESKTOP_REFINEMENT_LAYOUT"] == "1"))
    func actualDesktopPanelsFitLightAndDark() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let template = PromptTemplate(id: UUID(), name: "Release readiness", body: "Review {{topic}} and list risks.")
        #expect(f.model.history.saveTemplate(template))
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/desktop-refinement-review")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scheme in [ColorScheme.dark, .light] {
            let shell = AnyView(ReleaseUpdatesCard(installedVersion: "1.0.0").padding(22).frame(width: 620))
            let prompts = AnyView(PromptTemplatesSheet(history: f.model.history, draft: "Synthetic draft",
                                                       insert: { _, _ in }))
            let diagnostics = AnyView(LocalModelDiagnosticsSheet(model: f.model))
            for (name, content) in [("updates", shell), ("prompts", prompts), ("diagnostics", diagnostics)] {
                let view = content.environment(\.colorScheme, scheme).background(WorkspaceBackground())
                let host = NSHostingView(rootView: view)
                let size = host.fittingSize
                #expect(size.width > 300 && size.width <= 800)
                #expect(size.height > 100 && size.height <= 800)
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: size.width, height: size.height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host; window.orderBack(nil)
                try await Task.sleep(for: .milliseconds(250))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                let suffix = scheme == .dark ? "dark" : "light"
                try png.write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
                window.orderOut(nil); Self.retainedWindows.append(window)
            }
        }
        #expect(!f.model.isGenerating)
    }
}
