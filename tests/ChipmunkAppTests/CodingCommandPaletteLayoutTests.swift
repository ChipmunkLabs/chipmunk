import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingCommandPaletteLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualSearchKeyboardOpensReviewSetupInBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("main.swift", "func go() {}")
        let model = fixture.model, work = model.coding
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(work.index != nil)
        let before = model.usage.snapshot().day.requests
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            var chosen: CodingPaletteAction?
            var workspaceAction: WorkspaceCommand?
            let panel = CommandPalette(model: model, codeFirst: true, initialQuery: "test", initialCategory: .code,
                                       prepareCode: { chosen = $0 }) { workspaceAction = $0 }
            let hosted = NSHostingView(rootView: panel.environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 620, height: 480),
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
            #expect(bitmap.pixelsWide >= 620 && bitmap.pixelsHigh >= 480 && png.count > 5_000)
            try png.write(to: output.appendingPathComponent("command-palette-" + (scheme == .dark ? "dark.png" : "light.png")))
            let editor = try #require(editor(in: hosted))
            let context = CodingPaletteContext(model: model)
            let expected = PaletteCatalog.search(PaletteCatalog.rows(context: context, workspaceBlocked: false, streaming: false, codeFirst: true),
                                                 query: "test", category: .code)
            try #require(expected.count >= 2 && expected[1].disabledReason == nil)
            guard case .code(let action) = expected[1].id else { throw ProjectProblem("Expected a local coding command.") }
            editor.keyDown(with: try #require(key(window: window, characters: "\u{f701}", code: 125)))
            try await Task.sleep(nanoseconds: 50_000_000)
            editor.keyDown(with: try #require(key(window: window, characters: "\r", code: 36)))
            try await Task.sleep(nanoseconds: 50_000_000)
            #expect(chosen == action && workspaceAction == nil)
            #expect(model.projectActions.pending == nil && !model.isGenerating)
        }
        #expect(model.usage.snapshot().day.requests == before)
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
