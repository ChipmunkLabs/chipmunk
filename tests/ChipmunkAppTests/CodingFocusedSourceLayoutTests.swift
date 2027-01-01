import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor struct CodingFocusedSourceLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_HOUR_SPRINT_LAYOUT"] == "1"))
    func focusedSourceEditorRendersCompactAndWideLightDarkWithSyntheticScope() async throws {
        _ = NSApplication.shared
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("src/Calculator.swift", "// unseen local context\nfunc add(_ lhs: Int, _ rhs: Int) -> Int {\n    lhs - rhs\n}\n// unseen trailing context\n")
        try disk.write("Tests/CalculatorTests.swift", "func testCalculator() { /* synthetic fixture */ }\n")
        let root = try ProjectFolderScope(disk.url)
        let files = try [root.read("src/Calculator.swift"), root.read("Tests/CalculatorTests.swift")]
        var settings = CodingFocusedSourceContext.settings(for: files)
        settings[0].first = "2"; settings[0].last = "4"; settings[1].included = false
        let context = try CodingFocusedSourceContext(files: files, settings: settings)
        #expect(!context.sourceText.contains("unseen") && context.segments.count == 1)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/hour-sprint-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for width: CGFloat in [520, 760] {
            for scheme in [ColorScheme.light, .dark] {
                let view = CodingFocusedSourceEditor(files: files, settings: .constant(settings))
                    .padding(16).frame(width: width).background(WorkspaceBackground()).environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: view)
                let height = host.fittingSize.height
                #expect(height >= 130 && height <= 500)
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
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
                #expect(png.count > 5_000 && bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height))
                try png.write(to: output.appendingPathComponent("focused-source-\(Int(width))-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
    }
}
