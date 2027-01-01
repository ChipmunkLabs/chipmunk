import Foundation

/// Export-only support document. Deliberately omits local IDs, server URLs,
/// project/profile/runbook names, arguments, results, provider and credentials.
/// Correlated steps use per-document ordinal labels, not persistent UUIDs.
struct CustomMCPReceiptExport: Encodable, Equatable, Sendable {
    struct Entry: Encodable, Equatable, Sendable {
        struct SequenceStep: Encodable, Equatable, Sendable {
            let sequence: Int
            let step: Int
            let total: Int
        }
        let tool: String
        let operation: CustomMCPInvocationKind?
        let descriptorFingerprint: String
        let serverFingerprint: String?
        let state: CustomMCPAuditState
        let approvedAt: Date
        let dispatchAt: Date?
        let finishedAt: Date?
        let sequence: SequenceStep?
    }

    let format = "chipmunk-local-mcp-receipts"
    let version: Int
    let scopeKind: String
    let entries: [Entry]

    init(scope: CustomMCPScope, records: [CustomMCPAuditRecord]) throws {
        guard (1...200).contains(records.count), Set(records.map(\.id)).count == records.count,
              records.allSatisfy({ $0.valid && $0.state.terminal && $0.scope == scope })
        else { throw CustomMCPProblem.audit }
        version = records.contains(where: { $0.operation != nil }) ? 2 : 1
        scopeKind = scope == .workspace ? "workspace" : "project"
        var sequenceNumbers: [UUID: Int] = [:]
        entries = records.map { record in
            let step = record.runbookLink.map { link -> Entry.SequenceStep in
                let number = sequenceNumbers[link.runID] ?? (sequenceNumbers.count + 1)
                sequenceNumbers[link.runID] = number
                return .init(sequence: number, step: link.step, total: link.total)
            }
            return Entry(tool: record.tool, operation: record.operation, descriptorFingerprint: record.descriptorDigest, serverFingerprint: record.serverFingerprint,
                         state: record.state, approvedAt: record.approvedAt, dispatchAt: record.dispatchAt,
                         finishedAt: record.finishedAt, sequence: step)
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        guard data.count <= 128 * 1024 else { throw CustomMCPProblem.oversized }
        return data
    }

    func write(to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "json" else { throw CustomMCPProblem.invalidArguments }
        let bytes = try encoded()
        let destination = try ReviewedPrivateExportDestination.prepare(url, bytes: bytes, fileExtension: "json", limit: 128 * 1024)
        try destination.publish(bytes)
    }
}
