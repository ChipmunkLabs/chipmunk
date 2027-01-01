import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct WorkspaceSettingsTests {
    @Test func searchFindsSpecificRealSettings() {
        #expect(SettingsSection.matches("  ").count == SettingsSection.allCases.count)
        #expect(SettingsSection.matches("send shortcut").contains(.general))
        #expect(SettingsSection.matches("apple intelligence").contains(.api))
        #expect(SettingsSection.matches("disk cleanup").contains(.storage))
        #expect(SettingsSection.matches("daily cap").contains(.usage))
        #expect(SettingsSection.matches("sidebar reorder") == [.sidebar])
        #expect(SettingsSection.matches("paired grant").contains(.privacy))
        #expect(SettingsSection.matches("imaginary impossible setting").isEmpty)
        #expect(Set(SettingsSection.groups.flatMap { $0.1 }).count == SettingsSection.allCases.count)
    }

    @Test func explicitModelSettingsNavigateAndReturnToOrigin() async {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let router = WorkspaceRouter()
        router.open(.chip, model: fixture.model)
        router.perform(.models, model: fixture.model)
        #expect(router.page == .settings && router.settingsOrigin == .chip && router.settingsSection == .api)
        let request = router.settingsRequest
        router.perform(.models, model: fixture.model)
        #expect(router.settingsRequest == request + 1)
        router.back(in: fixture.model)
        #expect(router.page == .chip)
        router.open(.stats, model: fixture.model)
        router.open(.settings, model: fixture.model)
        #expect(router.settingsSection == .usage)
        router.back(in: fixture.model)
        router.open(.code, model: fixture.model)
        router.open(.settings, model: fixture.model)
        #expect(router.settingsOrigin == .code && router.settingsSection == .codeWorkspace)
        router.back(in: fixture.model)
        #expect(router.page == .code)
    }

    @Test func returnSelectionAndSendPreferenceAreIndependent() {
        #expect(ComposerSendShortcut.returnKey.acceptsReturn(hasSuggestions: false))
        #expect(!ComposerSendShortcut.commandReturn.acceptsReturn(hasSuggestions: false))
        #expect(ComposerSendShortcut.commandReturn.acceptsReturn(hasSuggestions: true))
        #expect(ComposerSendShortcut.returnKey.acceptsReturn(hasSuggestions: true))
        #expect(ComposerSendShortcut.commandReturn.help.contains("⌘Return"))
    }

    @Test func interactionPreferencesPersistAcrossLaunchAndConfirmedResetRestoresDefaults() async throws {
        let suite = "chipmunk-settings-test-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { preferences.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let locations = LibraryLocations(base: root, preferences: preferences)
        let savedChat: String
        do {
            let one = locations.makeModel(autoLoad: false)
            #expect(one.composerSendShortcut == .returnKey && one.chatStartup == .continueLast && one.followsLiveReply)
            #expect(one.replyStyle == .balanced)
            await one.newSession()
            savedChat = try #require(one.current?.id)
            one.draftPrompt = "saved draft"
            one.history.flush()
            one.composerSendShortcut = .commandReturn
            one.replyStyle = .concise
            one.chatStartup = .newChat
            one.followsLiveReply = false
            preferences.set(false, forKey: CodingSyntaxColor.storageKey)
            preferences.set(CodingDraftIndentStyle.tab.rawValue, forKey: CodingEditorPreferences.indentKey)
            preferences.set(18, forKey: CodingEditorPreferences.fontSizeKey)
            preferences.set(false, forKey: CodingEditorPreferences.lineNumbersKey)
        }
        // Real application launches have one writer. Dispose the previous
        // model before opening the same schedule archive again.
        do {
            let two = locations.makeModel(autoLoad: false)
            await two.loadAll()
            #expect(two.current == nil && two.sessions.contains { $0.id == savedChat })
            #expect(two.history.index.drafts[savedChat] == "saved draft")
            #expect(two.composerSendShortcut == .commandReturn && two.replyStyle == .concise)
            #expect(two.chatStartup == .newChat && !two.followsLiveReply)
            #expect(!preferences.bool(forKey: CodingSyntaxColor.storageKey))
            #expect(preferences.string(forKey: CodingEditorPreferences.indentKey) == CodingDraftIndentStyle.tab.rawValue)
            #expect(preferences.integer(forKey: CodingEditorPreferences.fontSizeKey) == 18)
            #expect(!preferences.bool(forKey: CodingEditorPreferences.lineNumbersKey))
            two.chatStartup = .continueLast
        }
        let three = locations.makeModel(autoLoad: false)
        await three.loadAll()
        #expect(three.current?.id == savedChat && three.draftPrompt == "saved draft")
        try await three.fullReset()
        #expect(three.composerSendShortcut == .returnKey && three.replyStyle == .balanced)
        #expect(three.chatStartup == .continueLast && three.followsLiveReply)
        for key in [ComposerSendShortcut.key, ChatStartup.key, ChatBehaviorDefaults.followKey, ChatBehaviorDefaults.replyStyleKey,
                    CodingSyntaxColor.storageKey, CodingEditorPreferences.indentKey, CodingEditorPreferences.fontSizeKey, CodingEditorPreferences.lineNumbersKey] {
            #expect(preferences.object(forKey: key) == nil)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_SETTINGS_LAYOUT"] == "1"))
    func nativeSettingsRendersAtUsualAndSmallWidth() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.dark, .light] {
            for width in [560, 960] {
                let content = WorkspaceSettings(model: fixture.model, appearance: .constant(.system), theme: .constant(.chipmunk),
                                                automatic: .constant(false), manual: .constant(.original), back: {})
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme)
                let hosted = NSHostingView(rootView: content)
                hosted.frame = NSRect(x: 0, y: 0, width: CGFloat(width), height: 740)
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: output.appendingPathComponent("settings-general-\(width)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_SETTINGS_LAYOUT"] == "1"))
    func fullUnconfiguredWelcomeRendersWithoutCompressingSetup() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        await fixture.model.applyEndpoint(nil)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for size in [(800, 550), (1120, 760)] {
            let view = ContentView(viewModel: fixture.model, page: .chat, open: { _ in }, newChat: { _ in }) { EmptyView() }
                .background(WorkspaceBackground()).environment(\.colorScheme, .dark)
            let hosted = NSHostingView(rootView: view)
            hosted.frame = NSRect(x: 0, y: 0, width: CGFloat(size.0), height: CGFloat(size.1))
            hosted.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("welcome-complete-\(size.0)-dark.png"))
        }
    }

}
