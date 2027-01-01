import Foundation
import Darwin
import SwiftUI

/// Private local recovery evidence. It records text plus exact device, inode,
/// mode and timestamps; equal text alone cannot authorize an undo after a crash.
struct ProjectBatchRecord: Codable, Identifiable {
    enum State: String, Codable {
        case applying, interrupted, applied, notApplied, rolledBack, needsRecovery, undone, acknowledged
        var unresolved: Bool { [.applying, .interrupted, .needsRecovery].contains(self) }
        var reversible: Bool { [.applied, .interrupted, .needsRecovery].contains(self) }
    }
    struct Snapshot: Codable {
        let id: String
        let text: String
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let modifiedSeconds: Int
        let modifiedNanos: Int

        init(_ file: ProjectFile) {
            id = file.id; text = file.text; device = file.device; inode = file.inode
            mode = file.mode; modifiedSeconds = file.modifiedSeconds; modifiedNanos = file.modifiedNanos
        }

        var file: ProjectFile {
            .init(id: id, text: text, device: device, inode: inode, mode: mode,
                  modifiedSeconds: modifiedSeconds, modifiedNanos: modifiedNanos)
        }
        var valid: Bool {
            ProjectFolderScope.permitted(id) && ProjectFolderScope.text(Data(text.utf8)) != nil
        }
    }
    struct Entry: Codable, Identifiable {
        let original: Snapshot
        let intended: String
        var written: Snapshot?
        var restored: Snapshot?
        var id: String { original.id }
        var valid: Bool {
            original.valid && ProjectFolderScope.text(Data(intended.utf8)) != nil
                && [written, restored].compactMap { $0 }.allSatisfy { $0.valid && $0.id.utf8.elementsEqual(id.utf8) }
                && (written.map { $0.text.utf8.elementsEqual(intended.utf8) } ?? true)
                && (restored.map { $0.text.utf8.elementsEqual(original.text.utf8) } ?? true)
        }
    }

    let id: UUID
    let created: Date
    let rootIdentity: Data
    let rootName: String
    let reversing: UUID?
    /// Optional for legacy/multi-file entries. Ordinary one-file edits retain their larger byte cap.
    let singleFileRecovery: Bool?
    let focusedFileRecovery: Bool?
    var state: State
    var entries: [Entry]
    var recoveryPaths: [String]

    init(_ plan: ProjectBatchPlan) {
        id = plan.id; created = Date(); rootIdentity = plan.root.identity
        rootName = plan.root.url.lastPathComponent; reversing = plan.reversing
        singleFileRecovery = plan.singleFileRecovery ? true : nil
        focusedFileRecovery = plan.focusedFileRecovery ? true : nil
        state = .applying; recoveryPaths = []
        entries = plan.edits.map { .init(original: .init($0.file), intended: $0.replacement) }
    }

    var valid: Bool {
        if state == .applied && !entries.allSatisfy({ $0.written != nil && $0.restored == nil }) { return false }
        if state == .notApplied && entries.contains(where: { $0.written != nil || $0.restored != nil }) { return false }
        if state == .rolledBack && entries.contains(where: { $0.written != nil && $0.restored == nil }) { return false }
        let byteLimit = (singleFileRecovery == true || focusedFileRecovery == true) ? CodingWorkflowSelection.maxLocalBytes : ProjectBatchSelection.maxBytes
        return rootIdentity.count == 32 && (1...ProjectBatchSelection.maxFiles).contains(entries.count)
            && (singleFileRecovery != true || entries.count == 1)
            && !(singleFileRecovery == true && focusedFileRecovery == true)
            && Set(entries.map { Data($0.id.utf8) }).count == entries.count && entries.allSatisfy { $0.valid }
            && entries.reduce(0, { $0 + $1.original.text.utf8.count }) <= byteLimit
            && entries.reduce(0, { $0 + $1.intended.utf8.count }) <= byteLimit
            && Set(recoveryPaths.map { Data($0.utf8) }).isSubset(of: Set(entries.map { Data($0.id.utf8) }))
    }

    /// Only the recorded exact post-swap snapshot may be reversed. If a
    /// crash was between swap and checkpoint, never infer ownership from text.
    func undoEdits(in root: ProjectFolderScope) throws -> [ProjectEdit] {
        try recoveryPreview(in: root).edits
    }

    func recoveryPreview(in root: ProjectFolderScope) throws -> (edits: [ProjectEdit], sources: [ProjectFile]) {
        guard state.reversible, root.identity == rootIdentity else { throw ProjectProblem("Open the same project to inspect recovery.") }
        var edits = [ProjectEdit](), conflicts = [String](), sources = [ProjectFile]()
        for entry in entries {
            guard let current = try? root.read(entry.id) else { conflicts.append(entry.id); continue }
            sources.append(current)
            if current.sameVersion(as: entry.original.file) || entry.restored.map({ current.sameVersion(as: $0.file) }) == true {
                continue
            }
            guard let written = entry.written, current.sameVersion(as: written.file) else { conflicts.append(entry.id); continue }
            let edit = try ProjectEdit(file: current, exactReplacement: entry.original.text)
            guard edit.replacement.utf8.elementsEqual(entry.original.text.utf8) else { conflicts.append(entry.id); continue }
            edits.append(edit)
        }
        guard conflicts.isEmpty else {
            throw ProjectProblem("Current versions cannot be safely reversed: \(conflicts.joined(separator: ", ")). Inspect saved originals and recover manually; no files were changed.")
        }
        guard !edits.isEmpty else { throw ProjectProblem("Known original versions are already present. No undo writes are needed.") }
        return (edits, sources)
    }
}

@MainActor
final class ProjectBatchJournal {
    private struct Store: Codable { var version = 1; var records: [ProjectBatchRecord] }
    private let archive: WorkspaceArchive
    private let readOnly: Bool
    private var writer: FileHandle?
    private var archiveStamp: WorkspaceArchiveStamp?
    private func readStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: archive.directory, filename: archive.filename, limit: archive.limit)
    }
    private(set) var records: [ProjectBatchRecord] = []
    private(set) var issue: String?

    init(directory: URL?, readOnly: Bool = false) {
        archive = WorkspaceArchive(directory: directory, filename: "batch-recovery.json", limit: 8 * 1024 * 1024)
        self.readOnly = readOnly
        do {
            if !readOnly { writer = try archive.acquireWriter() }
            let before = try readStamp()
            let loadedArchive = try readOnly ? archive.loadReadOnly(Store.self) : archive.load(Store.self)
            guard before == (try readStamp()) else { throw ProjectProblem("Batch recovery archive changed while opening.") }
            archiveStamp = before
            if let loaded = loadedArchive {
                guard loaded.version == 1, loaded.records.count <= 8,
                      Set(loaded.records.map(\.id)).count == loaded.records.count,
                      loaded.records.allSatisfy({ $0.valid }) else { throw CocoaError(.fileReadCorruptFile) }
                records = loaded.records
            }
            if readOnly {
                issue = "Batch history is read-only while writable project activity is unavailable. Reopen before using exact recovery evidence."
                return
            }
            if loadedArchive != nil {
                // An interrupted operation is evidence, never a restart instruction.
                var recovered = records
                for i in recovered.indices where recovered[i].state == .applying {
                    recovered[i].state = .interrupted
                }
                if recovered.contains(where: { item in records.first(where: { $0.id == item.id })?.state != item.state }) {
                    try persist(recovered)
                }
            }
        } catch { issue = "Batch recovery history is unavailable. New batch writes are paused." }
    }

    deinit { WorkspaceArchiveStamp.releaseWriter(writer) }

    /// A fresh create writes a different journal, so it must explicitly
    /// validate the cached batch archive before publishing any new file.
    func validateCurrent() throws {
        do {
            guard issue == nil, !readOnly, archive.directory == nil || writer != nil,
                  let archiveStamp, archiveStamp == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
        } catch {
            issue = issue ?? "Batch recovery history changed outside this writer. Reopen before new project writes."
            throw ProjectProblem(issue!)
        }
    }

    private func persist(_ next: [ProjectBatchRecord]) throws {
        guard issue == nil, next.count <= 8, next.allSatisfy(\.valid),
              Set(next.map(\.id)).count == next.count else {
            throw ProjectProblem(issue ?? "Batch recovery history is outside its storage limits.")
        }
        do {
            guard let archiveStamp, archiveStamp == (try readStamp()) else { throw ProjectProblem("Batch recovery archive changed outside this writer.") }
            let committed = try archive.saveStamped(Store(records: next), expected: archiveStamp)
            guard committed == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            self.archiveStamp = committed
            records = next
        } catch {
            issue = "Batch recovery history could not be saved. Inspect current files and reopen before attempting new writes."
            throw ProjectProblem(issue!)
        }
    }

    func begin(_ plan: ProjectBatchPlan) throws {
        guard issue == nil, !records.contains(where: { $0.id == plan.id }) else {
            throw ProjectProblem("Batch recovery history is unavailable or this approval was already used.")
        }
        if plan.reversing == nil, records.contains(where: { $0.rootIdentity == plan.root.identity && $0.state.unresolved }) {
            throw ProjectProblem("Inspect unresolved batch recovery in this project before starting a new batch.")
        }
        if let parent = plan.reversing {
            guard let record = records.first(where: { $0.id == parent && $0.rootIdentity == plan.root.identity && $0.state.reversible }) else {
                throw ProjectProblem("The undo record changed. Review a new recovery preview.")
            }
            let current = try record.recoveryPreview(in: plan.root)
            guard current.sources.count == plan.sources.count,
                  zip(current.sources, plan.sources).allSatisfy({ $0.0.sameVersion(as: $0.1) }),
                  current.edits.map({ Data($0.file.id.utf8) }) == plan.edits.map({ Data($0.file.id.utf8) }),
                  zip(current.edits, plan.edits).allSatisfy({ $0.0.replacement.utf8.elementsEqual($0.1.replacement.utf8) }) else {
                throw ProjectProblem("The undo record or files changed after preview.")
            }
        }
        var next = records
        let entry = ProjectBatchRecord(plan)
        guard entry.valid else { throw ProjectProblem("The edit is outside safe recovery storage limits.") }
        // Reserve space for both actual post-write and possible rollback
        // snapshots before granting any write. Preserve unresolved and parent
        // recovery records; only older resolved history may be evicted.
        var largest = entry
        for i in largest.entries.indices {
            let before = largest.entries[i].original
            let proposed = ProjectFile(id: before.id, text: largest.entries[i].intended, device: before.device,
                inode: before.inode, mode: before.mode, modifiedSeconds: before.modifiedSeconds, modifiedNanos: before.modifiedNanos)
            largest.entries[i].written = .init(proposed)
            largest.entries[i].restored = before
        }
        largest.state = .needsRecovery
        largest.recoveryPaths = largest.entries.map(\.id)
        func fits(_ existing: [ProjectBatchRecord]) -> Bool {
            // JSON escapes are counted by the actual archive encoder. Leave
            // extra room for new filesystem metadata/timestamps and status.
            guard let bytes = try? JSONEncoder().encode(Store(records: [largest] + existing)) else { return false }
            return bytes.count <= archive.limit - 16 * 1024
        }
        while next.count >= 8 || !fits(next) {
            guard let index = next.lastIndex(where: { !$0.state.unresolved && $0.id != plan.reversing }) else {
                throw ProjectProblem("Recovery storage cannot reserve an exact write and rollback receipt. Inspect unresolved records before editing.")
            }
            next.remove(at: index)
        }
        next.insert(entry, at: 0)
        try persist(next)
    }

    func checkpoint(_ id: UUID, file: ProjectFile, restored: Bool) throws {
        var next = records
        guard let record = next.firstIndex(where: { $0.id == id && $0.state == .applying }),
              let row = next[record].entries.firstIndex(where: { $0.id.utf8.elementsEqual(file.id.utf8) }) else {
            throw ProjectProblem("Batch recovery record is missing.")
        }
        if restored {
            guard next[record].entries[row].written != nil, next[record].entries[row].restored == nil else {
                throw ProjectProblem("A rollback checkpoint is missing its exact prior write.")
            }
            next[record].entries[row].restored = .init(file)
        } else {
            guard next[record].entries[row].written == nil, next[record].entries[row].restored == nil else {
                throw ProjectProblem("A recorded write cannot be replaced with a later version.")
            }
            next[record].entries[row].written = .init(file)
        }
        guard next[record].valid else { throw ProjectProblem("Batch recovery checkpoint is invalid.") }
        try persist(next)
    }

    func finish(_ id: UUID, outcome: ProjectBatchPlan.Outcome) throws {
        var next = records
        guard let record = next.firstIndex(where: { $0.id == id && $0.state == .applying }) else { throw ProjectProblem("Batch recovery record is missing or already terminal.") }
        switch outcome {
        case .applied(let paths):
            guard paths.map({ Data($0.utf8) }) == next[record].entries.map({ Data($0.id.utf8) }), next[record].entries.allSatisfy({ $0.written != nil && $0.restored == nil }) else {
                throw ProjectProblem("The final successful write outcome lacks exact recorded file versions.")
            }
            next[record].state = .applied
            if let parentID = next[record].reversing, let parent = next.firstIndex(where: { $0.id == parentID }) {
                next[parent].state = .undone
            }
        case .notApplied: next[record].state = .notApplied
        case .rolledBack: 
            next[record].state = .rolledBack
            // An unsuccessful undo may have restored the post-edit contents
            // with new inode identities. Keep the parent evidence current.
            if let parentID = next[record].reversing, let parent = next.firstIndex(where: { $0.id == parentID }) {
                for entry in next[record].entries {
                    if let restored = entry.restored, let i = next[parent].entries.firstIndex(where: { $0.id.utf8.elementsEqual(entry.id.utf8) }),
                       restored.text.utf8.elementsEqual(next[parent].entries[i].intended.utf8) {
                        next[parent].entries[i].written = restored
                    }
                }
            }
        case .needsRecovery(_, let paths):
            next[record].state = .needsRecovery
            next[record].recoveryPaths = paths
        }
        try persist(next)
    }

    func acknowledge(_ id: UUID, root: ProjectFolderScope) throws {
        var next = records
        guard let index = next.firstIndex(where: { $0.id == id && $0.rootIdentity == root.identity && $0.state.unresolved }) else {
            throw ProjectProblem("This recovery record is not awaiting a decision.")
        }
        next[index].state = .acknowledged
        try persist(next)
    }

    func reset() throws {
        guard !readOnly else { throw ProjectProblem("Reopen the owning project activity before clearing batch history.") }
        if archive.directory != nil && writer == nil { writer = try archive.acquireWriter() }
        let expected = try readStamp()
        try archive.remove(expected: expected)
        let empty: WorkspaceArchiveStamp = archive.directory == nil ? .memory : .missing
        guard empty == (try readStamp()) else { throw ProjectProblem("Batch recovery archive changed during explicit reset.") }
        archiveStamp = empty
        records = []
        issue = nil
    }
}


struct ProjectBatchRecoveryView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var actions: ProjectActions
    @ObservedObject private var work: CodingWorkspace
    let root: ProjectFolderScope
    var initialRecordID: UUID? = nil

    init(model: ChatViewModel, actions: ProjectActions, root: ProjectFolderScope, initialRecordID: UUID? = nil) {
        self.model = model; self.actions = actions; self.root = root; self.initialRecordID = initialRecordID
        self.work = model.coding
    }
    @State private var selectedID: UUID?
    @State private var plan: ProjectBatchPlan?
    @State private var selectedFile = ""
    @State private var reviewed: Set<String> = []
    @State private var outcome: ProjectBatchPlan.Outcome?
    @State private var issue: String?
    @State private var acknowledging = false
    @State private var applying: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private var records: [ProjectBatchRecord] { (actions.batchRecords + actions.batchInspectionRecords).filter { $0.rootIdentity == root.identity } }
    private var record: ProjectBatchRecord? { records.first { $0.id == selectedID } }
    private var canPrepareUndo: Bool {
        actions.batchJournalIssue == nil && !work.reading && work.root == root && work.index?.sourceScopeBlocked == false && !model.resetting
    }
    private func canConfirmUndo(_ plan: ProjectBatchPlan) -> Bool {
        canPrepareUndo && work.index?.snapshot == plan.source && model.current?.id == plan.session
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "clock.arrow.circlepath", title: "Batch recovery", detail: "Private local history · no automatic undo")
            if let outcome {
                Text(outcome.message).textSelection(.enabled)
            } else if let plan {
                Text("These reverse diffs use only exact versions verified in the journal. Review every diff and confirm once; competing edits cannot be overwritten.")
                    .foregroundStyle(.secondary)
                Picker("File", selection: $selectedFile) {
                    ForEach(plan.edits, id: \.file.id) { edit in Text(verbatim: edit.file.id).tag(edit.file.id) }
                }
                if let edit = plan.edits.first(where: { $0.file.id == selectedFile }) {
                    DiffViewer(files: edit.patch.files).id(edit.file.id)
                    Toggle("I reviewed this exact reverse diff", isOn: Binding(get: { reviewed.contains(edit.file.id) }, set: {
                        if $0 { reviewed.insert(edit.file.id) } else { reviewed.remove(edit.file.id) }
                    })).disabled(applying != nil)
                }
                HStack {
                    Button("Back") { self.plan = nil; reviewed = [] }.buttonStyle(ActionStyle()).disabled(applying != nil)
                    Spacer()
                    if applying != nil {
                        ProgressView().controlSize(.small)
                        Button("Cancel preflight") { applying?.cancel() }.buttonStyle(ActionStyle(.danger))
                    } else {
                        Button("Confirm reviewed undo once") {
                            guard applying == nil, canConfirmUndo(plan) else { return }
                            let exactReviewed = reviewed
                            applying = Task { @MainActor in
                                defer { applying = nil }
                                do { outcome = try await actions.applyBatch(plan, reviewed: exactReviewed, model: model) }
                                catch {
                                    // Preserve the historical journal, not the consumed undo plan.
                                    if self.plan?.id == plan.id { self.plan = nil; reviewed = [] }
                                    self.issue = error is CancellationError ? "Approval canceled. Preview a fresh undo." : error.localizedDescription
                                }
                            }
                        }.buttonStyle(ActionStyle(.primary)).disabled(reviewed.count != plan.edits.count || !plan.isUnexpired() || !canConfirmUndo(plan) || actions.busy || actions.waiting)
                    }
                }
            } else if !records.isEmpty {
                Picker("Saved batch", selection: $selectedID) {
                    Text("Choose a batch").tag(Optional<UUID>.none)
                    ForEach(records) { record in
                        Text("\(record.created.formatted()) · \(record.state.rawValue) · \(record.entries.count) \(record.entries.count == 1 ? "file" : "files")").tag(Optional(record.id))
                    }
                }
                if let record {
                    Text("Status: \(record.state.rawValue)").font(.headline)
                    if actions.batchInspectionRecords.contains(where: { $0.id == record.id }) {
                        Text("Historical read-only snapshot · reopen the writable workspace before using current recovery evidence.").font(.caption).foregroundStyle(.orange)
                    }
                    if !record.recoveryPaths.isEmpty {
                        Text("Inspect: \(record.recoveryPaths.joined(separator: ", "))").foregroundStyle(.orange)
                    }
                    ScrollView {
                        ForEach(record.entries) { entry in
                            DisclosureGroup {
                                Text("Saved original").font(.caption.bold())
                                Text(verbatim: entry.original.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                Text("Intended replacement").font(.caption.bold())
                                Text(verbatim: entry.intended).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(verbatim: entry.id)
                                    Text(entry.restored != nil ? "Rollback checkpoint recorded" : entry.written != nil ? "Written and read back" : "No confirmed write checkpoint")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(6)
                        }
                    }
                    HStack {
                        if record.state.unresolved {
                            Button("Acknowledge manual recovery…") { acknowledging = true }.buttonStyle(ActionStyle()).disabled(actions.batchJournalIssue != nil)
                        }
                        Spacer()
                        Button("Preview safe undo…") {
                            guard canPrepareUndo else { return }
                            do {
                                let prepared = try actions.prepareBatchUndo(record.id, model: model)
                                plan = prepared; selectedFile = prepared.edits[0].file.id; reviewed = []; issue = nil
                            } catch { self.issue = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.primary)).disabled(!record.state.reversible || !canPrepareUndo || actions.busy || actions.waiting || actions.batchJournalIssue != nil)
                    }
                }
            } else { Text("No batch recovery entries for this project.").foregroundStyle(.secondary) }
            if let error = issue ?? actions.batchJournalIssue { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(ActionStyle()).disabled(applying != nil) }
        }.padding(24).frame(width: 700, height: 570)
            .interactiveDismissDisabled(applying != nil)
            .onDisappear { applying?.cancel() }
            .onAppear {
                if let initialRecordID {
                    selectedID = records.first { $0.id == initialRecordID }?.id
                    if selectedID == nil { issue = "The requested saved batch no longer exists in this project." }
                } else { selectedID = records.first?.id }
            }
            .confirmationDialog("Acknowledge manual recovery?", isPresented: $acknowledging, titleVisibility: .visible) {
                Button("Acknowledge, without changing files") {
                    if let id = selectedID {
                        do { try actions.acknowledgeBatch(id, model: model); issue = nil }
                        catch { issue = error.localizedDescription }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Choose this only after inspecting unresolved files. This does not repair files or erase saved text; it releases the block on starting a new batch.")
            }
    }
}
