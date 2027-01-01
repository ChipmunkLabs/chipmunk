import Foundation
import ChipmunkCore

/// The selected execution environment is part of the exact owner approval
/// and durable comparison. Neither a missing service nor a changed runtime
/// can silently fall back to the ordinary trusted local runner.
enum ProjectSubagentQualificationExecution: Codable, Equatable, Hashable, Sendable {
    case trustedLocal
    case isolatedPython(version: Int, runtime: String, runtimeDigest: String)

    init?(status: IsolatedPythonStatus) {
        guard status.ready, status.issue == nil, status.version == IsolatedPythonLimits.version,
              status.runtime == IsolatedPythonLimits.runtimeVersion else { return nil }
        let mode = Self.isolatedPython(version: status.version, runtime: status.runtime, runtimeDigest: status.runtimeDigest)
        guard mode.valid else { return nil }
        self = mode
    }
    var valid: Bool {
        switch self {
        case .trustedLocal: return true
        case .isolatedPython(let version, let runtime, let digest):
            return Self.validHistoricalRuntime(version: version, runtime: runtime, digest: digest)
        }
    }
    var isIsolated: Bool { if case .isolatedPython = self { return true }; return false }
    var label: String {
        switch self {
        case .trustedLocal: return "Trusted local system Python"
        case .isolatedPython(_, let runtime, _): return "Bundled restricted Python " + runtime
        }
    }
    var warning: String {
        switch self {
        case .trustedLocal: return ProjectSubagentQualificationFixture.trustWarning
        case .isolatedPython:
            return "The separately signed App Sandbox worker receives only the reviewed relative fixture files and one exact unittest selector. Outside-file and network restrictions are qualified for this bundled runtime, not an attestation against every possible hostile program. The result describes only this private fixture."
        }
    }
    var approvalLabel: String {
        isIsolated
            ? "I reviewed the exact fixture sources, candidate changes and selected test for restricted local execution"
            : "I reviewed and trust every selected source, candidate change and this check to run with my normal Mac permissions"
    }
    // Preserve this release's historical receipt compatibility when the
    // bundled runtime is updated. Dispatch still requires current status
    // through init(status:) and exact route validation, never old fallback.
    static func validHistoricalRuntime(version: Int, runtime: String, digest: String) -> Bool {
        validDigest(digest) && ((version == 1 && runtime == "3.13.18") ||
            (version == IsolatedPythonLimits.version && runtime == IsolatedPythonLimits.runtimeVersion))
    }
    static func validDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func matches(_ status: IsolatedPythonStatus) -> Bool { Self(status: status) == self }
    func matches(_ observation: IsolatedPythonObservation) -> Bool {
        guard case .isolatedPython(let version, let runtime, let digest) = self else { return false }
        return observation.version == version && observation.runtime == runtime && observation.runtimeDigest == digest
    }
    func display(_ selection: IsolatedPythonSelection) -> String {
        label + " · exact unittest " + selection.path + " :: " + selection.suite + "." + selection.method
    }
}

/// The actual app client is an actor. Keep this small injectable route so
/// pure validation tests cannot accidentally launch the real service.
struct ProjectSubagentIsolatedQualificationRoute: Sendable {
    let status: @Sendable () async throws -> IsolatedPythonStatus
    let run: @Sendable (IsolatedPythonRequest) async throws -> IsolatedPythonObservation
    let cancel: @Sendable (UUID) async -> Bool

    func validate(_ execution: ProjectSubagentQualificationExecution) async throws {
        guard execution.isIsolated, execution.matches(try await status()) else {
            throw ProjectProblem("The reviewed restricted Python runtime is unavailable or changed. Review the current execution mode again; no fallback ran.")
        }
    }
}

/// Persist only bounded typed worker proof and returned-output digest. The
/// full returned text can be large; the local excerpt is separately bounded.
struct ProjectSubagentIsolatedRunProof: Codable, Equatable {
    let version: Int
    let id: UUID
    let runtime: String
    let runtimeDigest: String
    let outcome: IsolatedPythonObservation.Outcome
    let exitCode: Int32?
    let changedPaths: [String]
    let receipt: IsolatedPythonTestReceipt?
    let cleanupConfirmed: Bool
    init(_ observation: IsolatedPythonObservation) {
        version = observation.version; id = observation.id; runtime = observation.runtime; runtimeDigest = observation.runtimeDigest
        outcome = observation.outcome; exitCode = observation.exitCode; changedPaths = observation.changedPaths
        receipt = observation.receipt; cleanupConfirmed = observation.cleanupConfirmed
    }
    var valid: Bool {
        ProjectSubagentQualificationExecution.validHistoricalRuntime(version: version, runtime: runtime, digest: runtimeDigest) && changedPaths.count <= IsolatedPythonLimits.maximumFiles &&
            Set(changedPaths.map { Data($0.utf8) }).count == changedPaths.count && changedPaths.allSatisfy(IsolatedPythonLimits.safePath) &&
            (receipt.map { test in
                test.id.utf8.count <= 36 && IsolatedPythonLimits.safePath(test.path) &&
                    IsolatedPythonLimits.validIdentifier(test.suite) && IsolatedPythonLimits.validIdentifier(test.method) &&
                    ProjectSubagentQualificationExecution.validDigest(test.sourceDigest) &&
                    [test.testsRun, test.failures, test.errors, test.skipped, test.expectedFailures, test.unexpectedSuccesses].allSatisfy { (0...1_000_000).contains($0) }
            } ?? true)
    }
    func matches(execution: ProjectSubagentQualificationExecution, claimID: UUID) -> Bool {
        guard case .isolatedPython(let expectedVersion, let expectedRuntime, let expectedDigest) = execution else { return false }
        return valid && id == claimID && version == expectedVersion && runtime == expectedRuntime && runtimeDigest == expectedDigest
    }
    func verified(selection: IsolatedPythonSelection, sourceDigest: String) -> Bool {
        guard valid, outcome == .exited, cleanupConfirmed, changedPaths.isEmpty, let receipt, receipt.executedOne,
              receipt.id == id.uuidString.lowercased(), receipt.path.utf8.elementsEqual(selection.path.utf8),
              receipt.suite == selection.suite, receipt.method == selection.method,
              receipt.sourceDigest == sourceDigest else { return false }
        return receipt.passed ? exitCode == 0 : exitCode == 1
    }
}
