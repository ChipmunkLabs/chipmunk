import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct PolishLayoutTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_LAYOUT"] == "1"))
    func renderSidebarCustomizationWithExampleUsage() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let first = try model.usage.begin(route: .apple, model: "fixture")
        model.usage.finish(first, outcome: .completed, inputTokens: 123, outputTokens: 45)
        let second = try model.usage.begin(route: .local, model: "fixture")
        model.usage.finish(second, outcome: .completed)
        try model.usage.setDailyRequestCap(10)

        var pins = SidebarPins()
        pins.pin(.review); pins.pin(.stats)
        for scheme in [ColorScheme.dark, .light] {
            let name = scheme == .dark ? "dark" : "light"
            let menu = SidebarMore(model: model, tools: pins.more, page: .chat, choose: { _ in }, customize: {})
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: menu)
            renderer.scale = 1
            try save(try #require(renderer.nsImage), to: path.appendingPathComponent("more-menu-\(name).png"))
            let panel = SidebarCustomize(pins: .constant(pins), done: {})
                .frame(width: 258).background(WorkspaceBackground()).environment(\.colorScheme, scheme)
            // SwiftUI ImageRenderer omits AppKit-backed ScrollView rows.
            // Capture the real hosted layout instead.
            let customization = NSHostingView(rootView: panel)
            customization.frame = NSRect(x: 0, y: 0, width: 258, height: 386)
            customization.layoutSubtreeIfNeeded()
            let bitmap = try #require(customization.bitmapImageRepForCachingDisplay(in: customization.bounds))
            customization.cacheDisplay(in: customization.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: path.appendingPathComponent("customize-sidebar-\(name).png"))
        }

        // AppKit caches the actual scroll-backed stats view offscreen; this is
        // a synthetic example, not the person's own usage or account data.
        let stats = NSHostingView(rootView: UsageStatsView(model: model, ledger: model.usage, back: {})
            .background(WorkspaceBackground()).environment(\.colorScheme, .dark))
        stats.frame = NSRect(x: 0, y: 0, width: 860, height: 720)
        stats.layoutSubtreeIfNeeded()
        if let rep = stats.bitmapImageRepForCachingDisplay(in: stats.bounds) {
            stats.cacheDisplay(in: stats.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: path.appendingPathComponent("stats-synthetic-dark.png"))
            }
        }
    }

    private func save(_ image: NSImage, to url: URL) throws {
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}
