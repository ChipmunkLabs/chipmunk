import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingQuickOpenLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualQuickOpenAndCodingToolbarInBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject()
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Sources/UserController.swift", "// synthetic controller\nfunc route() {}\n")
        try f.write("Sources/UserService.swift", "// synthetic service\nfunc lookup() {}\n")
        try f.write("Tests/UserServiceTests.swift", "// synthetic tests\nfunc verify() {}\n")
        try f.write("README.md", "Synthetic project for native UI checks.\n")
        let model = fixture.model, work = model.coding
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        let presentation = CodingQuickOpenPresentation(index: index, recentPaths: [], currentPath: nil)
        let initialQuery = "usr:2"
        let expected = try CodingQuickOpen.search(initialQuery, index: index, recentPaths: [], currentPath: nil, changedOnly: false)
        try #require(expected.hits.count >= 2)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let before = model.usage.snapshot().day.requests
        for scheme in [ColorScheme.light, .dark] {
            // Begin both appearances from an actual different loaded file. A
            // failed Return must not pass simply because the previous run
            // left the expected file selected.
            work.select(expected.hits[0].entry)
            try await waitUntil { !work.reading && work.file?.id == expected.hits[0].id }
            var presentedSelection: String?
            for (name, width, height, panel) in [
                ("quick-open", CGFloat(650), CGFloat(485), AnyView(CodingQuickOpenView(work: work, presentation: presentation, initialQuery: initialQuery, onSelectionPresented: { presentedSelection = $0 }))),
                ("coding-narrow", CGFloat(540), CGFloat(530), AnyView(CodeWorkspaceView(model: model, work: work, actions: model.projectActions, back: {}))),
                ("coding-wide", CGFloat(915), CGFloat(530), AnyView(CodeWorkspaceView(model: model, work: work, actions: model.projectActions, back: {})))
            ] {
                let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                if name == "quick-open" {
                    // Wait for the real async filter to present its exact
                    // first row, rather than guessing on a fixed render delay.
                    try await waitUntil { presentedSelection == expected.hits[0].id }
                } else { try await Task.sleep(nanoseconds: 350_000_000) }
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
                try png.write(to: output.appendingPathComponent(name + (scheme == .dark ? "-dark.png" : "-light.png")))
                // Exercise the actual NSTextView-backed input handler, not a
                // separately simulated selection. Arrow then Return opens an
                // indexed file in the real CodingWorkspace.
                if name == "quick-open" {
                    let input = try #require(editor(in: hosted))
                    let down = try #require(key(window: window, characters: "\u{f701}", code: 125))
                    let enter = try #require(key(window: window, characters: "\r", code: 36))
                    input.keyDown(with: down)
                    // Native key events are delivered on separate run-loop
                    // turns. Wait for the actual SwiftUI selection update to
                    // reach presentation before simulating the next key.
                    try await waitUntil { presentedSelection == expected.hits[1].id }
                    input.keyDown(with: enter)
                    try await waitUntil { !work.reading && work.file?.id == expected.hits[1].id && work.line == 2 }
                    #expect(work.file?.id == expected.hits[1].id && work.line == 2)
                }
            }
        }
        #expect(model.usage.snapshot().day.requests == before && !model.isGenerating)
    }

    private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition(), "Native presentation did not settle", sourceLocation: sourceLocation)
    }

    private func editor(in view: NSView) -> ComposerField.Editor? {
        if let found = view as? ComposerField.Editor { return found }
        for child in view.subviews { if let found = editor(in: child) { return found } }
        return nil
    }

    private func key(window: NSWindow, characters: String, code: UInt16) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }
}
