import AppKit
import ChipmunkCore
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct IsolatedPythonLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func realFixtureConfigurationAndReviewReadableInBothAppearancesWithoutDispatch() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        let exact = "import unittest\nfrom values import RESULT\nclass ExactSuite(unittest.TestCase):\n    def test_value(self):\n        self.assertEqual(RESULT, 1)\n"
        try f.write("test_exact.py", exact)
        try f.write("values.py", "RESULT = 1\n")
        try f.write("test_data.json", "{\"value\": 1}\n")
        let model = fixture.model, work = model.coding
        work.open(f.url)
        for _ in 0..<400 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first)
        let preparation = try IsolatedPythonPreparation(catalog: catalog, candidate: candidate, index: index, session: model.current?.id)
        let reviewed = try await preparation.prepare(paths: [candidate.path, "values.py"], suite: "ExactSuite")
        let runtime = IsolatedPythonStatus(version: IsolatedPythonLimits.version, runtime: IsolatedPythonLimits.runtimeVersion,
                                           runtimeDigest: String(repeating: "a", count: 64), ready: true, issue: nil)
        let route = IsolatedPythonRoute(status: { runtime }, run: { _, _ in
            Issue.record("Rendering the explicit isolated-check UI must never run code.")
            throw ProjectProblem("Unexpected fixture dispatch")
        }, cancel: { _ in false })
        let receiptObject: [String: Any] = ["id": reviewed.id.uuidString.lowercased(), "path": candidate.path,
            "suite": "ExactSuite", "method": candidate.name, "sourceDigest": reviewed.request.sourceDigest ?? "",
            "testsRun": 1, "failures": 0, "errors": 0, "skipped": 0, "expectedFailures": 0, "unexpectedSuccesses": 0]
        let receipt = try JSONDecoder().decode(IsolatedPythonTestReceipt.self, from: JSONSerialization.data(withJSONObject: receiptObject))
        let observation = IsolatedPythonObservation(id: reviewed.id, runtime: runtime.runtime, runtimeDigest: runtime.runtimeDigest,
                                                    outcome: .exited, exitCode: 0, output: "Synthetic fixture output only\none unittest ran\nOK\n",
                                                    changedPaths: [], receipt: receipt, cleanupConfirmed: true, issue: nil)
        let result = IsolatedPythonResultPresentation(reviewed: reviewed, expectedStatus: runtime, observation: observation,
                                                     currentSource: false, currentIssue: "Current original was refreshed. This is historical.")
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let before = model.usage.snapshot().day.requests
        for scheme in [ColorScheme.light, .dark] {
            let panels: [(String, AnyView)] = [
                ("configure", AnyView(IsolatedPythonCheckView(model: model, preparation: preparation, route: route))),
                ("review", AnyView(IsolatedPythonFixtureReviewPane(prepared: reviewed, reviewedPaths: .constant([candidate.path]), selectedReviewPath: .constant(candidate.path), running: false).padding(22))),
                ("result", AnyView(IsolatedPythonResultCard(value: result).padding(22)))
            ]
            for (name, panel) in panels {
                let width: CGFloat = 825, height: CGFloat = 650
                let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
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
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
                try png.write(to: output.appendingPathComponent("isolated-python-" + name + (scheme == .dark ? "-dark.png" : "-light.png")))
            }
        }
        #expect(model.projectActions.pending == nil && model.projectActions.events.isEmpty && !model.isGenerating)
        #expect(model.usage.snapshot().day.requests == before)
        #expect(try index.root.read(candidate.path).text == exact)
    }
}
