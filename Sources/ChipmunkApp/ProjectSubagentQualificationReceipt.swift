import Foundation
import ChipmunkCore

/// Local durable association for one explicitly reviewed candidate fixture.
/// This is actual runner evidence, not a test attestation or edit approval.
struct ProjectSubagentQualificationReceipt: Codable, Equatable, Identifiable {
    struct Source: Codable, Equatable {
        let version: ProjectSubagentSourceReceipt
        let bytes: Int
        let contentDigest: String
        init(_ file: ProjectFile) { version = .init(file); bytes = file.byteCount; contentDigest = IsolatedPythonLimits.digest(Data(file.text.utf8)) }
        var valid: Bool {
            ProjectSubagentQualificationExecution.validDigest(contentDigest) && version.valid && ProjectSubagentQualificationFixture.supportsFixturePath(version.path) &&
                (0...ProjectSubagentQualificationFixture.maxFileBytes).contains(bytes)
        }
    }
    struct Test: Codable, Equatable {
        let source: ProjectSubagentSourceReceipt
        let name: String
        let line: Int
        let executable: String
        let arguments: [String]
        let commandLine: String
        let isolatedSelection: IsolatedPythonSelection?
        let sourceContentDigest: String
        init(_ plan: ProjectSubagentQualificationPlan) {
            source = .init(plan.testSource); name = plan.test.name; line = plan.test.line
            executable = plan.commandExecutable; arguments = plan.commandArguments; commandLine = plan.commandLine
            isolatedSelection = plan.isolatedSelection
            sourceContentDigest = IsolatedPythonLimits.digest(Data(plan.testSource.text.utf8))
        }
        func valid(execution: ProjectSubagentQualificationExecution) -> Bool {
            guard source.valid, line > 0, ProjectSubagentQualificationExecution.validDigest(sourceContentDigest),
                  name.range(of: #"\Atest_[A-Za-z0-9_]{1,123}\z"#, options: .regularExpression) != nil,
                  commandLine.utf8.count <= 4096, execution.valid else { return false }
            if execution.isIsolated {
                guard let selection = isolatedSelection, selection.valid, selection.path.utf8.elementsEqual(source.path.utf8),
                      selection.method.utf8.elementsEqual(name.utf8), executable == "bundled-isolated-python", arguments.isEmpty else { return false }
                return execution.display(selection).utf8.elementsEqual(commandLine.utf8)
            }
            guard isolatedSelection == nil, executable == "/usr/bin/python3",
                  arguments.count == 10, Array(arguments.prefix(3)) == ["-I", "-B", "-c"] else { return false }
            let harness = IsolatedPythonLimits.digest(Data(arguments[3].utf8))
            // Previously shipped fixed harnesses remain historical receipts,
            // not current execution authority. Keep known version digests.
            let knownHarnesses = [CatalogPythonIdentity.harnessDigest, "6255370683bb88babaa787d1a6b574a26211209c17bd48fdfde755adac36d159"]
            guard knownHarnesses.contains(harness),
                  arguments[4] == ".", arguments[5].utf8.elementsEqual(source.path.utf8),
                  IsolatedPythonLimits.validIdentifier(arguments[6]), arguments[7].utf8.elementsEqual(name.utf8),
                  arguments[9] == sourceContentDigest, arguments[8] == CatalogPythonIdentity.markerID(sourceContentDigest) else { return false }
            let display = executable + " -I -B [fixed exact unittest harness, SHA-256 " + String(harness.prefix(12)) + "…] " +
                source.path + "::" + arguments[6] + "." + name
            return display.utf8.elementsEqual(commandLine.utf8)
        }
    }
    struct Claim: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let kind: ProjectSubagentQualificationRun.Kind
        let claimedAt: Date
        /// App-computed exact selected byte manifest, route and test binding.
        /// This is a durable dispatch receipt, not a worker signature.
        let payloadDigest: String
        fileprivate init(id: UUID, kind: ProjectSubagentQualificationRun.Kind, now: Date, payloadDigest: String) {
            self.id = id; self.kind = kind; claimedAt = now; self.payloadDigest = payloadDigest
        }
    }
    enum Phase: String, Codable {
        case prepared, baselineRunning, baselineComplete, candidateRunning, finished, stopped, interrupted
        var active: Bool { self == .prepared || self == .baselineRunning || self == .baselineComplete || self == .candidateRunning }
    }

    let id: UUID
    let origin: ProjectSubagentCandidateOrigin
    let sources: [Source]
    let test: Test
    let execution: ProjectSubagentQualificationExecution
    let created: Date
    var updated: Date
    var phase: Phase
    let ownerApprovedExecution: Bool
    var claims: [Claim]
    var runs: [ProjectSubagentQualificationRun]
    var issue: String?

    init(plan: ProjectSubagentQualificationPlan, now: Date = Date()) throws {
        id = plan.id; origin = plan.fixture.origin; sources = plan.fixture.sources.map(Source.init)
        test = .init(plan); execution = plan.execution; created = now; updated = now; phase = .prepared
        ownerApprovedExecution = true; claims = []; runs = []; issue = nil
        guard valid else { throw ProjectProblem("The exact reviewed qualification receipt is invalid.") }
    }

    var valid: Bool {
        guard origin.valid, ownerApprovedExecution, execution.valid, test.valid(execution: execution),
              (1...ProjectSubagentQualificationFixture.maxFiles).contains(sources.count), sources.allSatisfy(\.valid),
              Set(sources.map { Data($0.version.path.utf8) }).count == sources.count,
              sources.reduce(0, { $0 + $1.bytes + $1.version.path.utf8.count }) <= ProjectSubagentQualificationFixture.maxBytes,
              origin.sources.allSatisfy({ expected in sources.contains(where: { $0.version == expected }) }),
              origin.changes.allSatisfy({ ($0.path as NSString).pathExtension.lowercased() == "py" && $0.replacementBytes <= ProjectSubagentQualificationFixture.maxFileBytes }),
              sources.reduce(0, { sum, source in sum + (origin.changes.first(where: { $0.path.utf8.elementsEqual(source.version.path.utf8) })?.replacementBytes ?? source.bytes) + source.version.path.utf8.count }) <= ProjectSubagentQualificationFixture.maxBytes,
              sources.contains(where: { $0.version == test.source && $0.contentDigest == test.sourceContentDigest }),
              (!execution.isIsolated || sources.allSatisfy({ IsolatedPythonLimits.safePath($0.version.path) })),
              !origin.changes.contains(where: { $0.path.utf8.elementsEqual(test.source.path.utf8) }),
              claims.count <= 2, runs.count <= claims.count, Set(claims.map(\.id)).count == claims.count,
              claims.map(\.kind) == Array(ProjectSubagentQualificationRun.Kind.allCases.prefix(claims.count)),
              (Date.distantPast...Date.distantFuture).contains(created), (Date.distantPast...Date.distantFuture).contains(updated),
              updated >= created, claims.allSatisfy({ $0.claimedAt >= created && $0.claimedAt <= updated && $0.payloadDigest == payloadDigest(kind: $0.kind, claimID: $0.id) }),
              zip(claims, claims.dropFirst()).allSatisfy({ lhs, rhs in lhs.claimedAt <= rhs.claimedAt }),
              zip(claims, runs).allSatisfy({ claim, run in
                  run.valid && run.id == claim.id && run.kind == claim.kind && run.started >= claim.claimedAt && run.finished <= updated
              }), (issue?.utf8.count ?? 0) <= 4096 else { return false }
        for run in runs {
            if execution.isIsolated {
                guard run.trustedProof == nil, let selection = test.isolatedSelection else { return false }
                if let proof = run.isolatedProof {
                    guard proof.matches(execution: execution, claimID: run.id), proof.exitCode == run.actualExit,
                          proof.changedPaths.allSatisfy({ path in sources.contains(where: { $0.version.path.utf8.elementsEqual(path.utf8) }) }),
                          run.fixtureUnchanged == (proof.outcome == .exited && proof.changedPaths.isEmpty),
                          (run.observation == .executedOne) == proof.verified(selection: selection, sourceDigest: test.sourceContentDigest),
                          (run.cleanupIssue == nil) == proof.cleanupConfirmed else { return false }
                } else if run.actualExit != nil || run.observation == .executedOne || run.fixtureUnchanged { return false }
            } else {
                guard run.isolatedProof == nil, test.arguments.count == 10 else { return false }
                if let proof = run.trustedProof {
                    guard proof.qualificationMatchesTrusted(path: test.source.path, suite: test.arguments[6], method: test.name,
                            digest: test.sourceContentDigest) else { return false }
                    if run.observation == .executedOne && !proof.qualificationVerified(exit: run.actualExit) { return false }
                } else if run.observation == .executedOne { return false }
            }
        }
        if claims.count == 2 {
            guard let baseline = runs.first, baseline.kind == .baseline, baseline.comparableObservation,
                  baseline.finished <= claims[1].claimedAt else { return false }
        }
        switch phase {
        case .prepared: return claims.isEmpty && runs.isEmpty && issue == nil
        case .baselineRunning: return claims.count == 1 && runs.isEmpty && issue == nil
        case .baselineComplete: return claims.count == 1 && runs.count == 1 && runs[0].comparableObservation && issue == nil
        case .candidateRunning: return claims.count == 2 && runs.count == 1 && issue == nil
        case .finished: return claims.count == 2 && runs.count == 2 && runs[1].actualExit != nil && issue == nil
        case .stopped, .interrupted: return issue != nil
        }
    }

    var activeClaim: Claim? { claims.count > runs.count && (phase == .baselineRunning || phase == .candidateRunning) ? claims.last : nil }

    func matches(_ plan: ProjectSubagentQualificationPlan) -> Bool {
        id == plan.id && origin == plan.fixture.origin && sources == plan.fixture.sources.map(Source.init) && test == Test(plan) && execution == plan.execution
    }

    mutating func claim(_ kind: ProjectSubagentQualificationRun.Kind, now: Date = Date()) throws -> Claim {
        guard (kind == .baseline && phase == .prepared) || (kind == .candidate && phase == .baselineComplete) else {
            throw ProjectProblem("This fixture run was already claimed, stopped, or is not the next approved verification step.")
        }
        let claimID = UUID()
        let claimed = Claim(id: claimID, kind: kind, now: max(now, updated), payloadDigest: payloadDigest(kind: kind, claimID: claimID))
        claims.append(claimed); updated = claimed.claimedAt
        phase = kind == .baseline ? .baselineRunning : .candidateRunning
        guard valid else { throw ProjectProblem("A durable fixture process claim could not be validated.") }
        return claimed
    }

    private func payloadDigest(kind: ProjectSubagentQualificationRun.Kind, claimID: UUID) -> String {
        var bytes = Data()
        func append(_ field: String) {
            bytes.append(Data(String(field.utf8.count).utf8)); bytes.append(0)
            bytes.append(Data(field.utf8)); bytes.append(0)
        }
        append("chipmunk-qualification-payload-v1")
        append(claimID.uuidString.lowercased()); append(kind.rawValue)
        append(origin.reviewID.uuidString.lowercased()); append(origin.resultID.uuidString.lowercased())
        append(execution.label)
        if case .isolatedPython(let version, let runtime, let digest) = execution { append(String(version)); append(runtime); append(digest) }
        append(test.source.path); append(String(test.line)); append(test.name); append(test.sourceContentDigest)
        append(test.isolatedSelection?.suite ?? ""); append(test.commandLine)
        for source in sources {
            append(source.version.path)
            if kind == .candidate, let changed = origin.changes.first(where: { $0.path.utf8.elementsEqual(source.version.path.utf8) }) {
                append(String(changed.replacementBytes))
                append(changed.replacementDigest.map { String(format: "%02x", $0) }.joined())
            } else { append(String(source.bytes)); append(source.contentDigest) }
        }
        return IsolatedPythonLimits.digest(bytes)
    }

    mutating func complete(_ claim: Claim, result: ProjectSubagentQualificationRun) throws {
        guard activeClaim == claim, result.id == claim.id, result.kind == claim.kind,
              result.started >= claim.claimedAt, result.valid else {
            throw ProjectProblem("The actual fixture process result does not match its recorded claim.")
        }
        runs.append(result); updated = max(updated, result.finished, Date())
        if claim.kind == .baseline && result.comparableObservation { phase = .baselineComplete }
        else if claim.kind == .candidate && result.actualExit != nil { phase = .finished }
        else {
            phase = .stopped
            issue = claim.kind == .baseline
                ? "No confirmed exact baseline observation; the second process was not run. " + result.label
                : "Qualification stopped before a terminal candidate process observation. " + result.label
            issue = issue.map { String(decoding: $0.utf8.prefix(4093), as: UTF8.self) }
        }
        guard valid else { throw ProjectProblem("The exact fixture process result could not be retained.") }
    }

    mutating func stop(_ reason: String, interrupted: Bool) {
        guard phase.active else { return }
        phase = interrupted ? .interrupted : .stopped
        issue = String(decoding: reason.utf8.prefix(4093), as: UTF8.self)
        updated = max(updated, Date())
    }

    var comparison: String {
        guard let before = runs.first, let after = runs.last, runs.count == 2,
              before.comparableObservation, after.comparableObservation else {
            return "No confirmed two-fixture comparison. Inspect the actual retained process evidence."
        }
        if before.actualExit != 0 && after.verifiedPass {
            return "Observed the reviewed single unittest change from nonzero exit in the baseline copy to zero exit in the candidate copy."
        }
        if before.verifiedPass && after.verifiedPass { return "Both private copies observed the selected unittest pass; no failing baseline was reproduced." }
        if before.verifiedPass && after.actualExit != 0 { return "Observed a selected-test regression in the candidate copy." }
        return "The selected unittest did not establish a baseline-failure to candidate-pass change."
    }

    var report: String {
        var parts = ["# Private fixture qualification", "Candidate: \(origin.reviewID.uuidString) · \(origin.resultID.uuidString)",
                     "Execution mode: " + execution.label, execution.warning,
                     "Selected unittest: \(test.source.path):\(test.line) · \(test.name)", "Approved executable and arguments: " + test.commandLine,
                     "Reviewed copied paths: " + sources.map { $0.version.path }.joined(separator: ", "),
                     "Status: " + phase.rawValue + " · " + comparison,
                     "Only these selected private fixtures were compared. No app-managed edit was applied to the real project. The result does not establish full-project correctness or attest to hostile code."]
        if let issue { parts.append(issue) }
        for claim in claims {
            if let run = runs.first(where: { $0.id == claim.id }) {
                var text = "## \(run.kind.rawValue.capitalized) · " + run.label + "\nActual exit: " + (run.actualExit.map(String.init) ?? "not observed")
                text += "\nApproved payload digest: " + claim.payloadDigest
                text += "\nExact copied fixture sources unchanged: \(run.fixtureUnchanged) · selected original source versions unchanged: \(run.originalReviewedSourcesUnchanged)"
                if let proof = run.isolatedProof {
                    text += "\nRestricted worker: " + proof.runtime + " · " + proof.outcome.rawValue + " · exact runtime digest " + proof.runtimeDigest
                    if !proof.changedPaths.isEmpty { text += "\nChanged private fixture paths: " + proof.changedPaths.joined(separator: ", ") }
                }
                if let proof = run.trustedProof {
                    text += "\nTrusted fixed harness receipt: " + proof.path + "::" + proof.suite + "." + proof.method + " · tested count " + String(proof.testsRun)
                }
                if let cleanup = run.cleanupIssue { text += "\n" + cleanup }
                if !run.outputExcerpt.isEmpty { text += "\n\n" + run.outputExcerpt + (run.outputClipped ? "\n[Output excerpt clipped; original output digest retained.]" : "") }
                parts.append(text)
            } else { parts.append("## \(claim.kind.rawValue.capitalized)\nProcess claim retained; it may have run. No terminal result or automatic replay.") }
        }
        return parts.joined(separator: "\n\n")
    }
}

extension ProjectSubagentQualificationRun {
    var comparableObservation: Bool {
        actualExit != nil && observation == .executedOne && observedCount == 1 && fixtureUnchanged &&
            originalReviewedSourcesUnchanged && contextUnchanged && issue == nil && cleanupIssue == nil
    }
}
