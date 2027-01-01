import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectCreationJournalTests {
    private func root(_ disk: ScratchProject) throws -> ProjectFolderScope {
        try disk.write("existing.py", "value = 1\n")
        return try ProjectFolderScope(disk.url)
    }

    @Test func metadataOnlyCreationJournalReopensExactVersionAndNeverInfersFromEqualContents() throws {
        let disk = ScratchProject(), storage = ScratchProject(); defer { disk.cleanup(); storage.cleanup() }
        let root = try root(disk), source = UUID(), text = "# RAW_PRIVATE_CREATION_SOURCE\nvalue = 2\n"
        let plan = try ProjectNewFilePlan(root: root, session: nil, source: source, path: "new.py", text: text)
        do {
            let journal = ProjectCreationJournal(directory: storage.url)
            try journal.begin(plan)
            #expect(throws: ProjectProblem.self) { try journal.begin(plan) }
            let outcome = plan.apply()
            guard case .created(let file) = outcome else { Issue.record("Synthetic actual publication failed"); return }
            #expect(throws: ProjectProblem.self) { try journal.finish(plan.id, root: root, outcome: outcome) }
            try journal.checkpointWritten(plan.id, root: root, file: file)
            try journal.finish(plan.id, root: root, outcome: outcome)
            #expect(journal.records.first?.state == .created)
        }
        let archive = try String(contentsOf: storage.url.appendingPathComponent("creation-recovery.json"), encoding: .utf8)
        #expect(!archive.contains("RAW_PRIVATE_CREATION_SOURCE"))
        let reopened = ProjectCreationJournal(directory: storage.url)
        let record = try #require(reopened.records.first)
        #expect(record.id == plan.id && record.valid && record.state == .created)
        #expect(try record.inspect(in: root) == .exactCreatedVersion)
        // Equal text on a different inode is not exact publication evidence.
        try disk.write("different-inode.py", text)
        try FileManager.default.removeItem(at: root.url.appendingPathComponent("new.py"))
        try FileManager.default.moveItem(at: root.url.appendingPathComponent("different-inode.py"), to: root.url.appendingPathComponent("new.py"))
        #expect(try record.inspect(in: root) == .matchingContentsOnly)
        try disk.write("new.py", "owner changed it\n")
        #expect(try record.inspect(in: root) == .changed)
        #expect(throws: ProjectProblem.self) { try reopened.acknowledge(plan.id, root: root, inspected: record.inspectReceipt(in: root)) }
        #expect(try root.read("new.py").text == "owner changed it\n")
    }

    @Test func interruptedCreationCanOnlyBeInspectedAndAcknowledgedWithoutAnyFileMutation() throws {
        let disk = ScratchProject(), storage = ScratchProject(); defer { disk.cleanup(); storage.cleanup() }
        let root = try root(disk)
        let plan = try ProjectNewFilePlan(root: root, session: nil, source: UUID(), path: "new.py", text: "value = 2\n")
        do {
            let journal = ProjectCreationJournal(directory: storage.url)
            try journal.begin(plan)
            guard case .created(let file) = plan.apply() else { Issue.record("Actual publish failed"); return }
            try journal.checkpointWritten(plan.id, root: root, file: file)
            // Simulated process exit before terminal record: no automatic replay.
        }
        let reopened = ProjectCreationJournal(directory: storage.url), receipt = try #require(reopened.records.first)
        #expect(receipt.state == .interrupted && receipt.written != nil)
        #expect(try receipt.inspect(in: root) == .exactCreatedVersion)
        let other = try ProjectNewFilePlan(root: root, session: nil, source: UUID(), path: "another.py", text: "new")
        #expect(throws: ProjectProblem.self) { try reopened.begin(other) }
        let before = try root.read("new.py")
        let inspected = try receipt.inspectReceipt(in: root)
        try reopened.acknowledge(receipt.id, root: root, inspected: inspected)
        #expect(reopened.records.first?.state == .acknowledged)
        #expect(try root.read("new.py").sameVersion(as: before))
        #expect(!FileManager.default.fileExists(atPath: root.url.appendingPathComponent("another.py").path))
    }

    private func opened(_ disk: ScratchProject, _ model: ChatViewModel) async throws -> ProjectIndex {
        _ = try root(disk)
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        return try #require(model.coding.index)
    }

    @Test func actualOrdinaryCreationAppliedRequiresExactDurableReceipt() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let model = workspace.model, actions = model.projectActions, index = try await opened(disk, model)
        let destination = try await index.reviewNewDestination("created.py")
        let plan = try ProjectNewFilePlan(root: index.root, session: nil, source: index.snapshot, path: "created.py", text: "value = 2\n", destinationReceipt: destination)
        guard case .created(let file) = try await actions.createFile(plan, model: model) else { Issue.record("Actual creation was not verified"); return }
        let receipt = try #require(actions.creationRecords.first(where: { $0.id == plan.id }))
        #expect(receipt.state == .created && receipt.written == ProjectSubagentSourceReceipt(file))
        #expect(try receipt.inspect(in: index.root) == .exactCreatedVersion)
        #expect(actions.events.contains { $0.requestID == plan.id && $0.label == "Applied" && $0.transactionRecordID == plan.id })
        await #expect(throws: ProjectProblem.self) { try await actions.createFile(plan, model: model) }
    }

    @Test func postPublicationArchiveFailureCannotClaimAppliedOrAuthorizeFurtherWrites() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let model = workspace.model, actions = model.projectActions, index = try await opened(disk, model)
        let destination = try await index.reviewNewDestination("created.py")
        let plan = try ProjectNewFilePlan(root: index.root, session: nil, source: index.snapshot, path: "created.py", text: "value = 2\n", destinationReceipt: destination)
        let archive = workspace.directory.appendingPathComponent("workspace/creation-recovery.json"), external = Data("synthetic competing creation archive".utf8)
        var replaced = false
        let outcome = try await actions.createFile(plan, model: model, afterCreationCheckpoint: {
            do { try external.write(to: archive, options: .atomic); replaced = true } catch { }
        })
        guard case .needsInspection = outcome else { Issue.record("Unconfirmed terminal creation must not claim success"); return }
        #expect(replaced && actions.creationJournalIssue != nil)
        #expect(try index.root.read("created.py").text == "value = 2\n")
        #expect(try Data(contentsOf: archive) == external)
        #expect(!actions.events.contains { $0.requestID == plan.id && $0.label == "Applied" })
        #expect(actions.events.contains { $0.requestID == plan.id && $0.label == "Needs attention" && $0.transactionRecordID == plan.id })
        #expect(actions.creationRecords.first?.state == .preparing)
        let edit = try ProjectEdit(file: index.root.read("existing.py"), replacement: "value = 3\n")
        #expect(throws: ProjectProblem.self) { try actions.request(.edit(edit), root: index.root, session: nil) }
    }

    @Test func externalBatchArchiveChangeBlocksCreationBeforeAnyPublication() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let model = workspace.model, actions = model.projectActions, index = try await opened(disk, model)
        let destination = try await index.reviewNewDestination("created.py")
        let plan = try ProjectNewFilePlan(root: index.root, session: nil, source: index.snapshot,
            path: "created.py", text: "value = 2\n", destinationReceipt: destination)
        let archive = workspace.directory.appendingPathComponent("workspace/batch-recovery.json")
        let external = Data("synthetic competing batch archive".utf8)
        try external.write(to: archive, options: .atomic)
        await #expect(throws: ProjectProblem.self) { try await actions.createFile(plan, model: model) }
        #expect(actions.batchJournalIssue != nil)
        #expect(!actions.events.contains { $0.requestID == plan.id && $0.label == "Started" })
        #expect(!FileManager.default.fileExists(atPath: index.root.url.appendingPathComponent("created.py").path))
        #expect(try Data(contentsOf: archive) == external)
    }

    @Test func explicitReadOnlyObserversNeverRewriteLiveRecoveryStateOrReset() throws {
        let disk = ScratchProject(), storage = ScratchProject(); defer { disk.cleanup(); storage.cleanup() }
        let root = try root(disk)
        let edit = try ProjectEdit(file: root.read("existing.py"), replacement: "value = 2\n")
        let batch = try ProjectBatchPlan(reviewedSingleEdit: edit, id: UUID(), root: root,
            session: nil, source: UUID(), expires: Date().addingTimeInterval(300), now: Date())
        let creation = try ProjectNewFilePlan(root: root, session: nil, source: UUID(), path: "created.py", text: "new")
        let batchWriter = ProjectBatchJournal(directory: storage.url)
        let creationWriter = ProjectCreationJournal(directory: storage.url)
        try batchWriter.begin(batch); try creationWriter.begin(creation)
        let batchURL = storage.url.appendingPathComponent("batch-recovery.json")
        let creationURL = storage.url.appendingPathComponent("creation-recovery.json")
        let beforeBatch = try Data(contentsOf: batchURL), beforeCreation = try Data(contentsOf: creationURL)
        let batchObserver = ProjectBatchJournal(directory: storage.url, readOnly: true)
        let creationObserver = ProjectCreationJournal(directory: storage.url, readOnly: true)
        #expect(batchObserver.issue != nil && batchObserver.records.first?.state == .applying)
        #expect(creationObserver.issue != nil && creationObserver.records.first?.state == .preparing)
        #expect(throws: ProjectProblem.self) { try batchObserver.reset() }
        #expect(throws: ProjectProblem.self) { try creationObserver.reset() }
        #expect(try Data(contentsOf: batchURL) == beforeBatch)
        #expect(try Data(contentsOf: creationURL) == beforeCreation)
        #expect(try root.read("existing.py").text == "value = 1\n")
        #expect(!FileManager.default.fileExists(atPath: root.url.appendingPathComponent("created.py").path))
        withExtendedLifetime(batchWriter) {}
        withExtendedLifetime(creationWriter) {}
    }

    @Test func competingProjectActionsCanInspectStableActivityButCannotExpireOrMutateLiveDecision() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let model = workspace.model, actions = model.projectActions, index = try await opened(disk, model)
        let edit = try ProjectEdit(file: index.root.read("existing.py"), replacement: "value = 2\n")
        try actions.request(.edit(edit), root: index.root, session: nil)
        let id = try #require(actions.pending?.id), directory = workspace.directory.appendingPathComponent("workspace")
        let archive = directory.appendingPathComponent("activity.json"), before = try Data(contentsOf: archive)
        let observer = ProjectActions(directory: directory)
        #expect(observer.events.contains { $0.requestID == id && $0.label == "Review requested" })
        #expect(!observer.events.contains { $0.requestID == id && $0.label == "Expired" })
        #expect(observer.issue != nil)
        #expect(try Data(contentsOf: archive) == before)
        #expect(throws: Error.self) { try observer.clearHistory() }
        #expect(try Data(contentsOf: archive) == before)
        #expect(actions.pending?.id == id)
        #expect(await actions.approve(id, model: model))
        #expect(try index.root.read("existing.py").text == "value = 2\n")
    }

    @Test func externalActivityReplacementBeforeApprovedWriteFailsClosedAndPreservesBytes() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let model = workspace.model, actions = model.projectActions, index = try await opened(disk, model)
        let original = try index.root.read("existing.py")
        try actions.request(.edit(ProjectEdit(file: original, replacement: "value = 2\n")), root: index.root, session: nil)
        let id = try #require(actions.pending?.id), archive = workspace.directory.appendingPathComponent("workspace/activity.json")
        let external = Data("synthetic competing activity archive".utf8)
        try external.write(to: archive, options: .atomic)
        #expect(!(await actions.approve(id, model: model)))
        #expect(try index.root.read("existing.py").sameVersion(as: original))
        #expect(try Data(contentsOf: archive) == external)
        #expect(!actions.events.contains { $0.requestID == id && $0.label == "Applied" })
        #expect(actions.batchRecords.first(where: { $0.id == id })?.state == .notApplied)
    }
}
