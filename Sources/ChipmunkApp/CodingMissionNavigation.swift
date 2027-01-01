import Foundation

/// The Mission sheet prepares a user-selected setup or history inspection,
/// not a model call, command or approval. Bind each handoff to the window's
/// current project/index/chat/provider and validate again after dismissal.
struct CodingMissionPresentation: Identifiable {
    let id = UUID()
    let index: ProjectIndex
    let session: String?
    let route: ProjectSubagentScope?
    let modelName: String

    @MainActor init?(model: ChatViewModel) {
        guard let index = model.coding.index else { return nil }
        self.index = index; session = model.current?.id
        route = model.endpoint.map { ProjectSubagentScope(root: index.root, endpoint: $0) }
        modelName = model.selectedModel
    }

    @MainActor func validate(model: ChatViewModel) throws {
        guard model.coding.root == index.root, model.coding.index?.snapshot == index.snapshot,
              model.current?.id == session,
              model.endpoint.map({ ProjectSubagentScope(root: index.root, endpoint: $0) }) == route,
              model.selectedModel == modelName, !model.resetting, !model.changingProvider, !model.branchingChat,
              !model.coding.reading, !model.projectActions.waiting, !model.projectActions.busy, !model.isGenerating else {
            throw ProjectProblem("The project, chat, provider or current activity changed. Reopen Mission before inspecting a task.")
        }
    }
}

struct CodingMissionNavigationRequest: Identifiable {
    enum Destination {
        case guided(ProjectCodePlanHandoff)
        case candidate(ProjectCodePlanHandoff)
        case recovery(ProjectTaskBoardRequest)
        case candidateHistory(ProjectTaskBoardRequest, resultID: UUID)
    }
    let id = UUID()
    let presentation: CodingMissionPresentation
    let destination: Destination

    @MainActor init(presentation: CodingMissionPresentation, destination: Destination, model: ChatViewModel) throws {
        self.presentation = presentation; self.destination = destination
        try validate(model: model)
    }

    @MainActor static func recovery(_ recordID: UUID, presentation: CodingMissionPresentation, model: ChatViewModel) throws -> Self {
        let request = try historyRequest(recordID: recordID, kind: .guided, presentation: presentation, model: model)
        return try Self(presentation: presentation, destination: .recovery(request), model: model)
    }

    @MainActor static func candidateHistory(_ reportID: UUID, resultID: UUID,
                                             presentation: CodingMissionPresentation, model: ChatViewModel) throws -> Self {
        let request = try historyRequest(recordID: reportID, kind: .subagents, presentation: presentation, model: model)
        return try Self(presentation: presentation, destination: .candidateHistory(request, resultID: resultID), model: model)
    }

    @MainActor private static func historyRequest(recordID: UUID, kind: ProjectTaskBoardEntry.Kind,
                                                  presentation: CodingMissionPresentation, model: ChatViewModel) throws -> ProjectTaskBoardRequest {
        try presentation.validate(model: model)
        guard let board = ProjectTaskBoardPresentation(model: model),
              let entry = ProjectTaskBoardSnapshot(model: model, root: presentation.index.root).entries.first(where: {
                  $0.id.kind == kind && $0.id.record == recordID
              }) else {
            throw ProjectProblem("The linked saved record is unavailable in this exact project and provider scope.")
        }
        return try ProjectTaskBoardRequest(entry: entry, presentation: board, model: model)
    }

    @MainActor func validate(model: ChatViewModel) throws {
        try presentation.validate(model: model)
        guard let index = model.coding.index else { throw ProjectProblem("Open the original project first.") }
        switch destination {
        case .guided(let handoff), .candidate(let handoff):
            try handoff.validate(in: index)
        case .recovery(let request):
            guard request.entry.id.kind == .guided else { throw ProjectProblem("This link is not a saved Guided checkpoint.") }
            try request.validate(model: model)
        case .candidateHistory(let request, let resultID):
            try request.validate(model: model)
            guard request.entry.id.kind == .subagents, let scope = request.route,
                  let record = model.subagentHistory.report(request.entry.id.record, in: scope),
                  record.results.contains(where: { $0.id == resultID && $0.state == .complete && $0.candidate?.accepted == true }) else {
                throw ProjectProblem("The linked accepted candidate no longer exists in the exact saved report.")
            }
        }
    }
}
