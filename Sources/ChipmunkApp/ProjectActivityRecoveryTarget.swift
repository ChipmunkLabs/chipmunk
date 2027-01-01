import Foundation

/// Exact inspect-only handoff from one visible Activity event. It carries
/// neither a reviewed edit nor any permission to resume or delete a file.
struct ProjectActivityRecoveryTarget: Equatable {
    enum Kind: Equatable { case batch, creation }
    let kind: Kind
    let eventID: UUID
    let recordID: UUID
    let root: ProjectFolderScope
    let snapshot: UUID
    let session: String?

    static func linkedKind(event: ProjectActions.Event, rootIdentity: Data,
                           batches: [ProjectBatchRecord], creations: [ProjectCreationRecord]) -> Kind? {
        guard let id = event.transactionRecordID, id == event.requestID else { return nil }
        let edits = batches.filter { $0.id == id && $0.rootIdentity == rootIdentity && $0.valid }
        let files = creations.filter { $0.id == id && $0.rootIdentity == rootIdentity && $0.valid }
        if edits.count == 1 && files.isEmpty { return .batch }
        if files.count == 1 && edits.isEmpty { return .creation }
        // No priority guessing if an archive somehow quotes the same ID
        // twice or across two journal kinds. Keep the event inspect-only.
        return nil
    }

    @MainActor static func linkedKind(event: ProjectActions.Event, model: ChatViewModel, root: ProjectFolderScope) -> Kind? {
        linkedKind(event: event, rootIdentity: root.identity,
                   batches: model.projectActions.batchRecords + model.projectActions.batchInspectionRecords,
                   creations: model.projectActions.creationRecords + model.projectActions.creationInspectionRecords)
    }

    @MainActor init(event: ProjectActions.Event, model: ChatViewModel, root: ProjectFolderScope) throws {
        guard let index = model.coding.index, index.root == root,
              let kind = Self.linkedKind(event: event, model: model, root: root), let record = event.transactionRecordID else {
            throw ProjectProblem("This exact linked recovery record is no longer available in the current project.")
        }
        self.kind = kind; eventID = event.id; recordID = record; self.root = root; snapshot = index.snapshot; session = model.current?.id
        try validate(model: model)
    }

    @MainActor func validate(model: ChatViewModel) throws {
        let work = model.coding, actions = model.projectActions
        let matching = actions.events.filter { $0.id == eventID }
        guard work.root == root, work.index?.snapshot == snapshot, model.current?.id == session,
              !work.reading, !work.workingSetChecking, !actions.waiting, !actions.busy,
              !model.isGenerating, !model.resetting, !model.changingProvider, !model.branchingChat,
              matching.count == 1, let event = matching.first, event.requestID == recordID, event.transactionRecordID == recordID,
              Self.linkedKind(event: event, model: model, root: root) == kind else {
            throw ProjectProblem("The original Activity event, recovery record or current project changed. Reopen Activity.")
        }
    }
}
