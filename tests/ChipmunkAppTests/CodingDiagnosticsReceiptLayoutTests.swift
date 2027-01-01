import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingDiagnosticsReceiptLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualNativeProblemsReceiptAndStaleSourceBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("test_parser.py", """
        import unittest
        class ParserTest(unittest.TestCase):
            def test_empty_result(self):
                self.assertEqual([], ["synthetic unexpected item"])
        """)
        let model = fixture.model, work = model.coding, actions = model.projectActions
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), command = try #require(ProjectCheck.python.process(in: index.root))
        try actions.request(.check(command), root: index.root, session: model.current?.id)
        let id = try #require(actions.pending?.id)
        try #require(await actions.approve(id, model: model))
        for _ in 0..<500 where actions.busy || work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!actions.busy && !work.reading)
        let receipt = try #require(actions.outputDiagnosticsReceipt)
        let presentation = try #require(CodingDiagnosticsPresentation(model: model, root: index.root))
        let diagnostic = try #require(receipt.report.diagnostics.first { $0.entryID == "test_parser.py" })
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let before = model.usage.snapshot().day.requests
        for stale in [false, true] {
            if stale { try f.write("test_parser.py", "# source changed after receipt\n") }
            let current = try #require(work.index)
            let observed = receipt.inspect(diagnostic, index: current)
            #expect((observed.location != nil) != stale)
            for scheme in [ColorScheme.light, .dark] {
                let panel = CodingDiagnosticsView(model: model, presentation: presentation) { _ in
                    Issue.record("Rendering Problems must not navigate without explicit owner action.")
                }
                let hosted = NSHostingView(rootView: panel.environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 920, height: 650),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                try await Task.sleep(nanoseconds: 500_000_000)
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= 920 && bitmap.pixelsHigh >= 650 && png.count > 5_000)
                try png.write(to: output.appendingPathComponent((stale ? "problems-stale-" : "problems-matched-") + (scheme == .dark ? "dark.png" : "light.png")))
            }
        }
        #expect(model.usage.snapshot().day.requests == before && !model.isGenerating && actions.pending == nil)
    }
}
