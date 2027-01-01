import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingWorkingSetLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func renderPreparedPathPickerAndEditorBadgeInBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject()
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Sources/RequestCoordinator.swift", "// synthetic code\nfunc start() {}\n")
        try f.write("Tests/RequestCoordinatorTests.swift", "// synthetic fixture\nfunc verify() {}\n")
        try f.write("Sources/Transport.swift", "// separate active file\nfunc send() {}\n")
        try f.write("Sources/Models.swift", "// unselected source\nstruct Model {}\n")
        let model = fixture.model, work = model.coding
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        for path in ["Sources/RequestCoordinator.swift", "Tests/RequestCoordinatorTests.swift"] {
            let entry = try #require(index.entries.first(where: { $0.id == path }))
            try await work.addWorkingPath(entry, snapshot: index.snapshot)
        }
        let active = try #require(index.entries.first(where: { $0.id == "Sources/Transport.swift" }))
        work.select(active)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(try work.actionSourceNames(in: index) == ["Sources/RequestCoordinator.swift", "Tests/RequestCoordinatorTests.swift"])
        let prepared = work.workingSet
        let before = model.usage.snapshot().day.requests
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let panels: [(String, CGFloat, CGFloat, AnyView)] = [
                ("working-set", 720, 530, AnyView(CodingWorkingSetView(work: work, presentation: .init(index: index), allowModify: { true }))),
                ("working-set-editor", 540, 530, AnyView(CodeWorkspaceView(model: model, work: work, actions: model.projectActions, back: {})))
            ]
            for (name, width, height, inner) in panels {
                let host = NSHostingView(rootView: inner.frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk).background(WorkspaceBackground())
                    .environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                try await Task.sleep(nanoseconds: 350_000_000)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
                try png.write(to: output.appendingPathComponent(name + (scheme == .dark ? "-dark.png" : "-light.png")))
            }
        }
        #expect(work.workingSet == prepared && work.file?.id == active.id)
        work.refresh()
        for _ in 0..<600 where work.reading || work.index?.snapshot == index.snapshot {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let next = try #require(work.index)
        try #require(!work.reading && next.snapshot != index.snapshot)
        #expect(work.workingSet.staleEstimates && work.workingSet.estimatedBytes == prepared.estimatedBytes)
        let stale = work.workingSet
        for scheme in [ColorScheme.light, .dark] {
            let width: CGFloat = 720, height: CGFloat = 530
            let panel = CodingWorkingSetView(work: work, presentation: .init(index: next), allowModify: { true })
            let host = NSHostingView(rootView: panel.frame(width: width, height: height)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk).background(WorkspaceBackground())
                .environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(nanoseconds: 350_000_000)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(bitmap.pixelsWide >= 720 && png.count > 5_000)
            try png.write(to: output.appendingPathComponent("working-set-stale-" + (scheme == .dark ? "dark" : "light") + ".png"))
        }
        #expect(work.workingSet == stale)
        try await work.recheckWorkingSetSizes(snapshot: next.snapshot)
        #expect(!work.workingSet.staleEstimates && work.workingSet.estimatedBytes == prepared.estimatedBytes)
        #expect(model.usage.snapshot().day.requests == before && !model.isGenerating)
    }
}
