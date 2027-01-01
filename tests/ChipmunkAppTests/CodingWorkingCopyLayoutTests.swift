import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingWorkingCopyLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeEditorPreservesExactCRLFAndUndoAndShowsRealWorkingCopyInBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject()
        defer { f.cleanup() }
        let original = "func sample() {\r\n    let value = 1\r\n    print(value)\r\n}\r\n"
        try f.write("sample.swift", original)
        let file = try ProjectFolderScope(f.url).read("sample.swift")
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let preferenceSuite = "chipmunk-native-editor-layout-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: preferenceSuite))
        preferences.set(true, forKey: CodingSyntaxColor.storageKey)
        defer { preferences.removePersistentDomain(forName: preferenceSuite) }
        for scheme in [ColorScheme.light, .dark] {
            let text = DraftBox(original)
            let panel = CodingWorkingCopyEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                                original: file, enabled: true)
            let width: CGFloat = 720, height: CGFloat = 400
            let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk).defaultAppStorage(preferences)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosted; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await wait { editor(in: hosted)?.string.utf8.elementsEqual(original.utf8) == true }
            let input = try #require(editor(in: hosted))
            let lineEnd = (original as NSString).range(of: "    let value = 1")
            input.setSelectedRange(NSRange(location: NSMaxRange(lineEnd), length: 0))
            // Separate undo groups deterministically for AppKit's native
            // insertion. These are actual NSTextView editing actions.
            input.draftUndo.groupsByEvent = false
            input.draftUndo.beginUndoGrouping()
            input.insertNewline(nil)
            input.draftUndo.endUndoGrouping()
            let changed = original.replacingOccurrences(of: "    let value = 1\r\n", with: "    let value = 1\r\n    \r\n")
            try await wait { text.value.utf8.elementsEqual(changed.utf8) }
            #expect(input.string.utf8.elementsEqual(changed.utf8))
            try await Task.sleep(nanoseconds: 50_000_000)
            #expect(input.draftUndo.canUndo)
            input.draftUndo.undo()
            try await wait { text.value.utf8.elementsEqual(original.utf8) }
            #expect(input.draftUndo.canRedo)
            input.draftUndo.redo()
            try await wait { text.value.utf8.elementsEqual(changed.utf8) }
            #expect(try ProjectFolderScope(f.url).read(file.id).sameVersion(as: file))
            // Capture after the actual debounced lexical scan has rendered
            // its display-only attributes, rather than before it begins.
            let manager = try #require(input.layoutManager)
            try await wait { manager.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil }
            let keyword = try #require(manager.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor)
            let expected = CodingSyntaxColor.Kind.keyword.accent(dark: scheme == .dark)
            let actual = try #require(keyword.usingColorSpace(.sRGB))
            #expect(abs(actual.redComponent - CGFloat(expected.red) / 255) < 0.005)
            #expect(abs(actual.greenComponent - CGFloat(expected.green) / 255) < 0.005)
            #expect(abs(actual.blueComponent - CGFloat(expected.blue) / 255) < 0.005)
            #expect(input.string.utf8.elementsEqual(changed.utf8))
            #expect(input.isEditable)
            let plainRange = (changed as NSString).range(of: "sample")
            let storage = try #require(input.textStorage)
            let normalInk = try #require(storage.attribute(.foregroundColor, at: plainRange.location, effectiveRange: nil) as? NSColor)
            let normal = try #require(normalInk.usingColorSpace(.sRGB))
            let normalByte = UInt8((normal.redComponent * 255).rounded())
            let normalAccent = WorkspaceCustomAccent(red: normalByte, green: normalByte, blue: normalByte)
            let backdrop = WorkspaceCustomAccent.referenceSurface(dark: scheme == .dark)
            #expect(normal.alphaComponent == 1 && normalAccent.contrast(with: backdrop) >= 4.5)
            #expect(expected.contrast(with: backdrop) >= 4.5)
            try await Task.sleep(nanoseconds: 50_000_000)
            hosted.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
            // Verify actual composite output as well as stored ink. The
            // fixed fixture's first line includes an ordinary identifier in
            // this region; a neighboring region contains only code canvas.
            // A ruler dirty-rect fill escaping its bounds used to wash out
            // both the source and toolbar despite correct stored RGB values.
            let rendered = try #require(NSBitmapImageRep(data: png))
            let foreground = try strongestInk(in: rendered, x: 100..<170, y: 44..<59,
                                               logicalWidth: Int(width), logicalHeight: Int(height), dark: scheme == .dark)
            let background = try strongestInk(in: rendered, x: 600..<610, y: 90..<100,
                                               logicalWidth: Int(width), logicalHeight: Int(height), dark: scheme != .dark)
            #expect(foreground.contrast(with: background) >= 7, "Rendered ordinary source ink should retain a margin over WCAG minimum")
            try png.write(to: output.appendingPathComponent("native-working-copy-" + (scheme == .dark ? "dark.png" : "light.png")))
        }
    }
    private func strongestInk(in bitmap: NSBitmapImageRep, x: Range<Int>, y: Range<Int>, logicalWidth: Int,
                              logicalHeight: Int, dark: Bool) throws -> WorkspaceCustomAccent {
        var strongest: (color: WorkspaceCustomAccent, brightness: Int)?
        let xStart = x.lowerBound * bitmap.pixelsWide / logicalWidth
        let xEnd = x.upperBound * bitmap.pixelsWide / logicalWidth
        let yStart = y.lowerBound * bitmap.pixelsHigh / logicalHeight
        let yEnd = y.upperBound * bitmap.pixelsHigh / logicalHeight
        for py in yStart..<yEnd {
            for px in xStart..<xEnd {
                guard let color = bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB), color.alphaComponent > 0.99 else { continue }
                func byte(_ value: CGFloat) -> UInt8 { UInt8((max(0, min(1, value)) * 255).rounded()) }
                let r = byte(color.redComponent), g = byte(color.greenComponent), b = byte(color.blueComponent)
                let brightness = Int(r) + Int(g) + Int(b)
                if let old = strongest, dark ? brightness <= old.brightness : brightness >= old.brightness { continue }
                strongest = (.init(red: r, green: g, blue: b), brightness)
            }
        }
        return try #require(strongest?.color)
    }
    private final class DraftBox: ObservableObject {
        @Published var value: String
        init(_ value: String) { self.value = value }
    }
    private func wait(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition(), "Native working copy did not settle", sourceLocation: sourceLocation)
    }
    private func editor(in view: NSView) -> CodingDraftTextView? {
        if let found = view as? CodingDraftTextView { return found }
        for child in view.subviews { if let found = editor(in: child) { return found } }
        return nil
    }
}
