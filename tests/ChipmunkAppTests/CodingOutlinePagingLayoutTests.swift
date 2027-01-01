import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingOutlinePagingLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeOutlineTailSearchAndReturnOpenTheExactSourceInBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject()
        defer { f.cleanup() }
        let text = ((0..<630).map { "func helper\($0)() {}" } + ["func tailNeedle() {}"]).joined(separator: "\n")
        try f.write("large.swift", text)
        let work = CodingWorkspace()
        work.open(f.url)
        try await wait { !work.reading && work.index != nil }
        let index = try #require(work.index), entry = try #require(index.entries.first)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            work.select(entry, line: 1)
            try await wait { !work.reading && work.line == 1 }
            let source = try #require(work.file)
            let expected = try #require(CodingSymbols.matching(source, query: "tailNeedle", afterLine: 0, limit: 150).symbols.first)
            var presented: String?
            let panel = CodingSourceOutlineView(work: work, file: source, snapshot: index.snapshot,
                                                initialQuery: "tailNeedle", onSelectionPresented: { presented = $0 })
            let width: CGFloat = 650, height: CGFloat = 555
            let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosted; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await wait { presented == expected.id }
            hosted.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
            try png.write(to: output.appendingPathComponent("outline-tail-" + (scheme == .dark ? "dark.png" : "light.png")))
            let editor = try #require(editor(in: hosted))
            let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            editor.keyDown(with: enter)
            try await wait { !work.reading && work.line == 631 && work.file?.sameVersion(as: source) == true }
        }
    }
    private func wait(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<650 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition(), "Exact native outline did not present or open its target.", sourceLocation: sourceLocation)
    }
    private func editor(in view: NSView) -> ComposerField.Editor? {
        if let found = view as? ComposerField.Editor { return found }
        for child in view.subviews { if let found = editor(in: child) { return found } }
        return nil
    }
}
