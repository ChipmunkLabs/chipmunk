import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct LibraryBackupTests {
    @Test func portableRoundTripRestoresIndependentDataWithNoActiveGrants() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { fixture.cleanup(); prefs.removePersistentDomain(forName: suite) }
        let m = fixture.model
        let created = m.projects.create("Notes", folder: .local(path: "/not-portable"))
        let project = try #require(created)
        await m.newSession(in: project)
        m.draftPrompt = "portable question"
        m.sendDraft()
        try await fixture.finish()
        let prior = try #require(m.current)
        m.history.pin(prior.id)
        m.draftPrompt = "another draft"
        _ = m.artifacts.create(title: "Planning", body: "work in progress")
        let task = ScheduledPrompt(title: "Check", prompt: "Summarize", modelID: "second",
                                   endpoint: "http://localhost:1234/v1", start: Date().addingTimeInterval(3600))
        #expect(m.schedule.save(task))
        let original = try await m.librarySnapshot()
        let url = fixture.directory.appendingPathComponent("copy.chipbackup")
        try await original.write(to: url)
        let saved = try await LibraryBackup.read(url)
        let base = fixture.directory.appendingPathComponent("Restored")
        let storage = LibraryLocations(base: base, preferences: prefs)
        try await storage.restore(saved)
        #expect(storage.active == nil && storage.next != nil)
        let clean = LibraryLocations(base: base, preferences: prefs)
        let restored = clean.makeModel(autoLoad: false)
        await restored.loadAll()
        #expect(restored.current?.id == prior.id && restored.current?.messages.count == 2)
        #expect(restored.history.index.pins.contains(prior.id))
        #expect(restored.draftPrompt == "another draft")
        #expect(restored.projects.project(for: prior.id)?.id == project)
        #expect(restored.projects.folder(for: prior.id) == nil)
        #expect(restored.schedule.tasks.first?.paused == true)
        #expect(restored.artifacts.items.first?.body == "work in progress")
        #expect(restored.endpoint == nil && !restored.hasAPIKey)
        #expect(restored.miniChips.members.map(\.name) == m.miniChips.members.map(\.name))
        #expect(m.schedule.tasks.first?.paused == false)
        #expect(m.projects.folder(for: prior.id) != nil)
        clean.select(nil)
        #expect(LibraryLocations(base: base, preferences: prefs).directory == base)
    }

    @Test func refuseCorruptionBadIdentitiesAndAccidentalOverwrite() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        await f.model.newSession()
        var backup = try await f.model.librarySnapshot()
        let url = f.directory.appendingPathComponent("archive")
        try await backup.write(to: url)
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: url)
        await #expect(throws: LibraryBackup.Issue.format) { _ = try await LibraryBackup.read(url) }
        let id = UUID()
        let parent = f.directory.appendingPathComponent("stages")
        backup.sessions[0].id = "../escape"
        await #expect(throws: (any Error).self) { try await backup.install(in: parent, id: id) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        backup.sessions[0].id = "okay"
        try await backup.install(in: parent, id: id)
        await #expect(throws: LibraryBackup.Issue.destination) { try await backup.install(in: parent, id: id) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).count == 1)
    }

    @Test func temporaryLaunchHasNoPriorDataAndCannotSaveCredentials() async throws {
        let first = LibraryLocations.temporary()
        let second = LibraryLocations.temporary()
        #expect(first.isTemporary && second.isTemporary && first.base != second.base)
        let notice = ChatStorageNotice(first)
        #expect(notice.help == "Temporary library on this Mac")
        #expect(notice.message.contains("normal quit") && notice.message.contains("project folders stay on disk"))
        let a = first.makeModel(autoLoad: false)
        let b = second.makeModel(autoLoad: false)
        #expect(a.endpoint == nil && b.endpoint == nil)
        first.preferences.set("sample", forKey: "appearance")
        #expect(second.preferences.string(forKey: "appearance") != "sample")
        await a.newSession()
        a.draftPrompt = "private draft"
        a.history.flush()
        _ = a.artifacts.create(title: "private", body: "scratch")
        await b.loadAll()
        #expect(b.current == nil && b.sessions.isEmpty && b.artifacts.items.isEmpty)
        #expect(b.draftPrompt.isEmpty && !a.plugins.canRemember)
        await a.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/v1"), apiKey: "fake", saveIn: first.base)
        #expect(a.endpoint == nil && !a.hasAPIKey)
        let backup = try await a.librarySnapshot()
        await #expect(throws: LibraryBackup.Issue.destination) { try await second.restore(backup) }
    }

    @Test func resetOnlyTouchesTheActiveLibraryAndSharedSettings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); prefs.removePersistentDomain(forName: suite) }
        let original = LibraryLocations(base: root, preferences: prefs)
        let a = original.makeModel(autoLoad: false)
        let created = a.projects.create("A project")
        let project = try #require(created)
        await a.newSession(in: project)
        let id = try #require(a.current?.id)
        _ = a.artifacts.create(title: "Kept", body: "Keep me")
        let backup = try await a.librarySnapshot()
        try await original.restore(backup)
        let restored = LibraryLocations(base: root, preferences: prefs)
        let b = restored.makeModel(autoLoad: false)
        let notice = ChatStorageNotice(b.libraries)
        #expect(notice.help == (restored.directory.appendingPathComponent("sessions").path as NSString).abbreviatingWithTildeInPath)
        #expect(notice.help != ChatStorageNotice(original).help)
        await b.loadAll()
        #expect(b.current?.id == id && b.artifacts.items.count == 1)
        prefs.set("Dark", forKey: "appearance")
        prefs.set("plugins,code", forKey: SidebarPins.key)
        try await b.fullReset()
        #expect(b.current == nil && b.sessions.isEmpty && b.artifacts.items.isEmpty && b.projects.folders.isEmpty)
        #expect(prefs.string(forKey: "appearance") == nil)
        #expect(prefs.object(forKey: SidebarPins.key) == nil)
        #expect(restored.profiles.count == 1)
        restored.select(nil)
        #expect(LibraryLocations(base: root, preferences: prefs).directory == original.directory)
        let after = try await a.librarySnapshot()
        #expect(after.projects.folders.count == 1 && after.artifacts.first?.body == "Keep me")
        #expect(after.sessions.first?.id == id)
    }

    @Test func partialRestoreAndDamagedProjectPolicyBlockStartupWithoutRewritingData() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { f.cleanup(); prefs.removePersistentDomain(forName: suite) }
        let base = f.directory.appendingPathComponent("Primary")
        let storage = LibraryLocations(base: base, preferences: prefs)
        try await storage.restore(f.model.librarySnapshot())
        let restored = LibraryLocations(base: base, preferences: prefs)
        let fm = FileManager.default
        for name in ["Workspace", "sessions", "MiniChips"] {
            let folder = restored.directory.appendingPathComponent(name)
            let moved = base.appendingPathComponent("moved")
            try fm.moveItem(at: folder, to: moved)
            let launch = LibraryLaunch(restored, autoLoad: false)
            #expect(launch.issue == .missing && launch.model == nil)
            #expect(!fm.fileExists(atPath: folder.path))
            try fm.moveItem(at: moved, to: folder)
        }
        let damaged = Data([0xFF])
        prefs.set(damaged, forKey: restored.projectsKey)
        let blocked = LibraryLaunch(restored, autoLoad: false)
        #expect(blocked.issue == .projects && blocked.model == nil)
        #expect(prefs.data(forKey: restored.projectsKey) == damaged)
        restored.select(nil)
        let original = LibraryLaunch(LibraryLocations(base: base, preferences: prefs), autoLoad: false)
        #expect(original.model != nil && original.issue == nil)
    }

    @Test func orphanedProjectMembershipBlocksLaunchRestoreAndExportWithoutChangingStoredBytes() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { f.cleanup(); prefs.removePersistentDomain(forName: suite) }
        await f.model.newSession()
        let id = try #require(f.model.current?.id)
        var backup = try await f.model.librarySnapshot()
        let file = f.directory.appendingPathComponent("validated.chipbackup")
        try await backup.write(to: file)
        let originalBytes = try Data(contentsOf: file)
        let base = f.directory.appendingPathComponent("Primary")
        let storage = LibraryLocations(base: base, preferences: prefs)
        try await storage.restore(backup)
        let previous = try #require(storage.next)
        let corrupt = try ProjectMembershipFixture.orphaned(id)
        backup.projects = try PropertyListDecoder().decode(ChatProjects.self, from: corrupt)
        #expect(throws: LibraryBackup.Issue.format) { try backup.validate() }
        await #expect(throws: LibraryBackup.Issue.format) { try await backup.write(to: file) }
        #expect(try Data(contentsOf: file) == originalBytes)
        await #expect(throws: LibraryBackup.Issue.format) { try await storage.restore(backup) }
        #expect(storage.next == previous && storage.profiles.count == 1)
        let restored = LibraryLocations(base: base, preferences: prefs)
        prefs.set(corrupt, forKey: restored.projectsKey)
        let blocked = LibraryLaunch(restored, autoLoad: false)
        #expect(blocked.issue == .projects && blocked.model == nil)
        #expect(prefs.data(forKey: restored.projectsKey) == corrupt)
        #expect(storage.next == previous)
    }

    @Test func failedRestoreAndInvalidExportLeavePreviousSelectionAndBytesUntouched() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { f.cleanup(); prefs.removePersistentDomain(forName: suite) }
        let base = f.directory.appendingPathComponent("Primary")
        let storage = LibraryLocations(base: base, preferences: prefs)
        let file = f.directory.appendingPathComponent("copy.chipbackup")
        await f.model.newSession()
        var backup = try await f.model.librarySnapshot()
        try await backup.write(to: file)
        try await storage.restore(backup)
        let selected = try #require(storage.next)
        let parent = base.appendingPathComponent("Libraries")
        backup.sessions[0].id = "../invalid"
        await #expect(throws: (any Error).self) { try await storage.restore(backup) }
        #expect(!storage.restoring && storage.next == selected && storage.profiles.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == [selected.uuidString])
        #expect(LibraryLocations(base: base, preferences: prefs).active == selected)
        backup.version = 99
        await #expect(throws: LibraryBackup.Issue.format) { try await backup.write(to: file) }
        let recovered = try await LibraryBackup.read(file)
        #expect(recovered.sessions.first?.id == f.model.current?.id)
        let link = f.directory.appendingPathComponent("shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: parent)
        for directory in [base, parent, link] {
            #expect(throws: LibraryBackup.Issue.destination) {
                try storage.checkDestination(directory.appendingPathComponent("new.chipbackup"))
            }
        }
        try storage.checkDestination(file)
    }

    @Test func simultaneousRestoreRequestsCannotLoseAPublishedLibrary() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { f.cleanup(); prefs.removePersistentDomain(forName: suite) }
        let base = f.directory.appendingPathComponent("Primary")
        let storage = LibraryLocations(base: base, preferences: prefs)
        let backup = try await f.model.librarySnapshot()
        let requests = (0..<2).map { _ in
            Task { @MainActor in
                do { try await storage.restore(backup); return true }
                catch LibraryBackup.Issue.busy { return false }
            }
        }
        var successes = 0
        for request in requests where try await request.value { successes += 1 }
        let reopened = LibraryLocations(base: base, preferences: prefs)
        let parent = base.appendingPathComponent("Libraries")
        let published = try FileManager.default.contentsOfDirectory(atPath: parent.path)
        #expect(successes > 0 && reopened.profiles.count == successes)
        #expect(Set(published) == Set(reopened.profiles.map { $0.id.uuidString }))
        #expect(reopened.active == storage.next)
    }
}
