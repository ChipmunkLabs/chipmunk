import Foundation
import ChipmunkCore

/// Owner-approved independent alternatives for the same exact original
/// fixture. Only the bundled restricted worker is available for a matrix.
/// This does not grant any edit or allow one candidate to see another.
struct ProjectSubagentQualificationMatrixPlan: Identifiable {
    static let maximumAlternatives = 4
    let id: UUID
    let plans: [ProjectSubagentQualificationPlan]
    let expires: Date
    var baselinePlan: ProjectSubagentQualificationPlan { plans[0] }
    var scope: ProjectSubagentScope { baselinePlan.fixture.scope }
    var count: Int { plans.count + 1 }

    @MainActor
    init(_ plans: [ProjectSubagentQualificationPlan], now: Date = Date()) throws {
        guard (2...Self.maximumAlternatives).contains(plans.count), let first = plans.first,
              first.execution.isIsolated, first.execution.valid, first.isolatedSelection?.valid == true,
              Set(plans.map(\.id)).count == plans.count,
              Set(plans.map { $0.fixture.origin.resultID }).count == plans.count,
              let expiry = plans.map(\.expires).min(), now < expiry else {
            throw ProjectProblem("Review two to four distinct restricted-worker alternatives with an exact untouched test first.")
        }
        let sources = first.fixture.sources.map(ProjectSubagentQualificationReceipt.Source.init)
        let test = ProjectSubagentQualificationReceipt.Test(first)
        guard plans.allSatisfy({ plan in
            plan.fixture.root == first.fixture.root && plan.fixture.indexID == first.fixture.indexID &&
                plan.fixture.session == first.fixture.session && plan.fixture.scope == first.fixture.scope &&
                plan.fixture.origin.reviewID == first.fixture.origin.reviewID &&
                plan.fixture.sources.map(ProjectSubagentQualificationReceipt.Source.init) == sources &&
                ProjectSubagentQualificationReceipt.Test(plan) == test && plan.execution == first.execution &&
                !CodingExactPath.contains(plan.fixture.changedPaths, first.testSource.id)
        }) else {
            throw ProjectProblem("The alternatives must use exactly the same reviewed source versions, named test and restricted runtime. A differing fixture cannot be compared as one baseline.")
        }
        id = UUID(); self.plans = plans; expires = expiry
        _ = try ProjectSubagentQualificationMatrixReceipt(plan: self, now: now)
    }

    func plan(at step: Int) -> ProjectSubagentQualificationPlan? {
        guard (0..<count).contains(step) else { return nil }
        return plans[max(0, step - 1)]
    }
    @MainActor
    func validate(history: ProjectSubagentHistory, index: ProjectIndex, scope: ProjectSubagentScope,
                  session: String?, now: Date = Date()) throws {
        guard now < expires else { throw ProjectProblem("The matrix review expired. Review the entire exact fixture again.") }
        for plan in plans { try plan.validate(history: history, index: index, scope: scope, session: session, now: now) }
    }
}

/// Actual durable process receipts for one shared private baseline and
/// independent alternative copies. A claim without a returned proof is never
/// represented as an exit, pass, or permission to replay.
struct ProjectSubagentQualificationMatrixReceipt: Codable, Equatable, Identifiable {
    struct Alternative: Codable, Equatable, Identifiable {
        var id: UUID { origin.resultID }
        let planID: UUID
        let origin: ProjectSubagentCandidateOrigin
        init(_ plan: ProjectSubagentQualificationPlan) { planID = plan.id; origin = plan.fixture.origin }
    }
    struct Claim: Codable, Equatable, Identifiable {
        let id: UUID
        let step: Int
        let claimedAt: Date
        let payloadDigest: String
        var kind: ProjectSubagentQualificationRun.Kind { step == 0 ? .baseline : .candidate }
    }
    enum Phase: String, Codable {
        case prepared, running, available, finished, stopped, interrupted
        var active: Bool { self == .prepared || self == .running || self == .available }
    }
    let id: UUID
    let alternatives: [Alternative]
    let sources: [ProjectSubagentQualificationReceipt.Source]
    let test: ProjectSubagentQualificationReceipt.Test
    let execution: ProjectSubagentQualificationExecution
    let created: Date
    let ownerApproved: Bool
    var updated: Date
    var phase: Phase
    var claims: [Claim]
    var runs: [ProjectSubagentQualificationRun]
    var issue: String?
    var scope: ProjectSubagentScope { alternatives[0].origin.scope }
    var reviewID: UUID { alternatives[0].origin.reviewID }
    var count: Int { alternatives.count + 1 }
    var activeClaim: Claim? { phase == .running && claims.count == runs.count + 1 ? claims.last : nil }

    init(plan: ProjectSubagentQualificationMatrixPlan, now: Date = Date()) throws {
        id = plan.id; alternatives = plan.plans.map(Alternative.init)
        sources = plan.baselinePlan.fixture.sources.map(ProjectSubagentQualificationReceipt.Source.init)
        test = .init(plan.baselinePlan); execution = plan.baselinePlan.execution
        created = now; updated = now; ownerApproved = true
        phase = .prepared; claims = []; runs = []; issue = nil
        guard valid else { throw ProjectProblem("The exact matrix receipt is invalid.") }
    }

    func matches(_ plan: ProjectSubagentQualificationMatrixPlan) -> Bool {
        id == plan.id && alternatives == plan.plans.map(Alternative.init) &&
            sources == plan.baselinePlan.fixture.sources.map(ProjectSubagentQualificationReceipt.Source.init) &&
            test == .init(plan.baselinePlan) && execution == plan.baselinePlan.execution
    }
    func matches(_ record: ProjectSubagentRecord) -> Bool {
        valid && alternatives.allSatisfy { $0.origin.matches(record) }
    }

    /// Matrix-specific dispatch digest includes the immutable matrix, slot,
    /// exact original or replacement bytes manifest, runtime and selector.
    private func payloadDigest(step: Int, claimID: UUID) -> String? {
        guard (0..<count).contains(step), let first = alternatives.first,
              let selection = test.isolatedSelection,
              case .isolatedPython(let version, let runtime, let digest) = execution else { return nil }
        var data = Data()
        func append(_ field: String) {
            data.append(Data(String(field.utf8.count).utf8)); data.append(0)
            data.append(Data(field.utf8)); data.append(0)
        }
        append("chipmunk-restricted-candidate-matrix-v1")
        append(id.uuidString.lowercased()); append(claimID.uuidString.lowercased()); append(String(step))
        append(first.origin.reviewID.uuidString.lowercased())
        if step > 0 { append(alternatives[step - 1].origin.resultID.uuidString.lowercased()) }
        append(String(version)); append(runtime); append(digest)
        append(selection.path); append(selection.suite); append(selection.method); append(String(test.line)); append(test.sourceContentDigest)
        for source in sources {
            append(source.version.path)
            if step > 0, let change = alternatives[step - 1].origin.changes.first(where: {
                $0.path.utf8.elementsEqual(source.version.path.utf8)
            }) {
                append(String(change.replacementBytes)); append(change.replacementDigest.map { String(format: "%02x", $0) }.joined())
            } else { append(String(source.bytes)); append(source.contentDigest) }
        }
        return IsolatedPythonLimits.digest(data)
    }

    private func permitsNext(after run: ProjectSubagentQualificationRun) -> Bool {
        // A noncomparable candidate (e.g. import failure or private file
        // mutation) can remain unknown while other independent approved
        // copies run, but only with actual exact worker/cleanup proof and
        // unchanged original authority. An uncertain worker is a stop.
        run.originalReviewedSourcesUnchanged && run.contextUnchanged && run.cleanupIssue == nil &&
            run.isolatedProof?.cleanupConfirmed == true && run.isolatedProof?.outcome == .exited && run.actualExit != nil
    }

    private func validAlternative(_ alternative: Alternative, original: ProjectSubagentCandidateOrigin) -> Bool {
        let origin = alternative.origin
        guard origin.valid, origin.scope == original.scope, origin.reviewID == original.reviewID,
              origin.sources == original.sources,
              origin.sources.allSatisfy({ expected in sources.contains(where: { $0.version == expected }) }),
              !origin.changes.contains(where: { $0.path.utf8.elementsEqual(test.source.path.utf8) }),
              origin.changes.allSatisfy({ ($0.path as NSString).pathExtension.lowercased() == "py" &&
                  $0.replacementBytes <= ProjectSubagentQualificationFixture.maxFileBytes }) else { return false }
        let bytes = sources.reduce(0) { sum, source in
            let changed = origin.changes.first(where: { $0.path.utf8.elementsEqual(source.version.path.utf8) })
            return sum + (changed?.replacementBytes ?? source.bytes) + source.version.path.utf8.count
        }
        return bytes <= ProjectSubagentQualificationFixture.maxBytes
    }

    var valid: Bool {
        guard (2...ProjectSubagentQualificationMatrixPlan.maximumAlternatives).contains(alternatives.count),
              let first = alternatives.first,
              Set(alternatives.map(\.id)).count == alternatives.count,
              Set(alternatives.map(\.planID)).count == alternatives.count,
              ownerApproved, execution.isIsolated, execution.valid, test.valid(execution: execution),
              let selection = test.isolatedSelection,
              (1...ProjectSubagentQualificationFixture.maxFiles).contains(sources.count), sources.allSatisfy(\.valid),
              Set(sources.map { Data($0.version.path.utf8) }).count == sources.count,
              sources.allSatisfy({ IsolatedPythonLimits.safePath($0.version.path) }),
              sources.reduce(0, { $0 + $1.bytes + $1.version.path.utf8.count }) <= ProjectSubagentQualificationFixture.maxBytes,
              sources.contains(where: { $0.version == test.source && $0.contentDigest == test.sourceContentDigest }),
              alternatives.allSatisfy({ validAlternative($0, original: first.origin) }),
              claims.count <= count, runs.count <= claims.count, claims.count <= runs.count + 1,
              Set(claims.map(\.id)).count == claims.count,
              claims.map(\.step) == Array(0..<claims.count),
              (Date.distantPast...Date.distantFuture).contains(created), (Date.distantPast...Date.distantFuture).contains(updated),
              updated >= created, (issue?.utf8.count ?? 0) <= 4096,
              claims.allSatisfy({ $0.claimedAt >= created && $0.claimedAt <= updated && $0.payloadDigest == payloadDigest(step: $0.step, claimID: $0.id) }),
              zip(claims, claims.dropFirst()).allSatisfy({ lhs, rhs in lhs.claimedAt <= rhs.claimedAt }) else { return false }
        for (claim, run) in zip(claims, runs) {
            guard run.valid, run.id == claim.id, run.kind == claim.kind,
                  run.started >= claim.claimedAt, run.finished <= updated, run.trustedProof == nil else { return false }
            if let proof = run.isolatedProof {
                guard proof.matches(execution: execution, claimID: run.id), proof.exitCode == run.actualExit,
                      proof.changedPaths.allSatisfy({ path in sources.contains(where: { $0.version.path.utf8.elementsEqual(path.utf8) }) }),
                      run.fixtureUnchanged == (proof.outcome == .exited && proof.changedPaths.isEmpty),
                      (run.observation == .executedOne) == proof.verified(selection: selection, sourceDigest: test.sourceContentDigest),
                      (run.cleanupIssue == nil) == proof.cleanupConfirmed else { return false }
            } else if run.actualExit != nil || run.observation == .executedOne || run.fixtureUnchanged { return false }
        }
        if claims.count > 1 {
            guard let baseline = runs.first, baseline.comparableObservation else { return false }
            for predecessor in 0..<(claims.count - 1) {
                guard runs.indices.contains(predecessor), permitsNext(after: runs[predecessor]),
                      runs[predecessor].finished <= claims[predecessor + 1].claimedAt else { return false }
            }
        }
        switch phase {
        case .prepared: return claims.isEmpty && runs.isEmpty && issue == nil
        case .running: return claims.count == runs.count + 1 && issue == nil
        case .available:
            guard claims.count == runs.count, !runs.isEmpty, runs.count < count, issue == nil, let last = runs.last else { return false }
            return permitsNext(after: last) && (runs.count > 1 || last.comparableObservation)
        case .finished: return claims.count == count && runs.count == count && issue == nil && runs.last.map(permitsNext) == true
        case .stopped, .interrupted: return issue != nil
        }
    }

    mutating func claimNext(now: Date = Date()) throws -> Claim {
        guard valid, phase == .prepared || phase == .available, runs.count == claims.count, runs.count < count else {
            throw ProjectProblem("The matrix step is already claimed, stopped or complete. No process can be replayed.")
        }
        let nextID = UUID(), step = runs.count
        guard let digest = payloadDigest(step: step, claimID: nextID) else { throw ProjectProblem("The exact matrix payload is unavailable.") }
        let claim = Claim(id: nextID, step: step, claimedAt: max(now, updated), payloadDigest: digest)
        claims.append(claim); updated = claim.claimedAt; phase = .running
        guard valid else { throw ProjectProblem("The durable matrix process claim is invalid.") }
        return claim
    }
    mutating func complete(_ claim: Claim, result: ProjectSubagentQualificationRun) throws {
        guard activeClaim == claim, result.id == claim.id, result.kind == claim.kind, result.valid,
              result.started >= claim.claimedAt else { throw ProjectProblem("The returned worker receipt does not match its active matrix claim.") }
        runs.append(result); updated = max(updated, result.finished, Date())
        if permitsNext(after: result) && (claim.step > 0 || result.comparableObservation) {
            phase = runs.count == count ? .finished : .available
        } else {
            phase = .stopped
            issue = claim.step == 0 ? "No confirmed exact baseline; no alternatives were run." : "The exact worker, cleanup or original source authority could not be confirmed; no further variants ran."
        }
        guard valid else { throw ProjectProblem("The actual matrix result could not be retained safely.") }
    }
    mutating func stop(_ reason: String, interrupted: Bool) {
        guard phase.active else { return }
        phase = interrupted ? .interrupted : .stopped
        issue = String(decoding: reason.utf8.prefix(4093), as: UTF8.self); updated = max(updated, Date())
    }

    func status(at step: Int) -> String {
        guard (0..<count).contains(step) else { return "Unavailable" }
        guard runs.indices.contains(step) else {
            return claims.indices.contains(step) ? "Claim recorded · no terminal proof" : "Not dispatched"
        }
        let run = runs[step]
        if step == 0 { return run.label }
        guard let baseline = runs.first, baseline.comparableObservation, run.comparableObservation else { return "Exact comparison not confirmed · " + run.label }
        if baseline.actualExit != 0 && run.verifiedPass { return "Observed selected-test improvement · baseline nonzero → candidate zero" }
        if baseline.verifiedPass && run.verifiedPass { return "Both copies observed the selected unittest pass" }
        if baseline.verifiedPass && run.actualExit != 0 { return "Observed selected-test regression" }
        return "No baseline-failure to candidate-pass change established"
    }
    var report: String {
        var parts = ["# Independent private candidate matrix", "Execution: " + execution.label, execution.warning,
                     "Exact unchanged test: \(test.source.path):\(test.line) · \(test.name)",
                     "Reviewed fixture: " + sources.map { $0.version.path }.joined(separator: ", "),
                     "Status: " + phase.rawValue,
                     "One baseline and separate original-based variants. No candidate ranking, merge, edit approval or full-project correctness claim."]
        if let issue { parts.append(issue) }
        for step in 0..<count {
            let title = step == 0 ? "Shared baseline" : "Candidate " + alternatives[step - 1].id.uuidString
            var entry = "## " + title + "\n" + status(at: step)
            if claims.indices.contains(step) { entry += "\nExact approved payload SHA-256: " + claims[step].payloadDigest }
            if runs.indices.contains(step) {
                let run = runs[step]
                entry += "\nActual exit: " + (run.actualExit.map(String.init) ?? "not observed")
                entry += "\nPrivate selected bytes unchanged: " + String(run.fixtureUnchanged) + " · original versions unchanged: " + String(run.originalReviewedSourcesUnchanged) + " · context unchanged: " + String(run.contextUnchanged)
                if let proof = run.isolatedProof {
                    entry += "\nActual worker " + proof.runtime + " · " + proof.outcome.rawValue + " · cleanup confirmed " + String(proof.cleanupConfirmed) + " · runtime SHA-256 " + proof.runtimeDigest
                    if let test = proof.receipt { entry += "\nObserved test: " + test.path + "::" + test.suite + "." + test.method + " · count " + String(test.testsRun) }
                    if !proof.changedPaths.isEmpty { entry += "\nChanged private paths: " + proof.changedPaths.joined(separator: ", ") }
                }
                if let cleanup = run.cleanupIssue { entry += "\n" + cleanup }
                if let digest = run.outputDigest { entry += "\nReturned output SHA-256: " + digest.map { String(format: "%02x", $0) }.joined() }
                if !run.outputExcerpt.isEmpty { entry += "\n\n" + run.outputExcerpt + (run.outputClipped ? "\n[Output excerpt clipped; exact output digest retained.]" : "") }
            }
            parts.append(entry)
        }
        return parts.joined(separator: "\n\n")
    }
}
