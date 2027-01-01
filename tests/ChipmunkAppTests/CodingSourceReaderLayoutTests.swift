import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingSourceReaderLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func renderFindAndGoToLineFromExactLoadedSource() async throws {
        _ = NSApplication.shared
        let f = ScratchProject()
        defer { f.cleanup() }
        let source = """
        // Synthetic source for literal find review
        struct Service {
            let input = "sample sample"
            func result() -> String {
                "sample SAMPLE result"
            }
        }
        """
        try f.write("Sources/Service.swift", source)
        let work = CodingWorkspace()
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        work.select(try #require(index.entries.first))
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let file = try #require(work.file)
        let request = CodingGoToLineRequest(snapshot: index.snapshot, version: CodingSourceVersion(file),
                                            path: file.id, lineCount: CodingSourceSearch.lines(file.text).count,
                                            initialLine: 3)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let panels: [(String, CGFloat, CGFloat, AnyView)] = [
                ("source-find", 540, 300, AnyView(CodingSourceReader(work: work, file: file, snapshot: index.snapshot,
                    initialFind: "sample", jump: { try await work.jumpToLine($0, line: $1) }))),
                ("source-go-line", 430, 260, AnyView(CodingGoToLineSheet(request: request, available: { true },
                    apply: { try await work.jumpToLine(request, line: $0) })))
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
        #expect(work.file?.sameVersion(as: file) == true && work.line == nil)
    }
}
