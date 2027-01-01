import Foundation
import ChipmunkCore

extension IsolatedPythonTestReceipt {
    /// Bounded exact receipt from the app-owned fixed trusted named harness.
    /// Ordinary trusted test code retains normal account permissions and can
    /// print arbitrary output; this is a local observation, not attestation.
    var qualificationFieldsBounded: Bool {
        id.utf8.count <= 64 && IsolatedPythonLimits.safePath(path) &&
            IsolatedPythonLimits.validIdentifier(suite) && IsolatedPythonLimits.validIdentifier(method) &&
            ProjectSubagentQualificationExecution.validDigest(sourceDigest) &&
            [testsRun, failures, errors, skipped, expectedFailures, unexpectedSuccesses].allSatisfy { (0...1_000_000).contains($0) }
    }
    func qualificationMatchesTrusted(path: String, suite: String?, method: String, digest: String) -> Bool {
        qualificationFieldsBounded && self.path.utf8.elementsEqual(path.utf8) && self.suite == suite &&
            self.method.utf8.elementsEqual(method.utf8) && sourceDigest == digest &&
            id == CatalogPythonIdentity.markerID(digest)
    }
    func qualificationVerified(exit: Int32?) -> Bool {
        qualificationFieldsBounded && executedOne && (passed ? exit == 0 : exit == 1)
    }
    static func qualificationTrustedProof(output: String, path: String, suite: String?, method: String, digest: String) -> Self? {
        let prefix = "CHIPMUNK_NAMED_UNITTEST_RECEIPT:"
        let lines = output.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(prefix) }
        guard lines.count == 1, lines[0].utf8.count <= 8 * 1024,
              let proof = try? JSONDecoder().decode(Self.self, from: Data(lines[0].dropFirst(prefix.count).utf8)),
              proof.qualificationMatchesTrusted(path: path, suite: suite, method: method, digest: digest) else { return nil }
        return proof
    }
}
