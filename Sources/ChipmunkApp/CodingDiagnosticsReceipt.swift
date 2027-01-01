import Foundation
import CryptoKit

/// An ephemeral receipt from a normally completed approved check. Diagnostic
/// mappings are always from its dispatch-time index, never inferred against a
/// later tree. A source fingerprint is captured *after* the terminal result;
/// this is not proof of the bytes actually executed or compiled.
struct CodingDiagnosticsReceipt: Identifiable, Sendable {
    static let maxCapturedPaths = 64
    static let maxCapturedBytes = 2 * 1024 * 1024

    enum Origin: String, Sendable, Equatable {
        case afterTerminal = "Source captured after check"
        case reviewedUnchanged = "Reviewed test source matched after check"
    }
    struct SourceFingerprint: Equatable, Sendable {
        let version: CodingSourceVersion
        let lineCount: Int
        let origin: Origin
    }
    enum SourceCapture: Equatable, Sendable {
        case captured(SourceFingerprint)
        case reviewedSourceChanged
        case unavailable
        case notEligible
        case budget
        var label: String {
            switch self {
            case .captured(let pin): pin.origin.rawValue
            case .reviewedSourceChanged: "Reviewed test source changed"
            case .unavailable: "Source could not be captured"
            case .notEligible: "Source not currently eligible; fingerprint withheld"
            case .budget: "Source capture limit reached"
            }
        }
    }

    let requestID: UUID
    var id: UUID { requestID }
    let root: ProjectFolderScope
    let session: String?
    let indexSnapshot: UUID?
    let capturedAt: Date
    let status: String
    let observationSummary: String
    let outputDigest: Data
    let report: CodingDiagnosticsReport
    struct Captures: Sendable {
        private var map: [Data: SourceCapture] = [:]
        subscript(path: String) -> SourceCapture? {
            get { map[CodingExactPath.key(path)] }
            set { map[CodingExactPath.key(path)] = newValue }
        }
        var values: [SourceCapture] { Array(map.values) }
        var count: Int { map.count }
        mutating func withholdIneligible(_ eligible: Set<Data>) {
            for key in Array(map.keys) where !eligible.contains(key) {
                if case .captured? = map[key] { map[key] = .notEligible }
            }
        }
    }
    private(set) var sources: Captures

    var capturedCount: Int {
        sources.values.filter { if case .captured = $0 { true } else { false } }.count
    }

    static func digest(_ output: String) -> Data { Data(SHA256.hash(data: Data(output.utf8))) }

    static func capture(requestID: UUID, root: ProjectFolderScope, session: String?, dispatchIndex: ProjectIndex?,
                        status: String, observationSummary: String, output: String, reviewedSource: ProjectFile? = nil,
                        reviewedSourceUnchanged: Bool? = nil, at: Date = Date(),
                        eligiblePaths: Set<Data>? = nil) -> Self {
        let index = dispatchIndex?.root == root ? dispatchIndex : nil
        let report = CodingDiagnostics.parse(output, rootPath: root.url.path, entries: index?.entries ?? [])
        var seen = Set<Data>(), sources = Captures()
        var readAttempts = 0, readBytes = 0
        for diagnostic in report.diagnostics {
            guard let path = diagnostic.entryID, seen.insert(CodingExactPath.key(path)).inserted else { continue }
            if let eligiblePaths, !eligiblePaths.contains(CodingExactPath.key(path)) {
                sources[path] = .notEligible; continue
            }
            if let reviewedSource, CodingExactPath.same(reviewedSource.id, path), reviewedSourceUnchanged == false {
                sources[path] = .reviewedSourceChanged; continue
            }
            // Reserve the worst-case size before each scoped read, so total
            // bytes read stay within the bound even if a file grows.
            guard !Task.isCancelled, readAttempts < maxCapturedPaths, readBytes <= maxCapturedBytes - ProjectFolderScope.maxBytes - 1 else {
                sources[path] = .budget; continue
            }
            readAttempts += 1
            guard ProjectFolderScope.permitted(path), let file = try? root.read(path) else {
                readBytes += ProjectFolderScope.maxBytes + 1
                sources[path] = .unavailable; continue
            }
            readBytes += file.byteCount
            let origin: Origin
            if let reviewedSource, CodingExactPath.same(reviewedSource.id, path) {
                guard reviewedSource.sameVersion(as: file) else {
                    sources[path] = .reviewedSourceChanged; continue
                }
                origin = reviewedSourceUnchanged == true ? .reviewedUnchanged : .afterTerminal
            } else { origin = .afterTerminal }
            let count = max(1, file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
            sources[path] = .captured(.init(version: CodingSourceVersion(file), lineCount: count, origin: origin))
        }
        return Self(requestID: requestID, root: root, session: session, indexSnapshot: index?.snapshot,
                    capturedAt: at, status: status, observationSummary: observationSummary, outputDigest: digest(output),
                    report: report, sources: sources)
    }

    /// Production capture after the actual terminal check. Historical
    /// mapping uses only the dispatch index, but fingerprints require fresh
    /// current eligibility. Failure preserves raw report without a source read.
    static func captureReviewed(requestID: UUID, root: ProjectFolderScope, session: String?, dispatchIndex: ProjectIndex?,
                                status: String, observationSummary: String, output: String, reviewedSource: ProjectFile? = nil,
                                reviewedSourceUnchanged: Bool? = nil, at: Date = Date()) async -> Self {
        let index = dispatchIndex?.root == root ? dispatchIndex : nil
        let before: Set<Data>
        if let index, !Task.isCancelled, let eligible = try? await index.currentEligibleEntries(), !Task.isCancelled {
            before = Set(eligible.map { CodingExactPath.key($0.id) })
        } else { before = [] }
        var result = capture(requestID: requestID, root: root, session: session, dispatchIndex: index, status: status,
            observationSummary: observationSummary, output: output, reviewedSource: reviewedSource,
            reviewedSourceUnchanged: reviewedSourceUnchanged, at: at, eligiblePaths: before)
        if result.capturedCount > 0 {
            let after: Set<Data>
            if let index, !Task.isCancelled, let eligible = try? await index.currentEligibleEntries(), !Task.isCancelled {
                after = Set(eligible.map { CodingExactPath.key($0.id) })
            } else { after = [] }
            result.sources.withholdIneligible(after)
        }
        return result
    }

    func matches(requestID: UUID?, root: ProjectFolderScope?, session: String?, output: String) -> Bool {
        self.requestID == requestID && self.root == root && self.session == session && outputDigest == Self.digest(output)
    }

    func locationLabel(_ diagnostic: CodingDiagnostic) -> String {
        guard let path = diagnostic.entryID else { return "Unmapped location" }
        return sources[path]?.label ?? "No source fingerprint"
    }

    /// Revalidate the exact authorized index entry and read current bytes.
    /// Only matching captured versions can jump to the historical line.
    /// A current-file-only target is separately labeled and never uses the
    /// historical line when version evidence is stale or missing.
    func inspect(_ diagnostic: CodingDiagnostic, index: ProjectIndex) -> CodingDiagnosticInspection {
        guard index.root == root, report.diagnostics.contains(diagnostic) else { return .unavailable("Check receipt or project changed.") }
        guard let path = diagnostic.entryID else { return .unavailable("This location was outside the original index or ambiguous.") }
        guard ProjectFolderScope.permitted(path), index.entries.contains(where: { CodingExactPath.same($0.id, path) && !$0.missing }),
              let file = try? root.read(path) else {
            return .unavailable("The original path is unavailable or no longer indexed.")
        }
        let version = CodingSourceVersion(file)
        let current = CodingDiagnosticSourceTarget(requestID: requestID, reportID: report.id, diagnosticID: diagnostic.id,
                                                  root: root, session: session, indexSnapshot: index.snapshot,
                                                  path: path, version: version, line: nil)
        guard case .captured(let pin)? = sources[path] else {
            let reason = sources[path]?.label ?? "No source fingerprint was captured"
            return .historical(reason + ". You may open the current file without the historical line.", current: current)
        }
        guard pin.version == version else {
            return .historical("Source changed since the check receipt. The old line is not a verified location.", current: current)
        }
        let count = max(1, file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
        guard pin.lineCount == count, (1...count).contains(diagnostic.line) else {
            return .historical("The reported line is outside the captured source. Open the current file without that line.", current: current)
        }
        let target = CodingDiagnosticSourceTarget(requestID: requestID, reportID: report.id, diagnosticID: diagnostic.id,
                                                 root: root, session: session, indexSnapshot: index.snapshot,
                                                 path: path, version: version, line: diagnostic.line)
        return .matched(pin.origin, location: target, current: current)
    }

    /// The interactive inspector checks fresh eligibility before opening any
    /// historic path and after its bounded exact local read.
    func inspectReviewed(_ diagnostic: CodingDiagnostic, index: ProjectIndex) async -> CodingDiagnosticInspection {
        guard index.root == root, !index.sourceScopeBlocked, report.diagnostics.contains(diagnostic),
              let path = diagnostic.entryID,
              let entry = index.entries.first(where: { CodingExactPath.same($0.id, path) && !$0.missing }) else {
            return .unavailable("The original path is unavailable or no longer indexed.")
        }
        do {
            try await index.validateCurrentEligibility([entry])
            try Task.checkCancellation()
            let result = inspect(diagnostic, index: index)
            try await index.validateCurrentEligibility([entry])
            try Task.checkCancellation()
            return result
        } catch {
            return .unavailable("The original path is no longer eligible in the current project. Refresh and review again.")
        }
    }

    func validateReviewed(_ target: CodingDiagnosticSourceTarget, index: ProjectIndex, session: String?) async throws -> ProjectEntry {
        guard target.requestID == requestID, target.reportID == report.id, target.root == root,
              target.session == self.session, target.session == session, target.indexSnapshot == index.snapshot,
              let diagnostic = report.diagnostics.first(where: { $0.id == target.diagnosticID }),
              CodingExactPath.same(diagnostic.entryID, target.path),
              let entry = index.entries.first(where: { CodingExactPath.same($0.id, target.path) && !$0.missing }) else {
            throw ProjectProblem("The exact check receipt, chat or project index changed. Reopen Problems.")
        }
        let inspection = await inspectReviewed(diagnostic, index: index)
        try Task.checkCancellation()
        guard (target.line == nil ? inspection.currentFile : inspection.location) == target else {
            throw ProjectProblem("The source eligibility, version or selected location changed. Check current source again.")
        }
        return entry
    }

    /// One final fresh read before dispatching a local preview. The recipient
    /// still uses expectedVersion again for its asynchronous source read.
    func validate(_ target: CodingDiagnosticSourceTarget, index: ProjectIndex, session: String?) throws -> ProjectEntry {
        guard target.requestID == requestID, target.reportID == report.id, target.root == root,
              target.session == self.session, target.session == session, target.indexSnapshot == index.snapshot,
              let diagnostic = report.diagnostics.first(where: { $0.id == target.diagnosticID }),
              let entry = index.entries.first(where: { CodingExactPath.same($0.id, target.path) && !$0.missing }) else {
            throw ProjectProblem("The check receipt, chat or project index changed. Reopen Problems.")
        }
        let inspection = inspect(diagnostic, index: index)
        guard (target.line == nil ? inspection.currentFile : inspection.location) == target else {
            throw ProjectProblem("The source version or selected location changed. Check current source again.")
        }
        return entry
    }
}

struct CodingDiagnosticSourceTarget: Equatable, Sendable {
    let requestID: UUID
    let reportID: UUID
    let diagnosticID: Int
    let root: ProjectFolderScope
    let session: String?
    let indexSnapshot: UUID
    let path: String
    let version: CodingSourceVersion
    /// nil explicitly means current file preview, not a historical line jump.
    let line: Int?
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.requestID == rhs.requestID && lhs.reportID == rhs.reportID && lhs.diagnosticID == rhs.diagnosticID &&
            lhs.root == rhs.root && lhs.session == rhs.session && lhs.indexSnapshot == rhs.indexSnapshot &&
            CodingExactPath.same(lhs.path, rhs.path) && lhs.version == rhs.version && lhs.line == rhs.line
    }
}

enum CodingDiagnosticInspection: Equatable, Sendable {
    case unavailable(String)
    case historical(String, current: CodingDiagnosticSourceTarget)
    case matched(CodingDiagnosticsReceipt.Origin, location: CodingDiagnosticSourceTarget, current: CodingDiagnosticSourceTarget)

    var location: CodingDiagnosticSourceTarget? {
        if case .matched(_, let target, _) = self { return target }
        return nil
    }

    var currentFile: CodingDiagnosticSourceTarget? {
        switch self {
        case .unavailable: nil
        case .historical(_, let current), .matched(_, _, let current): current
        }
    }

    var description: String {
        switch self {
        case .unavailable(let message), .historical(let message, _): message
        case .matched(let origin, _, _):
            origin == .reviewedUnchanged
                ? "This file matches the reviewed test source and the post-check fingerprint. The recorded output is historical."
                : "Current source matches the version captured after the check. This does not prove the exact bytes that ran."
        }
    }
}

enum CodingDiagnosticsFilter {
    static func matches(_ diagnostic: CodingDiagnostic, query: String) -> Bool {
        let terms = query.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
        let fields = [diagnostic.location, diagnostic.severity.rawValue, diagnostic.format.rawValue, diagnostic.reportedPath,
                      diagnostic.entryID ?? "", diagnostic.message] + diagnostic.context
        return terms.allSatisfy { term in fields.contains { $0.localizedStandardContains(term) } }
    }
}
