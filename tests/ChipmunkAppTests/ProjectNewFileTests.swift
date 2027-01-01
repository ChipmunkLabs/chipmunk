import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct ProjectNewFileTests {
    @Test func newFileExclusiveAndExactReadback() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("Sources/existing.swift", "old\n")
        let root = try ProjectFolderScope(fixture.url)
        let plan = try ProjectNewFilePlan(root: root, session: nil, source: UUID(), path: "Sources/new.swift", text: "let x = 1\n")
        #expect(root.missing(plan.path))
        guard case .created(let file) = plan.apply() else { Issue.record("New file not created"); return }
        #expect(file.text == plan.text && file.id == plan.path)
        #expect(try root.read(plan.path).sameVersion(as: file))
        #expect(try root.read("Sources/existing.swift").text == "old\n")
        guard case .notCreated = plan.apply() else { Issue.record("A repeat create overwrote its target"); return }
        #expect(try root.read(plan.path).sameVersion(as: file))
    }

    @Test func rejectsTraversalExistingMissingParentAndSymlink() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("Sources/existing.swift", "old")
        let outside = fixture.parent.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.url.appendingPathComponent("linked"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: fixture.url.appendingPathComponent("alias.swift"),
                                                 withDestinationURL: outside.appendingPathComponent("absent.swift"))
        let root = try ProjectFolderScope(fixture.url)
        for name in ["../else.swift", "/absolute.swift", ".env", "Sources/existing.swift",
                     "missing/new.swift", "linked/new.swift", "alias.swift", "secret.pem"] {
            #expect(throws: ProjectProblem.self) {
                try ProjectNewFilePlan(root: root, session: nil, source: UUID(), path: name, text: "test")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("new.swift").path))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("absent.swift").path))
    }

    @Test func refusesTargetThatAppearsAndMovedParentAndExpiredPreview() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("parent/original.txt", "keep")
        let root = try ProjectFolderScope(fixture.url)
        let id = UUID()
        let first = try ProjectNewFilePlan(root: root, session: nil, source: id, path: "parent/new.txt", text: "approved")
        try fixture.write("parent/new.txt", "competing")
        guard case .notCreated = first.apply() else { Issue.record("Existing file overwritten"); return }
        #expect(try root.read(first.path).text == "competing")
        let moved = try ProjectNewFilePlan(root: root, session: nil, source: id, path: "parent/another.txt", text: "new")
        try FileManager.default.moveItem(at: fixture.url.appendingPathComponent("parent"),
                                         to: fixture.url.appendingPathComponent("renamed"))
        try fixture.write("parent/replacement.txt", "keep")
        guard case .notCreated = moved.apply() else { Issue.record("Changed parent used"); return }
        #expect(root.missing(moved.path))
        let expired = try ProjectNewFilePlan(root: root, session: nil, source: id, path: "parent/late.txt", text: "new")
        guard case .notCreated = expired.apply(now: expired.expires) else { Issue.record("Expired plan accepted"); return }
        #expect(root.missing(expired.path))
    }

    @Test func localApprovalBindsChatAndSnapshotAndCannotReplay() async throws {
        let fixture = ScratchProject()
        let local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup(); local.cleanup() }
        try fixture.write("existing.txt", "keep")
        let model = local.model
        model.coding.open(fixture.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index)
        let wrongReceipt = try await index.reviewNewDestination("wrong.txt")
        let wrong = try ProjectNewFilePlan(root: index.root, session: "other-chat", source: index.snapshot, path: "wrong.txt", text: "new", destinationReceipt: wrongReceipt)
        await #expect(throws: ProjectProblem.self) { try await model.projectActions.createFile(wrong, model: model) }
        let receipt = try await index.reviewNewDestination("new.txt")
        let plan = try ProjectNewFilePlan(root: index.root, session: model.current?.id, source: index.snapshot, path: "new.txt", text: "new", destinationReceipt: receipt)
        guard case .created = try await model.projectActions.createFile(plan, model: model) else { Issue.record("Authorized creation failed"); return }
        await #expect(throws: ProjectProblem.self) { try await model.projectActions.createFile(plan, model: model) }
        #expect(model.projectActions.events.filter { $0.requestID == plan.id && $0.label == "Applied" }.count == 1)
        #expect(try index.root.read(plan.path).text == "new")
    }
}
