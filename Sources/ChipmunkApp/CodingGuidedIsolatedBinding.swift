import Foundation
import CryptoKit
import ChipmunkCore

/// Separate owner-reviewed isolated observation associated with a Guided
/// checkpoint. It never masquerades as an ordinary approved ProjectProcess,
/// never starts automatically, and cannot satisfy that suite's receipt.
struct CodingGuidedIsolatedBinding: Identifiable {
    var id: UUID { workflowID }
    let workflowID: UUID
    let workflowFingerprint: Data
    let workflowUpdatedBefore: Date
    let root: ProjectFolderScope
    let indexID: UUID
    let sessionID: String?
    let declaration: CodingGuidedDeclaration
    let required: [CodingWorkflowRecoveryRecord.Snapshot]
    let preparation: IsolatedPythonPreparation

    var requiredPaths: Set<String> { Set(required.map(\.id)) }
    static func sameSnapshot(_ lhs: CodingWorkflowRecoveryRecord.Snapshot, _ rhs: CodingWorkflowRecoveryRecord.Snapshot) -> Bool {
        lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.digest == rhs.digest
    }
    static func fingerprint(_ record: CodingWorkflowRecoveryRecord) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(record)))
    }

    /// Rebuild only the exact owner-bound test declaration from the current
    /// index and source version. No discovery of other tests/dependencies.
    /// The ordinary catalog runner executable is never invoked here.
    @MainActor
    static func prepare(record: CodingWorkflowRecoveryRecord, index: ProjectIndex, sessionID: String?) async throws -> Self {
        guard record.valid, record.phase == .active, record.rootIdentity == index.root.identity,
              let declaration = record.primaryDeclaration, declaration.runner == .python, declaration.valid,
              !index.sourceScopeBlocked, let last = record.events.last?.step,
              [.prepared, .editObserved, .verificationUnconfirmed].contains(last),
              last != .prepared || record.verificationOnly else {
            throw ProjectProblem("Choose an active Guided setup with an exact Python unittest declaration or a recorded reviewed edit before isolated observation.")
        }
        let root = index.root
        let pathValues = record.latest.map(\.id) + record.protected.map(\.id) + [declaration.path]
        let rawPaths = Set(pathValues.map { Data($0.utf8) }), paths = Set(pathValues)
        guard paths.count == rawPaths.count, (1...IsolatedPythonLimits.maximumFiles).contains(paths.count),
              paths.allSatisfy(IsolatedPythonLimits.safePath) else {
            throw ProjectProblem("The complete reviewed Guided source set does not fit this isolated Python fixture route.")
        }
        try await CodingSourceEligibility.validate(paths: paths, in: index)
        try Task.checkCancellation()
        var required: [CodingWorkflowRecoveryRecord.Snapshot] = []
        for path in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            let file = try root.read(path, byteLimit: IsolatedPythonLimits.maximumFileBytes)
            let snapshot = CodingWorkflowRecoveryRecord.Snapshot(file)
            if let recorded = (record.latest + record.protected).first(where: { $0.id.utf8.elementsEqual(path.utf8) }) {
                guard Self.sameSnapshot(snapshot, recorded) else { throw ProjectProblem("A Guided source version changed. Prepare a fresh review.") }
            }
            if path.utf8.elementsEqual(declaration.path.utf8) {
                guard CodingSourceVersion(file).digest == declaration.digest else {
                    throw ProjectProblem("The bound unittest declaration changed. Choose a fresh declaration.")
                }
            }
            required.append(snapshot)
        }
        let matching = index.entries.filter { !$0.missing && $0.id.utf8.elementsEqual(declaration.path.utf8) }
        guard matching.count == 1 else { throw ProjectProblem("The exact Guided declaration is unavailable in the current index.") }
        // Copy immutable index metadata but preserve its snapshot identity.
        // Catalog discovery performs only this one explicitly selected read.
        var restricted = index; restricted.entries = matching
        let catalog = try ProjectTestCatalog.load(index: restricted, scope: .init(language: .python))
        let candidates = catalog.entries.filter {
            $0.path.utf8.elementsEqual(declaration.path.utf8) && $0.line == declaration.line &&
            $0.name == declaration.name && $0.runner == .python
        }
        guard candidates.count == 1, let candidate = candidates.first else {
            throw ProjectProblem("The exact Guided unittest is not a supported isolated declaration.")
        }
        let preparation = try IsolatedPythonPreparation(catalog: catalog, candidate: candidate, index: index, session: sessionID)
        try await CodingSourceEligibility.validate(paths: paths, in: index)
        try Task.checkCancellation()
        for snapshot in required {
            guard Self.sameSnapshot(CodingWorkflowRecoveryRecord.Snapshot(try root.read(snapshot.id, byteLimit: IsolatedPythonLimits.maximumFileBytes)), snapshot) else {
                throw ProjectProblem("A Guided source changed during review. No isolated fixture was prepared.")
            }
        }
        return .init(workflowID: record.id, workflowFingerprint: try fingerprint(record), workflowUpdatedBefore: record.updated, root: root, indexID: index.snapshot, sessionID: sessionID, declaration: declaration,
                     required: required, preparation: preparation)
    }

    /// The actual worker fixture must retain the exact required Guided
    /// sources; extra dependencies are allowed only as explicitly reviewed
    /// files in the existing isolated fixture confirmation.
    @MainActor
    func validate(_ reviewed: IsolatedPythonPreparation.Reviewed, index: ProjectIndex, sessionID: String?) async throws {
        guard reviewed.root == root, reviewed.indexID == indexID, index.root == root, index.snapshot == indexID,
              self.sessionID == sessionID, reviewed.session == sessionID,
              reviewed.request.selection.path.utf8.elementsEqual(declaration.path.utf8),
              reviewed.request.selection.method == declaration.name,
              required.allSatisfy({ target in
                reviewed.snapshots.contains { file in
                    Self.sameSnapshot(CodingWorkflowRecoveryRecord.Snapshot(file), target)
                }
              }) else {
            throw ProjectProblem("The isolated fixture must include every exact Guided editable/protected source and reviewed test declaration.")
        }
        try await reviewed.validateCurrent(index: index, session: sessionID)
    }

    @MainActor
    func receipt(for result: IsolatedPythonResultPresentation, record: CodingWorkflowRecoveryRecord,
                 index: ProjectIndex, sessionID: String?) async throws -> CodingGuidedIsolatedReceipt {
        guard record.valid, record.id == workflowID, record.rootIdentity == root.identity, record.phase == .active,
              try Self.fingerprint(record) == workflowFingerprint, index.root == root,
              record.primaryDeclaration == declaration,
              record.latest.allSatisfy({ target in required.contains(where: { Self.sameSnapshot($0, target) }) }),
              record.protected.allSatisfy({ target in required.contains(where: { Self.sameSnapshot($0, target) }) }),
              result.reviewed.root == root, result.reviewed.indexID == indexID,
              result.reviewed.session == self.sessionID, sessionID == self.sessionID,
              result.reviewed.request.selection.path.utf8.elementsEqual(declaration.path.utf8),
              result.reviewed.request.selection.method == declaration.name,
              required.allSatisfy({ target in result.reviewed.snapshots.contains { Self.sameSnapshot(CodingWorkflowRecoveryRecord.Snapshot($0), target) } }) else {
            throw ProjectProblem("This isolated result does not match the exact active Guided checkpoint and copied source set.")
        }
        var stillCurrent = false
        if result.currentSource {
            do { try await validate(result.reviewed, index: index, sessionID: sessionID); stillCurrent = true }
            catch { stillCurrent = false }
        }
        return try CodingGuidedIsolatedReceipt(binding: self, result: result, currentSource: stillCurrent)
    }
}

/// Redacted, route-specific receipt only. No output, source bytes, shell,
/// executable path, prior approval or resume capability is persisted.
struct CodingGuidedIsolatedReceipt: Codable, Equatable, Identifiable {
    enum Execution: String, Codable { case onePassed, oneFailed, unconfirmed }
    let id: UUID
    let workflowID: UUID
    let workflowFingerprint: Data
    let workflowUpdatedBefore: Date
    let rootIdentity: Data
    let captured: Date
    let selection: IsolatedPythonSelection
    let required: [CodingWorkflowRecoveryRecord.Snapshot]
    let copied: [CodingWorkflowRecoveryRecord.Snapshot]
    let requestDigest: String
    let runtime: String
    let runtimeDigest: String
    let expectedRuntimeDigest: String
    let testSourceContentDigest: String
    let testReceipt: IsolatedPythonTestReceipt?
    let outcome: IsolatedPythonObservation.Outcome
    let actualExit: Int32?
    let execution: Execution
    let cleanupConfirmed: Bool
    let changedCopyFileCount: Int
    let currentSourceAtCapture: Bool

    fileprivate init(binding: CodingGuidedIsolatedBinding, result: IsolatedPythonResultPresentation, currentSource: Bool) throws {
        let observation = result.observation
        guard result.reviewed.request.valid, result.reviewed.request.id == observation.id,
              result.reviewed.snapshots.count == result.reviewed.request.files.count,
              zip(result.reviewed.snapshots, result.reviewed.request.files).allSatisfy({ file, payload in
                  file.id.utf8.elementsEqual(payload.path.utf8) && Data(file.text.utf8) == payload.content
              }), try IsolatedPythonLimits.digest(IsolatedPythonLimits.encode(result.reviewed.request)) == result.reviewed.requestDigest else {
            throw ProjectProblem("The isolated receipt does not refer to the exact reviewed fixture request.")
        }
        id = observation.id; workflowID = binding.workflowID; workflowFingerprint = binding.workflowFingerprint; workflowUpdatedBefore = binding.workflowUpdatedBefore; rootIdentity = binding.root.identity; captured = Date()
        selection = result.reviewed.request.selection; required = binding.required
        copied = result.reviewed.snapshots.map(CodingWorkflowRecoveryRecord.Snapshot.init)
        requestDigest = result.reviewed.requestDigest
        runtime = observation.runtime; runtimeDigest = observation.runtimeDigest
        expectedRuntimeDigest = result.expectedStatus.runtimeDigest
        guard let testSourceContentDigest = result.reviewed.request.sourceDigest else {
            throw ProjectProblem("The exact selected test source digest is unavailable.")
        }
        self.testSourceContentDigest = testSourceContentDigest
        testReceipt = result.exactWorkerIdentity && observation.receipt?.matches(result.reviewed.request) == true ? observation.receipt : nil
        outcome = observation.outcome; actualExit = observation.exitCode
        cleanupConfirmed = observation.cleanupConfirmed; changedCopyFileCount = observation.changedPaths.count
        currentSourceAtCapture = currentSource
        if result.exactNamedObservation {
            execution = observation.receipt?.passed == true ? .onePassed : .oneFailed
        } else { execution = .unconfirmed }
        guard valid else { throw ProjectProblem("The isolated result lacks a safe bounded receipt.") }
    }

    var valid: Bool {
        func hex(_ value: String) -> Bool {
            value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        guard rootIdentity.count == 32, workflowFingerprint.count == 32, selection.valid, hex(requestDigest), (1...128).contains(runtime.utf8.count),
              hex(runtimeDigest), hex(expectedRuntimeDigest), hex(testSourceContentDigest), (1...IsolatedPythonLimits.maximumFiles).contains(copied.count),
              (1...copied.count).contains(required.count), required.allSatisfy(\.valid), copied.allSatisfy(\.valid),
              Set(required.map(\.id)).count == required.count, Set(copied.map(\.id)).count == copied.count,
              required.allSatisfy({ target in copied.contains(where: { CodingGuidedIsolatedBinding.sameSnapshot($0, target) }) }), required.contains(where: { $0.id.utf8.elementsEqual(selection.path.utf8) }),
              (0...1024).contains(changedCopyFileCount), (Date.distantPast...Date.distantFuture).contains(captured),
              workflowUpdatedBefore <= captured else { return false }
        if let testReceipt {
            guard testReceipt.id == id.uuidString.lowercased(), testReceipt.path.utf8.elementsEqual(selection.path.utf8),
                  testReceipt.suite == selection.suite, testReceipt.method == selection.method,
                  testReceipt.sourceDigest == testSourceContentDigest else { return false }
        }
        switch execution {
        case .unconfirmed: return true
        case .onePassed, .oneFailed:
            return outcome == .exited && runtime == IsolatedPythonLimits.runtimeVersion && runtimeDigest == expectedRuntimeDigest &&
                cleanupConfirmed && changedCopyFileCount == 0 && testReceipt?.executedOne == true &&
                testReceipt?.passed == (execution == .onePassed) && actualExit == (execution == .onePassed ? 0 : 1)
        }
    }

    var label: String {
        switch execution {
        case .unconfirmed: return "Isolated copy · named execution unconfirmed"
        case .onePassed: return currentSourceAtCapture ? "One named unittest passed in isolated copy" : "Historical isolated-copy pass (source changed)"
        case .oneFailed: return currentSourceAtCapture ? "One named unittest failed in isolated copy" : "Historical isolated-copy failure (source changed)"
        }
    }
}
