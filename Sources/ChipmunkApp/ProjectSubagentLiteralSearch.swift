import Foundation
import CryptoKit

/// A model can suggest a literal string to search for. It never selects the
/// actual search scope, reads files, executes a regex/shell or sends new calls.
struct ProjectSubagentSearchRequest: Codable, Equatable, Sendable {
    let query: String
    let reason: String
    var valid: Bool {
        (3...160).contains(query.utf8.count) && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !query.unicodeScalars.contains(where: { CharacterSet.controlCharacters.union(.newlines).contains($0) }) &&
            (1...480).contains(reason.utf8.count) && !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !reason.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) && !["\n", "\r", "\t"].contains(String($0))
            })
    }
    func exact(_ other: Self) -> Bool {
        query.utf8.elementsEqual(other.query.utf8) && reason.utf8.elementsEqual(other.reason.utf8)
    }
    var digest: Data? {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { Data(SHA256.hash(data: $0)) }
    }
}

/// Bounded owner-approved local search, independent of model calls. Exact
/// literal UTF-8 scans, not regex, fuzzy matches, commands or network access.
/// The owner sees actual selected names before approving the read.
struct ProjectSubagentLiteralSearchPlan {
    static let maxFiles = 120
    static let maxBytes = 4 * 1024 * 1024
    static let maxFileBytes = 64 * 1024
    static let maxHits = 30

    let id = UUID()
    let originID: UUID
    let originDigest: Data
    let resultID: UUID
    let number: Int
    let request: ProjectSubagentSearchRequest
    let scope: ProjectSubagentScope
    let index: ProjectIndex
    let authority: ProjectSubagentSourceAuthority

    init(origin: ProjectSubagentRecord, resultID: UUID, number: Int, request: ProjectSubagentSearchRequest,
         currentScope: ProjectSubagentScope, index: ProjectIndex, selected: Set<String>) throws {
        guard origin.valid, origin.phase != .working, origin.scope == currentScope,
              currentScope.project == index.root.identity, request.valid,
              (1...ProjectSubagentEvidencePacket.maxEvidenceRequests).contains(number),
              (1...Self.maxFiles).contains(selected.count),
              let result = origin.completedWorkers.first(where: { $0.id == resultID }),
              let evidence = result.evidence, evidence.issue == nil,
              evidence.searchRequests.indices.contains(number - 1), evidence.searchRequests[number - 1].exact(request) else {
            throw ProjectProblem("Choose one exact model-suggested literal query and an explicit bounded current file selection.")
        }
        originID = origin.id; originDigest = try ProjectSubagentInvestigationLink.fingerprint(origin)
        self.resultID = resultID; self.number = number; self.request = request
        scope = currentScope; self.index = index
        authority = try .init(index: index, names: selected, maximum: Self.maxFiles)
    }
}

struct ProjectSubagentLiteralSearchReceipt: Identifiable {
    struct Hit: Identifiable {
        var id: Data { Data(source.path.utf8) }
        let source: ProjectSubagentSourceReceipt
        let byteOffset: Int
        let line: Int
        let excerpt: String
        // In-memory only. A bounded second exact read is charged before
        // showing hits; historical source digests already bind byte count.
        var sourceBytes: Int = 0
        /// Revalidate exact search evidence before transferring selected
        /// paths to a fresh snapshot review. No excerpt is auto-forwarded.
        func matches(_ file: ProjectFile, query: String) -> Bool {
            guard source == ProjectSubagentSourceReceipt(file) else { return false }
            let haystack = Data(file.text.utf8), needle = Data(query.utf8)
            guard byteOffset >= 0, byteOffset <= haystack.count, needle.count <= haystack.count - byteOffset,
                  haystack[byteOffset..<(byteOffset + needle.count)].elementsEqual(needle) else { return false }
            let prefix = String(decoding: haystack.prefix(byteOffset), as: UTF8.self)
            return 1 + prefix.filter(\.isNewline).count == line
        }
    }
    var id: UUID { plan.id }
    let plan: ProjectSubagentLiteralSearchPlan
    let hits: [Hit]
    let scannedCount: Int
    let skippedCount: Int
    let notScanned: Int
    /// Conservatively charged bytes, including failed bounded attempts and
    /// the reserved exact re-read of every displayed hit.
    let bytesRead: Int
    var partial: Bool { skippedCount > 0 || notScanned > 0 }

    /// Clip local display context at complete text units, never at a raw
    /// byte boundary that would invent a replacement character. The exact
    /// query itself is preserved; the source receipt still binds full bytes.
    private static func boundedSnippet(_ text: String, suffix: Bool) -> String {
        let characters = suffix ? Array(text.reversed()) : Array(text)
        var selected: [Character] = [], bytes = 0
        for character in characters {
            let next = String(character).utf8.count
            guard bytes + next <= 120 else { break }
            selected.append(character); bytes += next
        }
        return suffix ? String(selected.reversed()) : String(selected)
    }

    @MainActor
    static func scan(_ plan: ProjectSubagentLiteralSearchPlan, stillCurrent: @MainActor () -> Bool = { true }) async throws -> Self {
        try Task.checkCancellation()
        try await plan.authority.validate()
        guard stillCurrent() else { throw ProjectProblem("The exact approved search context changed before any source was opened.") }
        let needle = Data(plan.request.query.utf8)
        var hits: [Hit] = [], scanned = 0, skipped = 0, bytes = 0
        for (offset, entry) in plan.authority.entries.enumerated() {
            try Task.checkCancellation()
            if offset % 12 == 0 {
                await Task.yield()
                guard stillCurrent() else { throw ProjectProblem("The exact approved local search context changed.") }
                let chunk = Array(plan.authority.entries.dropFirst(offset).prefix(12))
                try await plan.index.validateCurrentEligibility(chunk)
            }
            guard stillCurrent() else { throw ProjectProblem("The exact approved local search context changed.") }
            let remaining = ProjectSubagentLiteralSearchPlan.maxBytes - bytes
            // A hit must be read once more under the same aggregate cap.
            // Reserve enough for that before opening this file. A failed
            // read may have consumed its full cap (e.g. invalid UTF-8), so
            // charge that worst case instead of counting only successes.
            let limit = min(ProjectSubagentLiteralSearchPlan.maxFileBytes, remaining / 2)
            guard limit > 0, hits.count < ProjectSubagentLiteralSearchPlan.maxHits else { break }
            guard let file = try? plan.index.root.read(entry.id, byteLimit: limit) else {
                skipped += 1; bytes += limit; continue
            }
            scanned += 1; bytes += file.byteCount
            let contents = Data(file.text.utf8)
            guard let range = contents.range(of: needle) else { continue }
            let prefix = String(decoding: contents.prefix(range.lowerBound), as: UTF8.self)
            let suffix = String(decoding: contents.dropFirst(range.upperBound), as: UTF8.self)
            let line = 1 + prefix.filter(\.isNewline).count
            let left = prefix.suffix(45).reversed().prefix(while: { !$0.isNewline }).reversed()
            let right = suffix.prefix(55).prefix(while: { !$0.isNewline })
            let bounded = boundedSnippet(String(left), suffix: true) + plan.request.query + boundedSnippet(String(right), suffix: false)
            bytes += file.byteCount // reserve the exact post-scan revalidation read
            hits.append(.init(source: .init(file), byteOffset: range.lowerBound, line: line, excerpt: bounded, sourceBytes: file.byteCount))
        }
        // Eligibility is a revocable boundary even during local reads. A
        // newly ignored source cannot appear in a displayed search receipt.
        try await plan.authority.validate()
        try Task.checkCancellation()
        guard stillCurrent() else { throw ProjectProblem("The exact approved search context changed before displaying results.") }
        for hit in hits {
            guard (1...ProjectSubagentLiteralSearchPlan.maxFileBytes).contains(hit.sourceBytes) else {
                throw ProjectProblem("A literal search hit has no bounded exact read receipt.")
            }
            let exact = try plan.index.root.read(hit.source.path, byteLimit: hit.sourceBytes)
            guard hit.matches(exact, query: plan.request.query) else {
                throw ProjectProblem("A literal search hit changed during the scan. Run a fresh reviewed search.")
            }
        }
        return .init(plan: plan, hits: hits, scannedCount: scanned, skippedCount: skipped,
                     notScanned: plan.authority.entries.count - scanned - skipped, bytesRead: bytes)
    }
}

/// Explicit choice of one or more new evidence files from this reviewed
/// local search. The underlying snippets are not sent to any model.
struct ProjectSubagentSearchSelection {
    let receipt: ProjectSubagentLiteralSearchReceipt
    let paths: Set<String>
    init(receipt: ProjectSubagentLiteralSearchReceipt, paths: Set<String>) throws {
        guard !paths.isEmpty, paths.count <= ProjectQuestion.maxFiles,
              paths.allSatisfy({ path in receipt.hits.contains(where: { $0.source.path.utf8.elementsEqual(path.utf8) }) }) else {
            throw ProjectProblem("Choose only exact paths from this local search receipt.")
        }
        self.receipt = receipt; self.paths = paths
    }
}

struct ProjectSubagentAcceptedSearch: Codable, Equatable, Identifiable {
    let resultID: UUID
    let number: Int
    let requestDigest: Data
    let scanID: UUID
    let scopeDigest: Data
    let scopeCount: Int
    let scannedCount: Int
    let skippedCount: Int
    let notScanned: Int
    let source: ProjectSubagentSourceReceipt
    let byteOffset: Int
    let line: Int
    var path: String { source.path }
    var requestID: String { "Q-" + resultID.uuidString + ":" + String(number) }
    var id: String { requestID + "@" + path }

    init(receipt: ProjectSubagentLiteralSearchReceipt, hit: ProjectSubagentLiteralSearchReceipt.Hit) throws {
        let plan = receipt.plan
        resultID = plan.resultID; number = plan.number
        guard let digest = plan.request.digest else { throw ProjectProblem("The exact literal request could not be bound.") }
        requestDigest = digest; scanID = receipt.id
        var manifest = Data("chipmunk-literal-search-scope-v1\0".utf8)
        for entry in plan.authority.entries {
            manifest.append(Data(String(entry.id.utf8.count).utf8)); manifest.append(0)
            manifest.append(Data(entry.id.utf8)); manifest.append(0)
        }
        scopeDigest = Data(SHA256.hash(data: manifest))
        scopeCount = plan.authority.entries.count; scannedCount = receipt.scannedCount
        skippedCount = receipt.skippedCount; notScanned = receipt.notScanned
        source = hit.source; byteOffset = hit.byteOffset; line = hit.line
        guard valid else { throw ProjectProblem("The exact bounded search hit receipt is invalid.") }
    }
    var valid: Bool {
        (1...ProjectSubagentEvidencePacket.maxEvidenceRequests).contains(number) && requestDigest.count == 32 &&
            scopeDigest.count == 32 && (1...ProjectSubagentLiteralSearchPlan.maxFiles).contains(scopeCount) &&
            (1...scopeCount).contains(scannedCount) && (0...scopeCount).contains(skippedCount) &&
            (0...scopeCount).contains(notScanned) && scannedCount + skippedCount + notScanned == scopeCount &&
            source.valid && (0..<ProjectSubagentLiteralSearchPlan.maxFileBytes).contains(byteOffset) &&
            (1...ProjectSubagentLiteralSearchPlan.maxFileBytes).contains(line)
    }

    func request(in parent: ProjectSubagentRecord) -> ProjectSubagentSearchRequest? {
        guard valid, !parent.paths.contains(where: { $0.utf8.elementsEqual(path.utf8) }),
              let result = parent.completedWorkers.first(where: { $0.id == resultID }),
              let packet = result.evidence, packet.issue == nil,
              packet.searchRequests.indices.contains(number - 1) else { return nil }
        let request = packet.searchRequests[number - 1]
        return request.valid && request.digest == requestDigest ? request : nil
    }
    func matches(_ parent: ProjectSubagentRecord) -> Bool { request(in: parent) != nil }
    func matchesCurrent(_ file: ProjectFile, parent: ProjectSubagentRecord) -> Bool {
        guard let request = request(in: parent) else { return false }
        return ProjectSubagentLiteralSearchReceipt.Hit(source: source, byteOffset: byteOffset, line: line, excerpt: "")
            .matches(file, query: request.query)
    }
}
