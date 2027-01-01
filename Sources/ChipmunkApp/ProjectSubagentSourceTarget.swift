import Foundation

/// A user-selected exact source location from a validated report. Report
/// owners construct this using a fresh read matched to original receipts;
/// no source text, command, or approval is carried into the parent sheet.
struct ProjectSubagentSourceTarget: Equatable, Sendable {
    let root: ProjectFolderScope
    let snapshot: UUID
    let session: String?
    let path: String
    let line: Int
    let version: CodingSourceVersion

    func validate(index: ProjectIndex, session: String?) throws -> ProjectEntry {
        guard root == index.root, snapshot == index.snapshot, self.session == session,
              ProjectFolderScope.permitted(path), CodingExactPath.same(version.path, path),
              let entry = index.entries.first(where: { CodingExactPath.same($0.id, path) && !$0.missing }) else {
            throw ProjectProblem("The reviewed source belongs to a different project index or chat.")
        }
        let current = try root.read(path)
        let count = max(1, current.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
        guard CodingSourceVersion(current) == version, (1...count).contains(line) else {
            throw ProjectProblem("The reviewed source version or line changed. Refresh the report before opening its location.")
        }
        return entry
    }
}

/// Owner-selected open-only provenance receipt. The event alone is not a
/// project scope. Both the exact event association and the private history
/// decision must still match the same origin and current project/provider.
struct ProjectSubagentActivityTarget: Equatable {
    let root: ProjectFolderScope
    let snapshot: UUID
    let session: String?
    let eventID: UUID
    let requestID: UUID
    let origin: ProjectSubagentCandidateOrigin

    @MainActor func validate(model: ChatViewModel, index: ProjectIndex) throws -> ProjectActions.Event {
        guard index.root == root, index.snapshot == snapshot, model.current?.id == session,
              let endpoint = model.endpoint, origin.scope == ProjectSubagentScope(root: root, endpoint: endpoint),
              let event = model.projectActions.events.first(where: { $0.id == eventID && $0.requestID == requestID && $0.candidateOrigin == origin }),
              model.subagentHistory.candidateDecision(requestID, in: origin.scope)?.origin == origin else {
            throw ProjectProblem("The linked candidate Activity receipt is no longer available in this exact project and report scope.")
        }
        return event
    }
}

/// A one-time handoff staged by the Subagents parent sheet, validated again
/// after it dismisses. Test discovery opens a local setup only. Source
/// navigation re-reads exact bytes and never sends a model request.
struct ProjectSubagentNavigationRequest: Identifiable {
    enum Action: Equatable {
        case discoverTests(CodingPaletteRequest)
        case source(ProjectSubagentSourceTarget)
        case activity(ProjectSubagentActivityTarget)
    }
    let id = UUID()
    let action: Action
    let root: ProjectFolderScope
    let snapshot: UUID
    let session: String?
    let route: ProjectSubagentScope
    let modelName: String

    @MainActor static func tests(model: ChatViewModel) throws -> Self {
        let command = try CodingPaletteRequest.capture(.discoverTests, model: model)
        return try .init(action: .discoverTests(command), model: model)
    }

    @MainActor static func source(_ target: ProjectSubagentSourceTarget, model: ChatViewModel) throws -> Self {
        try .init(action: .source(target), model: model)
    }

    @MainActor static func activity(_ target: ProjectSubagentActivityTarget, model: ChatViewModel) throws -> Self {
        try .init(action: .activity(target), model: model)
    }

    @MainActor private init(action: Action, model: ChatViewModel) throws {
        guard let index = model.coding.index, let endpoint = model.endpoint else {
            throw ProjectProblem("Open the original project and provider route.")
        }
        self.action = action; root = index.root; snapshot = index.snapshot; session = model.current?.id
        route = ProjectSubagentScope(root: root, endpoint: endpoint); modelName = model.selectedModel
        try validate(model: model)
    }

    @MainActor func validate(model: ChatViewModel) throws {
        guard let index = model.coding.index, let endpoint = model.endpoint,
              index.root == root, index.snapshot == snapshot, model.current?.id == session,
              ProjectSubagentScope(root: root, endpoint: endpoint) == route, model.selectedModel == modelName,
              !model.resetting, !model.changingProvider, !model.branchingChat, !model.isGenerating,
              !model.projectActions.busy, !model.projectActions.waiting, !model.coding.reading else {
            throw ProjectProblem("The project, chat or provider route changed. Reopen the report to navigate.")
        }
        switch action {
        case .discoverTests(let request):
            guard request.action == .discoverTests else { throw ProjectProblem("This report action cannot open other tools.") }
            try request.validate(model: model)
        case .source(let target): _ = try target.validate(index: index, session: session)
        case .activity(let target): _ = try target.validate(model: model, index: index)
        }
    }
}
