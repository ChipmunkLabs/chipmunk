import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectEditorLeaseLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func staleDraftRecoveryOnlyPanelReadableInBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Sources/Fixture.swift", "let original = 1\n")
        let root = try ProjectFolderScope(f.url), file = try root.read("Sources/Fixture.swift")
        let actions = ProjectActions()
        #expect(actions.beginEditing(file, root: root, session: "fixture"))
        actions.editorText = "let working = 2\n"
        try f.write(file.id, "let external = 3\n")
        #expect(throws: ProjectProblem.self) {
            try actions.request(.edit(ProjectEdit(file: file, replacement: actions.editorText)), root: root, session: "fixture")
        }
        #expect(actions.pending == nil && actions.editorStaleReason != nil)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let panel = CodingStaleWorkingCopyView(path: actions.editorLease?.file.id, reason: actions.editorStaleReason,
                                                   cancel: { actions.discard() }, copy: {})
            let width: CGFloat = 696, height: CGFloat = 480
            let hosted = NSHostingView(rootView: panel.padding(22).frame(width: width, height: height)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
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
            #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 3_000)
            try png.write(to: output.appendingPathComponent("stale-working-copy-" + (scheme == .dark ? "dark.png" : "light.png")))
        }
        #expect(actions.editorText == "let working = 2\n")
        #expect(try root.read(file.id).text == "let external = 3\n")
    }
}
