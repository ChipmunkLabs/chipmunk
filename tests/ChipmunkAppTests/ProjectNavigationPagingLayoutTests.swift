import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectNavigationPagingLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func scopedSearchRequiresExplicitNativeReturnAndOpensExactSelectedLocation() async throws {
        _ = NSApplication.shared
        let f = ScratchProject()
        defer { f.cleanup() }
        let source = (0..<55).map { "func needle\($0)() {}" }.joined(separator: "\n")
        try f.write("Sources/Fixture.swift", source)
        try f.write("Other/Excluded.swift", "func needleElsewhere() {}")
        try f.write("README.md", "# Local synthetic fixture")
        let work = CodingWorkspace()
        work.open(f.url)
        try await wait { !work.reading && work.index != nil }
        let index = try #require(work.index)
        let readme = try #require(index.entries.first { $0.id == "README.md" })
        let expected = try await ProjectNavigationSearch.search("needle", mode: .symbols,
            changedOnly: false, index: index, path: "Sources/")
        #expect(expected.hits.count == 40 && expected.continuation != nil)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            work.select(readme)
            try await wait { !work.reading && work.file?.id == readme.id }
            var presented: String?
            let panel = ProjectNavigationView(work: work, index: index, initialQuery: "needle",
                initialPath: "Sources/", onSelectionPresented: { presented = $0 })
            let width: CGFloat = 790, height: CGFloat = 650
            let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosted; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await wait { editor(in: hosted)?.string == "needle" }
            try await Task.sleep(nanoseconds: 100_000_000)
            #expect(presented == nil && work.file?.id == readme.id)
            let input = try #require(editor(in: hosted))
            let enter = try #require(key(window, "\r", 36))
            let down = try #require(key(window, "\u{f701}", 125))
            input.keyDown(with: enter)
            try await wait { presented == expected.hits[0].id }
            hosted.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
            try png.write(to: output.appendingPathComponent("project-search-page-" + (scheme == .dark ? "dark.png" : "light.png")))
            input.keyDown(with: down)
            try await wait { presented == expected.hits[1].id }
            input.keyDown(with: enter)
            try await wait { !work.reading && work.file?.id == expected.hits[1].entry.id && work.line == expected.hits[1].line }
        }
    }
    private func wait(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition(), "Native project search did not settle", sourceLocation: sourceLocation)
    }
    private func editor(in view: NSView) -> ComposerField.Editor? {
        if let found = view as? ComposerField.Editor { return found }
        for child in view.subviews { if let found = editor(in: child) { return found } }
        return nil
    }
    private func key(_ window: NSWindow, _ characters: String, _ code: UInt16) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: code)
    }
}
