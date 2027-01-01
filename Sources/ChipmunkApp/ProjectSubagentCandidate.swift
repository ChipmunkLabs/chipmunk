import Foundation
import CryptoKit
import SwiftUI

/// A generated candidate is only a checked exact-anchor text proposal. It
/// does not confer edit permission, prove correctness, or represent tests.
struct ProjectSubagentCandidatePacket: Codable, Equatable {
    struct Change: Codable, Equatable {
        let path: String
        let replacementDigest: Data
        let replacementBytes: Int

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.path.utf8.elementsEqual(rhs.path.utf8) && lhs.replacementDigest == rhs.replacementDigest && lhs.replacementBytes == rhs.replacementBytes
        }
        var valid: Bool {
            ProjectFolderScope.permitted(path) && replacementDigest.count == 32 &&
                (0...ProjectBatchSelection.maxBytes).contains(replacementBytes)
        }
    }

    let rawDigest: Data
    let changes: [Change]
    let issue: String?
    var accepted: Bool { issue == nil && !changes.isEmpty }

    static func evaluate(_ raw: String, files: [ProjectFile]) -> Self {
        let digest = Data(SHA256.hash(data: Data(raw.utf8)))
        do {
            let edits = try checkedEdits(raw, files: files)
            let changes = edits.map { edit in
                Change(path: edit.file.id, replacementDigest: Data(SHA256.hash(data: Data(edit.replacement.utf8))),
                       replacementBytes: edit.replacement.utf8.count)
            }
            return .init(rawDigest: digest, changes: changes, issue: nil)
        } catch {
            return .init(rawDigest: digest, changes: [], issue: error.localizedDescription)
        }
    }

    private static func checkedEdits(_ raw: String, files: [ProjectFile]) throws -> [ProjectEdit] {
        let replacements = try CodingTargetedEdits.decode(raw, files: files)
        var edits = [ProjectEdit]()
        for file in files {
            guard let replacement = replacements[file.id] else {
                throw ProjectProblem("The candidate omitted an original source receipt.")
            }
            guard !replacement.utf8.elementsEqual(file.text.utf8) else { continue }
            let edit = try ProjectEdit(file: file, replacement: replacement)
            // The ordinary editor preserves uniform Windows line endings.
            // Reject a candidate instead of silently changing its bytes.
            guard replacement.utf8.elementsEqual(edit.replacement.utf8) else {
                throw ProjectProblem("The candidate would change the source’s newline style. Request a fresh candidate.")
            }
            edits.append(edit)
        }
        guard !edits.isEmpty else { throw ProjectProblem("No exact source changes were proposed.") }
        return edits
    }

    func valid(raw: String, paths: [String]) -> Bool {
        let changeKeys = changes.map { CodingExactPath.key($0.path) }
        let pathKeys = paths.map(CodingExactPath.key)
        guard rawDigest == Data(SHA256.hash(data: Data(raw.utf8))),
              changes.count <= ProjectBatchSelection.maxFiles,
              Set(changes.map(\.path)).count == changes.count,
              changeKeys == pathKeys.filter(Set(changeKeys).contains),
              changes.allSatisfy(\.valid),
              changes.reduce(0, { $0 + $1.replacementBytes }) <= ProjectBatchSelection.maxBytes,
              (issue?.utf8.count ?? 0) <= 8192 else { return false }
        return issue == nil ? !changes.isEmpty : changes.isEmpty
    }

    /// Re-decode the saved raw reply against the *currently exact* originally
    /// reviewed files. An archive receipt alone cannot authorize a patch.
    func recheckedEdits(raw: String, files: [ProjectFile]) throws -> [ProjectEdit] {
        guard accepted, Self.evaluate(raw, files: files) == self else {
            throw ProjectProblem("The saved candidate does not match these exact original sources or its reviewed replacement receipt.")
        }
        return try Self.checkedEdits(raw, files: files)
    }

    func report(raw: String) -> String {
        if let issue {
            return "Rejected candidate · no proposal or edit approved. " + issue + "\n\nUnverified raw reply:\n" + raw
        }
        return "Exact-anchor candidate: " + changes.map(\.path).joined(separator: ", ") +
            ". Anchors were matched against reviewed source bytes only. Correctness and tests remain unverified; no edits were applied.\n\nRaw candidate JSON:\n" + raw
    }
}

/// Read-only compare context. All original source versions are rechecked
/// again before a candidate can enter the existing single-file or batch
/// approval. Candidate selection never combines model outputs.
@MainActor
struct ProjectSubagentCandidateContext: Identifiable {
    struct Candidate: Identifiable {
        let id: UUID
        let title: String
        let modelID: String
        let raw: String
        let packet: ProjectSubagentCandidatePacket
        let edits: [ProjectEdit]
    }

    let id = UUID()
    let reviewID: UUID
    let root: ProjectFolderScope
    let indexID: UUID
    let scope: ProjectSubagentScope
    let files: [ProjectFile]
    let candidates: [Candidate]

    init(review: ProjectSubagentReview, scope: ProjectSubagentScope, index: ProjectIndex) throws {
        guard review.hasReport, review.plan.format == .patchCandidates, scope.project == index.root.identity,
              review.plan.request.root == index.root, review.plan.request.source == index.snapshot else {
            throw ProjectProblem("Reopen the original reviewed project before comparing its candidates.")
        }
        try review.plan.validateSources()
        try self.init(reviewID: review.id, scope: scope, index: index, paths: review.plan.request.files.map(\.id),
                      receipts: review.plan.sourceReceipts, results: review.results,
                      setups: review.plan.workerSetups, fallback: review.modelName)
    }

    init(record: ProjectSubagentRecord, scope: ProjectSubagentScope, index: ProjectIndex) throws {
        guard record.valid, record.phase != .working, record.scope == scope,
              record.reviewFormat == .patchCandidates, let receipts = record.sourceReceipts else {
            throw ProjectProblem("Choose a finished patch-candidate report in its original project and provider scope.")
        }
        try self.init(reviewID: record.id, scope: scope, index: index, paths: record.paths, receipts: receipts,
                      results: record.results, setups: record.workerSetups, fallback: record.modelName)
    }

    private init(reviewID: UUID, scope: ProjectSubagentScope, index: ProjectIndex, paths: [String],
                 receipts: [ProjectSubagentSourceReceipt], results: [ProjectSubagentResult],
                 setups: [ProjectSubagentWorkerSetup]?, fallback: String) throws {
        guard scope.project == index.root.identity, receipts.map({ CodingExactPath.key($0.path) }) == paths.map(CodingExactPath.key),
              (1...ProjectBatchSelection.maxFiles).contains(paths.count),
              Set(paths).count == paths.count,
              Set(paths.map(CodingExactPath.key)).isSubset(of: Set(index.entries.filter { !$0.missing }.map(\.codingPathKey))) else {
            throw ProjectProblem("The reviewed source selection is unavailable in the current project.")
        }
        let files = try paths.map { try index.root.read($0) }
        guard files.map(ProjectSubagentSourceReceipt.init) == receipts else {
            throw ProjectProblem("An original source version changed. Compare a fresh candidate instead.")
        }
        let candidates = try results.filter { $0.role != nil && $0.state == .complete }.map { result in
            guard let packet = result.candidate, packet.accepted else {
                throw ProjectProblem("A saved candidate receipt is incomplete.")
            }
            return Candidate(id: result.id, title: result.title,
                modelID: setups?.first(where: { $0.role == result.role })?.modelID ?? fallback,
                raw: result.text, packet: packet, edits: try packet.recheckedEdits(raw: result.text, files: files))
        }
        guard !candidates.isEmpty else { throw ProjectProblem("No exact-anchor candidate was accepted for comparison.") }
        self.reviewID = reviewID; root = index.root; indexID = index.snapshot; self.scope = scope
        self.files = files; self.candidates = candidates
    }

    func recheck(_ candidateID: UUID, in index: ProjectIndex, currentScope: ProjectSubagentScope) throws -> [ProjectEdit] {
        guard scope == currentScope, index.root == root, index.snapshot == indexID,
              let candidate = candidates.first(where: { $0.id == candidateID }) else {
            throw ProjectProblem("The reviewed project, provider or candidate changed. Review it again.")
        }
        for file in files {
            guard try root.read(file.id).sameVersion(as: file) else {
                throw ProjectProblem("An original reviewed source changed: " + file.id)
            }
        }
        return try candidate.packet.recheckedEdits(raw: candidate.raw, files: files)
    }

    func origin(_ candidateID: UUID, in index: ProjectIndex, currentScope: ProjectSubagentScope) throws -> ProjectSubagentCandidateOrigin {
        _ = try recheck(candidateID, in: index, currentScope: currentScope)
        guard let candidate = candidates.first(where: { $0.id == candidateID }) else {
            throw ProjectProblem("The accepted candidate receipt is unavailable.")
        }
        return .init(reviewID: reviewID, resultID: candidateID, scope: scope,
                     rawDigest: candidate.packet.rawDigest, sources: files.map(ProjectSubagentSourceReceipt.init),
                     changes: candidate.packet.changes)
    }

    func batch(_ candidateID: UUID, in index: ProjectIndex, currentScope: ProjectSubagentScope,
               session: String?, now: Date = Date()) throws -> ProjectBatchPlan {
        let edits = try recheck(candidateID, in: index, currentScope: currentScope)
        guard edits.count >= 2 else { throw ProjectProblem("Use the single-file edit approval for this candidate.") }
        // Retain *all* reviewed source references in the normal batch
        // source manifest, even if only some files are changed. The existing
        // batch apply then rechecks references again before its first write.
        let selection = try ProjectBatchSelection(names: Set(files.map(\.id)), index: index)
        var replacements: [String: String] = [:]
        for file in selection.files {
            guard let original = files.first(where: { CodingExactPath.same($0.id, file.id) }), file.sameVersion(as: original) else {
                throw ProjectProblem("An approved candidate source changed before the batch preview: " + file.id)
            }
            replacements[file.id] = edits.first(where: { CodingExactPath.same($0.file.id, file.id) })?.replacement ?? original.text
        }
        return try ProjectBatchPlan(selection: selection, replacements: replacements, session: session, now: now)
    }
}
