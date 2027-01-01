import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ReleaseRehearsalTests {
    @Test func offlineWarningRecoversWithoutMakingARequest() {
        let connection = ServiceConnectivity(observe: false)
        #expect(!connection.offline)
        connection.update(.unsatisfied)
        #expect(connection.offline)
        connection.update(.requiresConnection)
        #expect(!connection.offline)
        connection.update(.unsatisfied)
        connection.update(.satisfied)
        #expect(!connection.offline)
    }

    @Test func helpCoversShortcutsAndFiltersText() {
        let destinations = WorkspaceGuide.destinations
        #expect(destinations.count == 9 && Set(destinations).count == destinations.count)
        let topics = WorkspaceGuide.topics
        #expect(Set(topics.map(\.id)).count == topics.count)
        #expect(Set(destinations).isSubset(of: Set(topics.map(\.id))))
        #expect(WorkspaceGuide.matches("  gItHuB ").map(\.id).contains(.review))
        #expect(WorkspaceGuide.matches("voice").map(\.id).contains(.scratch))
        #expect(WorkspaceGuide.matches("   ").count == topics.count)
        #expect(WorkspaceGuide.matches("not-a-valid-topic").isEmpty)
    }

    @Test(arguments: ["Review requested", "Shared for review", "Started"])
    func pendingActionsCannotSurviveRelaunch(_ status: String) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let disk = WorkspaceArchive(directory: base, filename: "activity.json")
        let id = UUID()
        try disk.save([ProjectActions.Event(requestID: id, label: status, detail: "Fixture")])
        for _ in 0..<2 {
            let actions = ProjectActions(directory: base)
            #expect(!actions.busy && !actions.waiting && actions.pending == nil)
            #expect(actions.events.count == 2 && actions.events.first?.requestID == id)
            #expect(actions.events.first?.label == (status == "Started" ? "Interrupted" : "Expired"))
        }
        let url = base.appendingPathComponent("activity.json")
        let damaged = Data("not JSON".utf8)
        try damaged.write(to: url)
        let damagedActions = ProjectActions(directory: base)
        #expect(damagedActions.issue != nil)
        #expect(try Data(contentsOf: url) == damaged)
        try damagedActions.clearHistory()
        #expect(!FileManager.default.fileExists(atPath: url.path) && damagedActions.issue == nil)
    }

    @Test func competingProcessCannotRecoverLiveDataAndLeaseIsReusable() throws {
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: base) }
        do {
            let first = LibraryLaunch(LibraryLocations(base: base, preferences: prefs), autoLoad: false)
            try #require(first.model != nil && first.issue == nil)
            let blocked = LibraryLaunch(LibraryLocations(base: base, preferences: prefs), autoLoad: false)
            #expect(blocked.issue == .inUse && blocked.model == nil)
            #expect(first.model?.schedule.loadFailed == false)
        }
        let next = LibraryLaunch(LibraryLocations(base: base, preferences: prefs), autoLoad: false)
        #expect(next.issue == nil && next.model?.schedule.loadFailed == false)
    }

    @Test func lostLibraryNeverOpensOriginalOrCreatesAnEmptyReplacement() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { f.cleanup(); prefs.removePersistentDomain(forName: suite) }
        let base = f.directory.appendingPathComponent("Primary")
        let storage = LibraryLocations(base: base, preferences: prefs)
        try await storage.restore(f.model.librarySnapshot())
        let missing = LibraryLocations(base: base, preferences: prefs)
        try #require(missing.active != nil)
        let moved = base.appendingPathComponent("Saved")
        try FileManager.default.moveItem(at: missing.directory, to: moved)
        let blocked = LibraryLaunch(missing, autoLoad: false)
        #expect(blocked.issue == .missing && blocked.model == nil)
        #expect(!FileManager.default.fileExists(atPath: missing.directory.path))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("Workspace").path))
        try FileManager.default.createSymbolicLink(at: missing.directory, withDestinationURL: moved)
        #expect(LibraryLaunch(missing, autoLoad: false).issue == .missing)
        try FileManager.default.removeItem(at: missing.directory)
        try FileManager.default.moveItem(at: moved, to: missing.directory)
        #expect(LibraryLaunch(missing, autoLoad: false).model != nil)
    }

    @Test func unsafeDirectoriesAndUnreadableSelectionsNeverOpenAWorkspace() throws {
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: base) }
        func launch() -> LibraryLaunch {
            LibraryLaunch(LibraryLocations(base: base, preferences: prefs), autoLoad: false)
        }
        prefs.set(Data([0x01]), forKey: "libraries.v1")
        #expect(launch().issue == .index)
        prefs.removeObject(forKey: "libraries.v1")
        prefs.set("unknown", forKey: "nextLibrary.v1")
        #expect(launch().issue == .missing)
        prefs.removeObject(forKey: "nextLibrary.v1")
        let target = base.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for folder in ["sessions", "MiniChips", "Workspace"] {
            let link = base.appendingPathComponent(folder)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            #expect(launch().issue == .storage)
            try FileManager.default.removeItem(at: link)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }
}
