import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor struct CodingInvestigationLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_HOUR_SPRINT_LAYOUT"] == "1"))
    func nativeInvestigationManifestSupportsLightDarkWithoutReadingOrLaunchingTasks() async throws {
        _ = NSApplication.shared
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        try disk.write("Sources/Arithmetic.swift", "func add(_ x: Int, _ y: Int) -> Int { x + y }\n")
        try disk.write("Tests/ArithmeticTests.swift", "// synthetic fixture\n")
        let model = workspace.model, work = model.coding
        work.open(disk.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), root = index.root
        let before = try root.read("Sources/Arithmetic.swift")
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/hour-sprint-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let view = CodingInvestigationView(model: model, work: work, actions: model.projectActions, index: index,
                sessionID: model.current?.id, selectedPaths: ["Sources/Arithmetic.swift"],
                openGuided: { _ in throw ProjectProblem("Layout must not open Guided") })
                .environment(\.colorScheme, scheme).background(WorkspaceBackground())
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 700),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(for: .milliseconds(250))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(png.count > 10_000 && bitmap.pixelsWide >= 900 && bitmap.pixelsHigh >= 700)
            try png.write(to: output.appendingPathComponent("coding-investigation-\(scheme == .dark ? "dark" : "light").png"))
        }
        #expect(!model.projectActions.busy && model.projectActions.pending == nil)
        #expect(try root.read("Sources/Arithmetic.swift").sameVersion(as: before))
    }
}
