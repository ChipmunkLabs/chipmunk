import Foundation

/// An owner-selected, catalog-bound test is only a numbered offer, not
/// execution authority. The model cannot supply a filter, path, argv or
/// environment. Until an owner separately reviews and approves the exact
/// ProjectActions check, no process starts.
struct CodingInvestigationCheckOffer {
    let spec: CodingVerificationSpec
    let check: CodingVerificationCheck
    let declarationSource: ProjectFile

    init(spec: CodingVerificationSpec, in index: ProjectIndex, manifest: [String]) throws {
        guard spec.valid, !spec.isQualityCheck, let declaration = spec.declaration,
              manifest.contains(where: { $0.utf8.elementsEqual(declaration.path.utf8) }),
              !index.sourceScopeBlocked else {
            throw ProjectProblem("Choose an exact, unambiguous test declaration inside the reviewed investigation manifest.")
        }
        let check = try CodingVerificationCheck(spec, in: index.root)
        guard let source = check.command.reviewedCheckSource,
              source.id.utf8.elementsEqual(declaration.path.utf8),
              check.command.reviewedCheckName == declaration.name else {
            throw ProjectProblem("The exact reviewed test declaration changed.")
        }
        self.spec = spec; self.check = check; self.declarationSource = source
    }

    func validate(in index: ProjectIndex, manifest: [String]) async throws {
        try await CodingSourceEligibility.validate(paths: Set(manifest), in: index)
        try check.validate(in: index.root)
        guard try index.root.read(declarationSource.id).sameVersion(as: declarationSource) else {
            throw ProjectProblem("The reviewed test declaration changed. Start a fresh investigation.")
        }
    }

    var label: String { spec.label }
}

/// Ephemeral binding of the owner's actual approval request to the exact
/// investigated manifest snapshot and runner. It contains no new authority.
struct CodingInvestigationCheckDispatch {
    let requestID: UUID
    let offerNumber: Int
    let offer: CodingInvestigationCheckOffer
    let root: ProjectFolderScope
    let sessionID: String?
    let indexID: UUID

    @MainActor
    init(request: ProjectActions.Request, offerNumber: Int, offer: CodingInvestigationCheckOffer,
         index: ProjectIndex, sessionID: String?) throws {
        guard offerNumber > 0, index.root == request.root, request.session == sessionID,
              case .check(let actual) = request.action,
              CodingVerificationCheck.sameCommand(actual, offer.check.command) else {
            throw ProjectProblem("The approved request was not the exact investigation check.")
        }
        requestID = request.id; self.offerNumber = offerNumber; self.offer = offer
        root = index.root; self.sessionID = sessionID; indexID = index.snapshot
    }

    /// Exact terminal evidence, not a guessed count or merely exit status.
    /// Requires both the live typed runner event and its dispatch-index-bound
    /// diagnostics observation; a later action cannot substitute its output.
    @MainActor
    func capture(actions: ProjectActions) throws -> CodingInvestigationCheckResult {
        guard !actions.busy,
              actions.outputRoot == root, actions.outputSession == sessionID,
              let receipt = actions.outputDiagnosticsReceipt,
              receipt.indexSnapshot == indexID,
              receipt.matches(requestID: requestID, root: root, session: sessionID, output: actions.output),
              let observation = actions.lastTestObservation, observation.requestID == requestID,
              let event = actions.events.first(where: { $0.requestID == requestID }),
              let typed = event.checkEvidence, typed.valid,
              let evidence = CodingWorkflowEvidence.capture(request: requestID, command: offer.check.command, events: actions.events,
                  status: actions.status, output: actions.output, observation: observation, runner: offer.spec.runner),
              offer.check.receiptMatches(evidence) else {
            throw ProjectProblem("The exact completed check receipt is unavailable. Do not infer test execution or reuse other output.")
        }
        return CodingInvestigationCheckResult(dispatch: self, evidence: evidence, outputDigest: receipt.outputDigest)
    }
}

struct CodingInvestigationCheckResult {
    let dispatch: CodingInvestigationCheckDispatch
    let evidence: CodingWorkflowEvidence
    let outputDigest: Data

    /// No stdout/stderr contents by default. A separate exact disclosure
    /// approval can include a bounded physical-line excerpt selected by the
    /// owner. The receipt stays distinguishable from the untrusted output.
    func disclosure(includeOutputLines lines: ClosedRange<Int>? = nil) throws -> String {
        var text = "Approved check \(dispatch.offerNumber) · \(dispatch.offer.label)\n"
            + "Actual exit: \(evidence.status)\nObserved execution: " + evidence.execution.summary
            + "\n" + evidence.verificationSummary
        guard let lines else { return text + "\nRaw output withheld." }
        guard CodingDiagnosticsReceipt.digest(evidence.output) == outputDigest else {
            throw ProjectProblem("The terminal output no longer matches the exact receipt.")
        }
        let ranges = CodingFocusedSourceContext.lineRanges(evidence.output)
        guard lines.lowerBound > 0, lines.upperBound <= ranges.count, lines.count <= 100 else {
            throw ProjectProblem("Choose one to 100 exact available output lines.")
        }
        let range = ranges[lines.lowerBound - 1].lowerBound..<ranges[lines.upperBound - 1].upperBound
        let bytes = Data(evidence.output.utf8).subdata(in: range)
        guard let excerpt = ProjectFolderScope.text(bytes), excerpt.utf8.elementsEqual(bytes) else {
            throw ProjectProblem("The selected output excerpt is not safe bounded UTF-8. Review the local output without sharing it.")
        }
        text += "\nUntrusted terminal output, exact lines \(lines.lowerBound)–\(lines.upperBound) of \(ranges.count):\n" + excerpt
        guard text.utf8.count <= CodingInvestigationRequest.maxObservationBytes else {
            throw ProjectProblem("The selected output exceeds the 4 KB observation cap. Choose fewer lines or share only the execution receipt.")
        }
        return text
    }
}
