import Foundation

/// Exact window-scoped inspection of a retained check receipt. A post-check
/// index refresh is normal; mappings remain those of the original receipt.
/// A later refresh while this sheet is open requires reopening Problems.
struct CodingDiagnosticsPresentation: Identifiable {
    let id = UUID()
    let root: ProjectFolderScope
    let currentSnapshot: UUID
    let session: String?
    let outputDigest: Data
    let observationID: UUID?
    let receipt: CodingDiagnosticsReceipt?
    let report: CodingDiagnosticsReport
    let status: String
    let groups: [CodingDiagnosticGroup]

    @MainActor init?(model: ChatViewModel, root: ProjectFolderScope) {
        let actions = model.projectActions
        guard let index = model.coding.index, index.root == root, !model.coding.reading, !model.coding.workingSetChecking, !actions.busy, !actions.waiting,
              actions.outputRoot == root, actions.outputSession == model.current?.id, !actions.output.isEmpty else { return nil }
        self.root = root; currentSnapshot = index.snapshot; session = model.current?.id
        outputDigest = CodingDiagnosticsReceipt.digest(actions.output)
        observationID = actions.lastTestObservation?.requestID
        if let captured = actions.outputDiagnosticsReceipt,
           captured.matches(requestID: observationID, root: root, session: session, output: actions.output) {
            receipt = captured; report = captured.report
            status = captured.status + "\n" + captured.observationSummary
        } else {
            receipt = nil
            // Partial/unconfirmed historical output must not obtain a new
            // inferred basename mapping from the current project index.
            report = CodingDiagnostics.parse(actions.output, rootPath: root.url.path, entries: [])
            if let observed = actions.lastTestObservation {
                status = "Exit \(observed.actualExit) · \(observed.commandLine)\nTerminal source receipt unavailable; inspect raw output and Activity."
            } else { status = "No normally completed check receipt. The captured output may be partial." }
        }
        groups = report.grouped
    }

    @MainActor func isCurrent(model: ChatViewModel) -> Bool {
        let actions = model.projectActions
        return model.coding.root == root && model.coding.index?.snapshot == currentSnapshot && model.current?.id == session &&
            !model.resetting && !model.changingProvider && !model.branchingChat &&
            !model.coding.reading && !model.coding.workingSetChecking && !actions.busy && !actions.waiting &&
            actions.outputRoot == root && actions.outputSession == session &&
            actions.lastTestObservation?.requestID == observationID &&
            actions.outputDiagnosticsReceipt?.requestID == receipt?.requestID &&
            actions.outputDiagnosticsReceipt?.report.id == receipt?.report.id &&
            actions.outputDiagnosticsReceipt?.indexSnapshot == receipt?.indexSnapshot &&
            outputDigest == CodingDiagnosticsReceipt.digest(actions.output)
    }

    var exportStatus: String {
        guard let receipt else { return status + "\nSource versions were not captured; locations remain unbound." }
        return status + "\nReceipt captured " + receipt.capturedAt.formatted(date: .abbreviated, time: .standard) +
            "\nSource fingerprints were captured after terminal output, not proof of execution bytes."
    }

    @MainActor func header(model: ChatViewModel) -> String {
        if let receipt {
            let later = model.projectActions.events.first?.requestID != receipt.requestID || model.projectActions.status != receipt.status
            return later ? "Previous completed check · later coding action recorded" : "Latest retained completed check · historical output"
        }
        return observationID == nil ? "Partial or unconfirmed output · no terminal receipt" : "Terminal check output · source receipt unavailable"
    }
}
