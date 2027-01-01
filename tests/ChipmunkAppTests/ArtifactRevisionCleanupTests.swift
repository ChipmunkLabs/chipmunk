import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactRevisionCleanupTests {
    private func artifact(pinned: Bool, now: Date) -> Artifact {
        var artifact = Artifact(id: UUID(), title: pinned ? "Pinned history" : "Document history",
                                body: "Current document", kind: .document, language: "", pinned: pinned)
        for n in 0..<12 {
            artifact.revisions.append(Artifact.Revision(title: "Version \(n)", body: String(repeating: "fixture \(n) ", count: 25),
                                                        label: "Saved", created: now.addingTimeInterval(Double(n - 400) * 86_400)))
        }
        return artifact
    }

    @Test func exactOldRevisionCleanupKeepsPinnedAndCurrentBodiesAndReopens() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(), old = artifact(pinned: false, now: now), pinned = artifact(pinned: true, now: now)
        let storage = WorkspaceArchive(directory: directory, filename: "artifacts.json")
        try storage.save(ArtifactLibrary.Archive(items: [old, pinned]))
        let library = ArtifactLibrary(directory: directory)
        let plan = try ArtifactRevisionCleanupPlan(artifacts: library.items, keepDays: 180, now: now)
        #expect(plan.count == 6 && plan.rows.map(\.id) == [old.id] && plan.expectedBytes > 0)
        #expect(plan.after[0].body == old.body && plan.after[0].sources == old.sources)
        #expect(plan.after[0].revisions == [old.revisions[0]] + Array(old.revisions.suffix(5)))
        #expect(plan.after[1] == pinned)
        #expect(plan.after[0].modified == old.modified && plan.after[0].revisionNumber == old.revisionNumber + 1)
        #expect(library.applyRevisionCleanup(plan))
        #expect(ArtifactLibrary(directory: directory).items == plan.after)
        #expect(!library.applyRevisionCleanup(plan))
        let new = try ArtifactRevisionCleanupPlan(artifacts: library.items, keepDays: 180, now: now)
        #expect(new.count == 0)
    }

    @Test func stalePlanAndFailedWriteLeaveOldVersionsUnchanged() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(), source = artifact(pinned: false, now: now)
        let storage = WorkspaceArchive(directory: directory, filename: "artifacts.json")
        try storage.save(ArtifactLibrary.Archive(items: [source]))
        let library = ArtifactLibrary(directory: directory)
        let plan = try ArtifactRevisionCleanupPlan(artifacts: library.items, keepDays: 90, now: now)
        library.edit(source.id, body: "New current body")
        #expect(!library.applyRevisionCleanup(plan))
        library.flush()
        let fresh = try ArtifactRevisionCleanupPlan(artifacts: library.items, keepDays: 90, now: now)
        let preserved = library.items
        let file = directory.appendingPathComponent("artifacts.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(!library.applyRevisionCleanup(fresh))
        #expect(library.items == preserved)
    }
}
