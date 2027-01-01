import Foundation
import Testing
@testable import ChipmunkApp

struct WorkspaceArchiveFirstLaunchTests {
    @Test func realKnownEmptyArchiveLocksAfterResetRemainFreshButUnknownDataNeverDoes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ChipArchiveFirstLaunch-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("Workspace"), mini = root.appendingPathComponent("MiniChips")
        let activity = WorkspaceArchive(directory: workspace, filename: "activity.json")
        let team = WorkspaceArchive(directory: mini, filename: "team.json")
        try activity.save([1]); try team.save([2])
        #expect(!FirstLaunchPolicy.freshLibrary(root))
        try activity.remove(); try team.remove()
        let ownerLock = try WorkspaceArchive(directory: root, filename: "library").acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(ownerLock) }
        #expect(FirstLaunchPolicy.freshLibrary(root))
        let unknown = workspace.appendingPathComponent(".not-a-known-archive.lock")
        try Data().write(to: unknown)
        #expect(!FirstLaunchPolicy.freshLibrary(root))
        try FileManager.default.removeItem(at: unknown)
        let known = workspace.appendingPathComponent(".activity.json.lock")
        try Data("not-empty".utf8).write(to: known)
        #expect(!FirstLaunchPolicy.freshLibrary(root))
        try Data().write(to: known)
        #expect(FirstLaunchPolicy.freshLibrary(root))
        let uncertain = workspace.appendingPathComponent(".chipmunk-archive-fixture.tmp")
        try Data().write(to: uncertain)
        #expect(!FirstLaunchPolicy.freshLibrary(root))
    }

    @Test func knownLockSymlinkHardLinkAndRedirectedAncestorNeverQualifyAsFresh() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ChipArchiveFirstLinks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Library"), workspace = root.appendingPathComponent("Workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let external = base.appendingPathComponent("external-lock")
        try Data().write(to: external)
        let known = workspace.appendingPathComponent(".schedule.json.lock")
        try FileManager.default.createSymbolicLink(at: known, withDestinationURL: external)
        #expect(!FirstLaunchPolicy.freshLibrary(root))
        try FileManager.default.removeItem(at: known)
        try FileManager.default.linkItem(at: external, to: known)
        #expect(!FirstLaunchPolicy.freshLibrary(root))
        try FileManager.default.removeItem(at: known)
        #expect(FirstLaunchPolicy.freshLibrary(root))
        let alias = base.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: base)
        #expect(!FirstLaunchPolicy.freshLibrary(alias.appendingPathComponent("Library")))
        #expect(try Data(contentsOf: external).isEmpty)
    }
}
