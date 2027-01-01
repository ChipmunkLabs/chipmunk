import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingBlockedProjectTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func actualUnsupportedNestedGitSubfolderStopsSourceActionsWithoutWidening() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Nested/Source.swift", "let hiddenFromWrongScope = 1\n")
        _ = try await f.git(["init", "--quiet"])
        let model = fixture.model, work = model.coding
        work.open(f.url.appendingPathComponent("Nested"))
        for _ in 0..<600 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        #expect(index.sourceScopeBlocked && index.entries.isEmpty && index.root.url.lastPathComponent == "Nested")
        #expect(work.file == nil && !work.canPrepareSources && model.projectActions.pending == nil)
        let context = CodingPaletteContext(model: model)
        for action in [CodingPaletteAction.quickOpen, .projectSearch, .workingSet, .guided, .plan, .askFiles, .subagents, .batchEdit, .newFile,
                       .chooseChecks, .discoverTests, .runnerReadiness] {
            #expect(context.reason(for: action)?.contains("indexing is paused") == true)
        }
        #expect(context.reason(for: .refresh) == nil && context.reason(for: .taskBoard) == nil && context.reason(for: .codingActivity) == nil)
        #expect(!model.isGenerating)
        #expect(work.root == index.root)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeBlockedProjectRecoveryIsReadableWithoutAutomaticRootWidening() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Nested/Source.swift", "let test = 1\n")
        _ = try await f.git(["init", "--quiet"])
        let model = fixture.model, work = model.coding
        work.open(f.url.appendingPathComponent("Nested"))
        for _ in 0..<600 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        #expect(index.sourceScopeBlocked)
        let before = model.usage.snapshot().day.requests
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let panel = CodeWorkspaceView(model: model, work: work, actions: model.projectActions, back: {})
            let width: CGFloat = 640, height: CGFloat = 570
            let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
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
            #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
            try png.write(to: output.appendingPathComponent("blocked-code-scope-" + (scheme == .dark ? "dark.png" : "light.png")))
        }
        #expect(work.root == index.root && work.index?.sourceScopeBlocked == true && model.usage.snapshot().day.requests == before)
        #expect(model.projectActions.pending == nil && !model.isGenerating)
    }
}
