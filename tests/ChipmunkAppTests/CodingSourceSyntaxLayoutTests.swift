import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingSourceSyntaxLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeExactSourceSyntaxAndFindHighlightBothAppearancesWithoutChangingPreferences() async throws {
        _ = NSApplication.shared
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Example.swift", """
        // Example: preserve exact source bytes.
        func clamp(_ value: Int, upper: Int) -> Int {
            return min(value, upper)
        }

        let threshold = 42
        let label = "Ready"
        """)
        let root = try ProjectFolderScope(f.url), file = try root.read("Example.swift")
        let lines = CodingSourceSearch.lines(file.text), version = CodingSourceVersion(file)
        let matches = try CodingSourceSearch.search(.init(text: "return", matchCase: true), in: file).matches
        let selected = try #require(matches.first)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            var captures: [Data] = []
            for syntax in [true, false] {
                var presented: Bool?
                let panel = CodingSourceLinesView(lines: lines, requestedLine: selected.line, matches: matches, selected: selected,
                                                  revision: 1, sourcePath: file.id, sourceVersion: version, syntaxEnabled: syntax,
                                                  onSyntaxPresented: { presented = $0 })
                let hosted = NSHostingView(rootView: panel.frame(width: 720, height: 400)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk).background(WorkspaceBackground())
                    .environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 720, height: 400),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                for _ in 0..<500 where presented != syntax { try await Task.sleep(nanoseconds: 10_000_000) }
                try #require(presented == syntax)
                try await Task.sleep(nanoseconds: 100_000_000)
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= 720 && bitmap.pixelsHigh >= 400 && png.count > 5_000)
                captures.append(png)
                try png.write(to: output.appendingPathComponent((syntax ? "source-syntax-" : "source-plain-") + (scheme == .dark ? "dark.png" : "light.png")))
            }
            #expect(captures.count == 2 && captures[0] != captures[1])
        }
        #expect(try root.read(file.id).sameVersion(as: file))
    }
}
