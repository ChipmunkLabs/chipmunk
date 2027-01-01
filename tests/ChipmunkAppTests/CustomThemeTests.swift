import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CustomThemeTests {
    @Test func builtInThemeStringsAndCustomRGBRoundTrip() throws {
        for legacy in ["Chipmunk", "Claude", "ChatGPT", "Cursor"] {
            let theme = try #require(WorkspaceTheme(rawValue: legacy))
            #expect(theme.rawValue == legacy)
            #expect(theme.customAccent == nil)
        }
        let custom = try #require(WorkspaceTheme(rawValue: "Custom:#26a0ff"))
        #expect(custom.rawValue == "Custom:#26A0FF")
        #expect(custom.customAccent?.red == 38)
        #expect(custom.customAccent?.green == 160)
        #expect(custom.customAccent?.blue == 255)
        #expect(WorkspaceTheme(rawValue: custom.rawValue) == custom)
        for invalid in ["Custom", "Custom:#123", "Custom:#12345678", "Custom:#00GG00", "Custom:#-00000", "Custom:abcdef", "Other"] {
            #expect(WorkspaceTheme(rawValue: invalid) == nil)
        }
        let picked = try #require(WorkspaceCustomAccent(color: Color(red: 1, green: 0, blue: 0)))
        #expect(picked.rawValue == "#FF0000")
        #expect(SettingsSection.matches("custom hex").contains(.appearance))
    }

    @Test func adaptedAccentAndOnAccentTextStayReadable() {
        let samples: [UInt8] = [0, 64, 128, 192, 255]
        let black = WorkspaceCustomAccent(red: 0, green: 0, blue: 0)
        let white = WorkspaceCustomAccent(red: 255, green: 255, blue: 255)
        for red in samples {
            for green in samples {
                for blue in samples {
                    let original = WorkspaceCustomAccent(red: red, green: green, blue: blue)
                    for dark in [false, true] {
                        let displayed = original.readable(dark: dark)
                        #expect(displayed.contrast(with: .referenceSurface(dark: dark)) >= 4.5)
                        #expect(displayed.contrast(with: displayed.prefersDarkInk ? black : white) >= 4.5)
                        if original.contrast(with: .referenceSurface(dark: dark)) >= 4.5 {
                            #expect(displayed == original)
                        }
                    }
                    #expect(WorkspaceCustomAccent(rawValue: original.rawValue) == original)
                }
            }
        }
    }

    @Test func appStoragePreservesLegacySelectionAndRememberedAccentInIsolatedSuites() throws {
        let firstName = "chipmunk-theme-test-" + UUID().uuidString
        let secondName = "chipmunk-temporary-theme-test-" + UUID().uuidString
        let first = try #require(UserDefaults(suiteName: firstName))
        let second = try #require(UserDefaults(suiteName: secondName))
        defer {
            first.removePersistentDomain(forName: firstName)
            second.removePersistentDomain(forName: secondName)
        }
        first.set("Cursor", forKey: "accentTheme")
        let current = AppStorage(wrappedValue: WorkspaceTheme.chipmunk, "accentTheme", store: first)
        let remembered = AppStorage(wrappedValue: WorkspaceCustomAccent.initial.rawValue, WorkspaceCustomAccent.storageKey, store: first)
        #expect(current.wrappedValue == .cursor)
        let accent = WorkspaceCustomAccent(red: 250, green: 224, blue: 19)
        current.wrappedValue = .custom(accent)
        remembered.wrappedValue = accent.rawValue
        #expect(first.string(forKey: "accentTheme") == "Custom:#FAE013")
        let reopened = AppStorage(wrappedValue: WorkspaceTheme.chipmunk, "accentTheme", store: first)
        #expect(reopened.wrappedValue == .custom(accent))
        current.wrappedValue = .chipmunk
        #expect(remembered.wrappedValue == accent.rawValue)
        #expect(first.string(forKey: WorkspaceCustomAccent.storageKey) == accent.rawValue)
        let isolated = AppStorage(wrappedValue: WorkspaceTheme.chipmunk, "accentTheme", store: second)
        #expect(isolated.wrappedValue == .chipmunk)
        #expect(second.string(forKey: WorkspaceCustomAccent.storageKey) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_SETTINGS_LAYOUT"] == "1"))
    func renderCustomAccentControlsAndLiveButtonPreview() async throws {
        let suite = "chipmunk-theme-layout-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        for scheme in [ColorScheme.dark, .light] {
            let content = CustomThemePreview()
                .defaultAppStorage(preferences)
                .environment(\.colorScheme, scheme)
                .frame(width: 470, height: 390)
                .background(WorkspaceBackground().environment(\.colorScheme, scheme))
            let hosted = NSHostingView(rootView: content)
            hosted.frame = NSRect(x: 0, y: 0, width: 470, height: 390)
            hosted.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: path.appendingPathComponent("settings-custom-accent-\(scheme == .dark ? "dark" : "light").png"))
        }
    }
}

private struct CustomThemePreview: View {
    @State private var theme = WorkspaceTheme.custom(.init(red: 250, green: 224, blue: 19))
    @State private var label = "Focused field"

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Custom accent").font(.headline)
            CustomAccentSettings(theme: $theme)
            TextField("Preview", text: $label).workspaceField(focused: true)
            Button("Primary action") {}.buttonStyle(ActionStyle(.primary))
        }
        .padding(16)
        .environment(\.workspaceTheme, theme)
        .tint(theme.tint)
    }
}
