import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ThemePassportTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func versionedDataOnlyRoundTripAndStrictValidation() throws {
        let palette = try ThemePassport(name: "  Forest night  ", accent: .init(red: 40, green: 112, blue: 96))
        #expect(palette.name == "Forest night")
        #expect(palette.exportName == "Forest night.chiptheme")
        let data = try palette.encoded()
        #expect(try ThemePassport.decode(data) == palette)
        let decoded = try JSONSerialization.jsonObject(with: data)
        let fields = try #require(decoded as? [String: Any])
        #expect(Set(fields.keys) == ["format", "version", "name", "accent"])
        #expect(fields["accent"] as? String == "#287060")
        let lower = Data(##"{"format":"chipmunk-accent-theme","version":1,"name":"Blue","accent":"#0a0b0c"}"##.utf8)
        #expect(try ThemePassport.decode(lower).accent.rawValue == "#0A0B0C")
        for json in [
            ##"{"format":"chipmunk-accent-theme","version":true,"name":"Blue","accent":"#000000"}"##,
            ##"{"format":"chipmunk-accent-theme","version":2,"name":"Blue","accent":"#000000"}"##,
            ##"{"format":"wrong-format","version":1,"name":"Blue","accent":"#000000"}"##,
            ##"{"format":"chipmunk-accent-theme","version":1,"name":"Blue","accent":"#00000000"}"##,
            ##"{"format":"chipmunk-accent-theme","version":1,"name":"Blue","accent":["#000000"]}"##,
            ##"{"format":"chipmunk-accent-theme","version":1,"name":"Blue","accent":"#000000","command":"launch"}"##,
            ##"{"format":"chipmunk-accent-theme","version":1,"name":"Blue","accent":"#000000","url":"https://example.invalid"}"##,
            ##"{"format":"chipmunk-accent-theme","version":1,"name":"Blue","accent":"#000000","appearance":"Dark"}"##
        ] {
            #expect(throws: ThemePassport.Issue.format) { try ThemePassport.decode(Data(json.utf8)) }
        }
        #expect(throws: ThemePassport.Issue.format) {
            try ThemePassport(name: "line\nbreak", accent: .initial)
        }
        #expect(throws: ThemePassport.Issue.format) {
            try ThemePassport(name: String(repeating: "x", count: 81), accent: .initial)
        }
        #expect(throws: ThemePassport.Issue.size) {
            try ThemePassport.decode(Data(repeating: 32, count: ThemePassport.maximum + 1))
        }
    }

    @Test func localFileReadRejectsLinksWrongExtensionAndOversizedFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let nested = dir.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent("Saved.chiptheme")
        let palette = try ThemePassport(name: "Test theme", accent: .init(red: 250, green: 224, blue: 19))
        try palette.write(to: file)
        #expect(try ThemePassport.read(file) == palette)
        let leafLink = dir.appendingPathComponent("Leaf.chiptheme")
        try FileManager.default.createSymbolicLink(at: leafLink, withDestinationURL: file)
        #expect(throws: ThemePassport.Issue.file) { try ThemePassport.read(leafLink) }
        let ancestorLink = dir.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: ancestorLink, withDestinationURL: nested)
        #expect(throws: ThemePassport.Issue.file) { try ThemePassport.read(ancestorLink.appendingPathComponent("Saved.chiptheme")) }
        let wrong = dir.appendingPathComponent("Wrong.json")
        try palette.encoded().write(to: wrong)
        #expect(throws: ThemePassport.Issue.file) { try ThemePassport.read(wrong) }
        #expect(throws: ThemePassport.Issue.file) { try palette.write(to: wrong) }
        let directory = dir.appendingPathComponent("Directory.chiptheme", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(throws: ThemePassport.Issue.file) { try ThemePassport.read(directory) }
        let large = dir.appendingPathComponent("Large.chiptheme")
        try Data(repeating: 32, count: ThemePassport.maximum + 1).write(to: large)
        #expect(throws: ThemePassport.Issue.size) { try ThemePassport.read(large) }
    }

    @Test func explicitPreviewDoesNotApplyUntilApprovedAndRejectsStaleAppearance() throws {
        let old = ThemeExchangeBaseline(theme: .cursor, remembered: "#001122", name: "Previous")
        let accent = WorkspaceCustomAccent(red: 240, green: 232, blue: 196)
        let palette = try ThemePassport(name: "Sand", accent: accent)
        let review = ThemeImportReview(passport: palette, baseline: old)
        #expect(old.theme == .cursor && old.remembered == "#001122" && old.name == "Previous")
        let changed = ThemeExchangeBaseline(theme: .claude, remembered: old.remembered, name: old.name)
        #expect(throws: ThemePassport.Issue.changed) { try review.applied(to: changed) }
        let newerName = ThemeExchangeBaseline(theme: old.theme, remembered: old.remembered, name: "Different")
        #expect(throws: ThemePassport.Issue.changed) { try review.applied(to: newerName) }
        let approved = try review.applied(to: old)
        #expect(approved.theme == .custom(accent) && approved.remembered == accent.rawValue && approved.name == "Sand")
        let suite = "chipmunk-theme-passport-test-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let active = AppStorage(wrappedValue: WorkspaceTheme.chipmunk, "accentTheme", store: prefs)
        let saved = AppStorage(wrappedValue: WorkspaceCustomAccent.initial.rawValue, WorkspaceCustomAccent.storageKey, store: prefs)
        let name = AppStorage(wrappedValue: ThemePassport.defaultName, WorkspaceCustomAccent.storageNameKey, store: prefs)
        active.wrappedValue = approved.theme
        saved.wrappedValue = approved.remembered
        name.wrappedValue = approved.name
        #expect(prefs.string(forKey: "accentTheme") == "Custom:" + accent.rawValue)
        #expect(prefs.string(forKey: WorkspaceCustomAccent.storageNameKey) == "Sand")
        for dark in [true, false] {
            let displayed = accent.readable(dark: dark)
            #expect(displayed.contrast(with: .referenceSurface(dark: dark)) >= 4.5)
            #expect(displayed.contrast(with: displayed.prefersDarkInk
                    ? .init(red: 0, green: 0, blue: 0) : .init(red: 255, green: 255, blue: 255)) >= 4.5)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_DESKTOP_REFINEMENT_LAYOUT"] == "1"))
    func nativeImportReviewLightAndDark() async throws {
        let palette = try ThemePassport(name: "Golden dusk", accent: .init(red: 250, green: 224, blue: 19))
        let baseline = ThemeExchangeBaseline(theme: .chipmunk, remembered: WorkspaceCustomAccent.initial.rawValue, name: ThemePassport.defaultName)
        let review = ThemeImportReview(passport: palette, baseline: baseline)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/desktop-refinement-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: ThemeImportSheet(review: review, apply: { _ in })
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .tint(WorkspaceTheme.chipmunk.tint)
                .background(WorkspaceBackground())
                .environment(\.colorScheme, scheme))
            let size = host.fittingSize
            #expect(size.width >= 470 && size.height > 300 && size.height < 650)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: size.width, height: size.height),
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
            try png.write(to: output.appendingPathComponent("theme-import-\(scheme == .dark ? "dark" : "light").png"))
            let corner = try #require(bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
            #expect(corner.alphaComponent > 0.95)
            #expect(scheme == .light ? corner.redComponent > 0.85 : corner.redComponent < 0.3)
        }
    }
}
