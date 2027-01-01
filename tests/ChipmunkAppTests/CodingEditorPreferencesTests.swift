import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingEditorPreferencesTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func codePreferenceSearchAndSafeBounds() {
        #expect(SettingsSection.matches("syntax colors").contains(.codeWorkspace))
        #expect(SettingsSection.matches("line numbers").contains(.codeWorkspace))
        #expect(SettingsSection.matches("indent tab").contains(.codeWorkspace))
        #expect(Set(SettingsSection.groups.flatMap { $0.1 }).count == SettingsSection.allCases.count)
        #expect(CodingEditorPreferences.fontSize(Int.min) == 11 && CodingEditorPreferences.fontSize(Int.max) == 18)
        #expect(CodingEditorPreferences.fontSize(13) == 13 && CodingEditorPreferences.numberWidth(18) > CodingEditorPreferences.numberWidth(11))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualNativeFontAndGutterAndReaderPreferencesWithoutChangingDraftOrUndo() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(); defer { f.cleanup() }
        let original = "func value() -> Int {\r\n    return 42\r\n}\r\n"
        try f.write("Example.swift", original)
        let root = try ProjectFolderScope(f.url), file = try root.read("Example.swift")
        let preferencesName = "chipmunk-code-pref-layout-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: preferencesName))
        defer { preferences.removePersistentDomain(forName: preferencesName) }
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            preferences.set(13, forKey: CodingEditorPreferences.fontSizeKey)
            preferences.set(true, forKey: CodingEditorPreferences.lineNumbersKey)
            preferences.set(true, forKey: CodingSyntaxColor.storageKey)
            preferences.set(CodingDraftIndentStyle.four.rawValue, forKey: CodingEditorPreferences.indentKey)
            let draft = DraftBox(original)
            let view = HStack(spacing: 12) {
                CodingWorkingCopyEditor(text: Binding(get: { draft.value }, set: { draft.value = $0 }), original: file, enabled: true).frame(width: 394)
                CodingSourceLinesView(lines: CodingSourceSearch.lines(original), requestedLine: 2, sourcePath: file.id, sourceVersion: CodingSourceVersion(file), syntaxEnabled: true).frame(width: 394)
            }.frame(width: 800, height: 390).defaultAppStorage(preferences)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk).background(WorkspaceBackground()).environment(\.colorScheme, scheme)
            let hosted = NSHostingView(rootView: view)
            let window = frame(hosted, width: 800, height: 390, scheme: scheme)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await wait { editor(in: hosted)?.font?.pointSize == 13 && editor(in: hosted)?.enclosingScrollView?.rulersVisible == true }
            let input = try #require(editor(in: hosted)); let scroll = try #require(input.enclosingScrollView)
            let ruler = try #require(scroll.verticalRulerView)
            let lineEnd = (original as NSString).range(of: "    return 42")
            input.setSelectedRange(.init(location: NSMaxRange(lineEnd), length: 0))
            input.draftUndo.groupsByEvent = false; input.draftUndo.beginUndoGrouping(); input.insertNewline(nil); input.draftUndo.endUndoGrouping()
            let changed = original.replacingOccurrences(of: "    return 42\r\n", with: "    return 42\r\n    \r\n")
            try await wait { draft.value.utf8.elementsEqual(changed.utf8) }
            let originalSelection = input.selectedRange()
            try await Task.sleep(nanoseconds: 220_000_000)
            let before = try capture(hosted)
            preferences.set(18, forKey: CodingEditorPreferences.fontSizeKey)
            preferences.set(false, forKey: CodingEditorPreferences.lineNumbersKey)
            preferences.set(CodingDraftIndentStyle.two.rawValue, forKey: CodingEditorPreferences.indentKey)
            try await wait { input.font?.pointSize == 18 && !scroll.rulersVisible && input.indentStyle == .two }
            let manager = try #require(input.layoutManager)
            try await wait { manager.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil }
            preferences.set(false, forKey: CodingSyntaxColor.storageKey)
            try await wait { manager.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) == nil }
            #expect(scroll.verticalRulerView === ruler)
            #expect(input.selectedRange() == originalSelection && input.string.utf8.elementsEqual(changed.utf8) && input.draftUndo.canUndo)
            try await Task.sleep(nanoseconds: 180_000_000)
            let after = try capture(hosted)
            #expect(before != after)
            // The right pane is the independent read-only SourceLinesView;
            // prove its actual rendering changed separately from the editor.
            let beforeReader = try readerRegion(before), afterReader = try readerRegion(after)
            #expect(beforeReader != afterReader)
            let suffix = scheme == .dark ? "-dark.png" : "-light.png"
            try before.write(to: output.appendingPathComponent("code-pref-default" + suffix))
            try after.write(to: output.appendingPathComponent("code-pref-large-no-gutter" + suffix))
            input.draftUndo.undo(); try await wait { draft.value.utf8.elementsEqual(original.utf8) }
            #expect(input.draftUndo.canRedo)
            input.draftUndo.redo(); try await wait { draft.value.utf8.elementsEqual(changed.utf8) }
            #expect(try root.read(file.id).sameVersion(as: file))
            preferences.set(true, forKey: CodingEditorPreferences.lineNumbersKey)
            try await wait { scroll.rulersVisible && scroll.verticalRulerView === ruler }

            let settings = NSHostingView(rootView: ScrollView { CodingWorkspaceSettings().padding(16) }.frame(width: 480, height: 720)
                .defaultAppStorage(preferences).environment(\.workspaceTheme, WorkspaceTheme.chipmunk).background(WorkspaceBackground()).environment(\.colorScheme, scheme))
            let settingsWindow = frame(settings, width: 480, height: 720, scheme: scheme)
            defer { settingsWindow.orderOut(nil); Self.retainedWindows.append(settingsWindow) }
            try await Task.sleep(nanoseconds: 180_000_000)
            try capture(settings).write(to: output.appendingPathComponent("code-preferences-settings" + suffix))
        }
    }

    private final class DraftBox: ObservableObject {
        @Published var value: String
        init(_ value: String) { self.value = value }
    }
    private func wait(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 { if condition() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(condition(), "Native code display preference did not settle", sourceLocation: sourceLocation)
    }
    private func frame(_ view: NSView, width: CGFloat, height: CGFloat, scheme: ColorScheme) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = view; window.orderBack(nil); return window
    }
    private func capture(_ hosted: NSView) throws -> Data {
        hosted.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
        hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(data.count > 5_000); return data
    }
    private func readerRegion(_ png: Data) throws -> Data {
        let decoded = try #require(NSBitmapImageRep(data: png))
        let image = try #require(decoded.cgImage)
        let scaleX = CGFloat(image.width) / 800, scaleY = CGFloat(image.height) / 390
        let crop = CGRect(x: 420 * scaleX, y: 0, width: 350 * scaleX, height: 200 * scaleY).integral
        let region = try #require(image.cropping(to: crop))
        return try #require(NSBitmapImageRep(cgImage: region).representation(using: .png, properties: [:]))
    }
    private func editor(in view: NSView) -> CodingDraftTextView? {
        if let found = view as? CodingDraftTextView { return found }
        for child in view.subviews { if let found = editor(in: child) { return found } }
        return nil
    }
}
