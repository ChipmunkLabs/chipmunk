import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingFileTabsLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualNativeTabStripInNarrowAndWideReaderBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Sources/App/Controller.swift", "func route() {}\n")
        try f.write("Tests/App/Controller.swift", "func testRoute() {}\n")
        try f.write("Sources/Library/Service.swift", "func lookup() {}\n")
        let model = fixture.model, work = model.coding
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        for entry in index.entries {
            work.select(entry)
            for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!work.reading && work.file?.id == entry.id)
        }
        try work.toggleFileTabPin("Sources/App/Controller.swift", snapshot: index.snapshot)
        try #require(work.tabs.items.count == 3)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let before = model.usage.snapshot().day.requests
        for scheme in [ColorScheme.light, .dark] {
            for (name, width) in [("tabs-narrow", CGFloat(540)), ("tabs-wide", CGFloat(915))] {
                let hosted = NSHostingView(rootView: CodeWorkspaceView(model: model, work: work, actions: model.projectActions, back: {})
                    .frame(width: width, height: 550).environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: 550),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                try await Task.sleep(nanoseconds: 350_000_000)
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= 550 && png.count > 5_000)
                try png.write(to: output.appendingPathComponent(name + (scheme == .dark ? "-dark.png" : "-light.png")))
            }
        }
        #expect(model.usage.snapshot().day.requests == before && !model.isGenerating && model.projectActions.pending == nil)
    }
}
