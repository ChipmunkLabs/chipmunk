import Foundation

// Only the Mac can project a workflow into a receipt. The companion
// shares the typed data and its display validation, never the commands.
extension CodingPortableReceipt.Purpose {
    init(spec: CodingVerificationSpec) {
        if !spec.isQualityCheck { self = .namedTest }
        else if spec.runner == .swiftBuild || spec.runner == .dotnetBuild { self = .buildOnly }
        else { self = .qualityOnly }
    }
}

extension CodingPortableReceipt.Check {
    init(spec: CodingVerificationSpec, command: String, evidence: CodingWorkflowEvidence?, attempted: Bool) {
        // No raw model output, selected filter, arbitrary runner name or
        // untrusted diagnostic string can enter the exported envelope.
        runner = spec.runner?.rawValue ?? "unsupported"
        purpose = CodingPortableReceipt.Purpose(spec: spec)
        sourceBound = spec.declaration != nil
        guard spec.valid, let evidence, evidence.command == command, spec.accepts(evidence.execution), evidence.execution.valid else {
            observation = attempted ? .receiptUnconfirmed : .notRun
            actualExit = nil; observedCount = nil; confirmed = false
            return
        }
        actualExit = evidence.status
        confirmed = spec.confirms(status: evidence.status, execution: evidence.execution)
        switch evidence.execution {
        case .positive(let count): observation = .testsObserved; observedCount = count
        case .noTests: observation = .noTests; observedCount = nil
        case .unconfirmed: observation = .testCountUnconfirmed; observedCount = nil
        case .buildOnly: observation = .buildOnly; observedCount = nil
        case .qualityOnly: observation = .qualityOnly; observedCount = nil
        case .reviewedSourceChanged: observation = .reviewedSourceChanged; observedCount = nil
        }
    }
}

extension CodingPortableReceipt {
    init(report: CodingWorkflowReport) {
        let rounds = report.rounds.enumerated().map { i, round in
            let input: Check?
            if let baseline = round.baseline {
                if i == 0 || baseline.command == report.command {
                    input = Check(spec: report.primarySpec, command: report.command, evidence: baseline, attempted: true)
                } else if let index = report.additionalCommands.firstIndex(of: baseline.command),
                          report.additionalSpecs.indices.contains(index) {
                    input = Check(spec: report.additionalSpecs[index], command: report.additionalCommands[index],
                                  evidence: baseline, attempted: true)
                } else { input = nil }
            } else { input = nil }
            let primary = Check(spec: report.primarySpec, command: report.command, evidence: round.verification,
                                attempted: round.verificationAttempted)
            let additional = report.additionalSpecs.enumerated().map { index, spec in
                let result = round.additional.indices.contains(index) ? round.additional[index] : nil
                return Check(spec: spec, command: report.additionalCommands[index],
                             evidence: result?.evidence, attempted: result != nil)
            }
            let editObserved = round.editOutcome == "Applied replacement contents observed in the selected files."
            return Round(number: i + 1, input: input, editedFileCount: round.edits.count, editObserved: editObserved,
                         primary: primary, additional: additional,
                         suiteConfirmed: (report.mode == .verifyOnly || editObserved) && primary.confirmed && additional.allSatisfy(\.confirmed))
        }
        self.init(schemaVersion: 1, kind: "chipmunk.workflow.receipt", historical: true, attested: false,
                  verificationOnly: report.mode == .verifyOnly,
                  editableFileCount: report.mode == .verifyOnly ? 0 : report.paths.count,
                  protectedFileCount: report.protectedPaths.count, selectedSourceCount: report.paths.count,
                  rounds: rounds)
    }
}
